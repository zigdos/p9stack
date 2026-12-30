// The kernel's requests, answered by the server
const std = @import("std");
const p9 = @import("../p9client/client.zig");
const wire = @import("../p9srv/wire.zig");
const fuse = @import("fuse.zig");
const Nodes = @import("nodes.zig").Nodes;
const posix = std.posix;
const linux = std.os.linux;
const E = linux.E;
const Client = p9.Client;

pub const Target = struct {
    host: []const u8,
    port: u16,
    key: []const u8 = "",
    folder: []const u8 = "", // "" (all of the server) or "/NAME/FOLDER"
};

const scratch_fid = 2; // as the change_fid of the client
const most_ahead = 16;
const list_bytes = 64 << 10;
const fresh_s = 1; // how long the kernel may keep what it knows
const pause_ms = 2_000; // after a server that didn't answer

const Attr = struct {
    ino: u64 = 1,
    mode: u32 = 0o040555,
    links: u64 = 1,
    size: u64 = 0,
    blocks: u64 = 0,
    times: [3][2]u64 = @splat(.{ 0, 0 }), // access, change of data, of attributes

    fn read(r: *wire.Reader) error{Malformed}!Attr {
        var x: Attr = .{};
        _ = try r.bytes(8 + 5);
        x.ino = @max(2, try r.int(u64));
        x.mode = try r.int(u32);
        _ = try r.bytes(8);
        x.links = try r.int(u64);
        _ = try r.bytes(8);
        x.size = try r.int(u64);
        _ = try r.bytes(8);
        x.blocks = try r.int(u64);
        for (&x.times) |*t| t.* = .{ try r.int(u64), try r.int(u64) };
        _ = try r.bytes(32);
        return x;
    }
};

const Entry = struct { name: []const u8, attr: Attr, next: u64 };

const Handle = struct {
    node: u64 = 0, // 0: free
    fid: u32 = 0,
    connection: u32 = 0,
    flags: u32 = 0,
    // of a folder:
    list: bool = false,
    top: bool = false, // the shared folders themselves
    data: []u8 = &.{},
    at: usize = 0,
    next: u64 = 0,
};

const Waiting = struct { unique: u64, tag: u16, read: ?struct { fh: u64, at: u64, len: u32 } };

const Error = p9.Error || error{ Gone, Malformed, Errno };

pub const Mount = struct {
    a: std.mem.Allocator,
    fd: posix.fd_t,
    target: Target,
    c: ?*Client,
    connection: u32 = 1,
    failed_at: ?i64 = null,
    nodes: Nodes,
    handles: std.ArrayListUnmanaged(Handle) = .empty,
    waiting: std.BoundedArray(Waiting, most_ahead) = .{},
    in: []align(8) u8,
    out: []u8,
    errno: E = .IO,
    paths: [2][8192]u8 = undefined,
    which: u1 = 0,
    uid: u32,
    gid: u32,
    done: bool = false,

    pub fn init(a: std.mem.Allocator, fd: posix.fd_t, target: Target, c: *Client) !Mount {
        return .{
            .a = a,
            .fd = fd,
            .target = target,
            .c = c,
            .nodes = try Nodes.init(a),
            .in = try a.alignedAlloc(u8, 8, p9.piece + 8192),
            .out = try a.alloc(u8, p9.piece + 4096),
            .uid = linux.getuid(),
            .gid = linux.getgid(),
        };
    }

    // Until it is unmounted; signals: a signalfd that asks for it
    pub fn run(m: *Mount, signals: posix.fd_t, folder: [:0]const u8) !void {
        while (!m.done) {
            var fds = [3]posix.pollfd{
                .{ .fd = m.fd, .events = posix.POLL.IN, .revents = 0 },
                .{ .fd = signals, .events = posix.POLL.IN, .revents = 0 },
                .{ .fd = if (m.c) |c| c.s.s else -1, .events = posix.POLL.IN, .revents = 0 },
            };
            _ = try posix.poll(&fds, -1);
            if (fds[2].revents != 0) {
                // Unasked, only the end can come:
                if (m.waiting.len == 0) m.drop() else m.takeOne();
            }
            if (fds[1].revents != 0) {
                var x: linux.signalfd_siginfo = undefined;
                _ = posix.read(signals, std.mem.asBytes(&x)) catch 0;
                if (x.signo == linux.SIG.CHLD) {
                    while (true) {
                        var status: u32 = undefined;
                        const pid: isize = @bitCast(linux.waitpid(-1, &status, linux.W.NOHANG));
                        if (pid <= 0) break;
                    }
                } else _ = fuse.unmount(folder) catch {};
            }
            if (fds[0].revents != 0) {
                const n = linux.read(m.fd, m.in.ptr, m.in.len);
                switch (E.init(n)) {
                    .SUCCESS => {},
                    .INTR, .AGAIN, .NOENT => continue,
                    else => return, // NODEV: unmounted
                }
                if (n >= @sizeOf(fuse.Head)) m.answer(m.in[0..n]);
            }
        }
    }

    // THE CONNECTION

    fn client(m: *Mount) Error!*Client {
        if (m.c) |c| return c;
        const now = std.time.milliTimestamp();
        if (m.failed_at) |t| if (now - t < pause_ms) return error.Lost;
        const c = Client.open(m.a, m.target.host, m.target.port, m.target.key) catch {
            m.failed_at = std.time.milliTimestamp();
            return error.Lost;
        };
        m.failed_at = null;
        m.connection += 1;
        m.c = c;
        return c;
    }

    fn drop(m: *Mount) void {
        const c = m.c orelse return;
        m.c = null;
        c.close();
        const waiting = m.waiting;
        m.waiting.len = 0;
        for (waiting.slice()) |x| {
            const r = x.read orelse {
                m.fail(x.unique, .IO);
                continue;
            };
            m.readAgain(x.unique, r.fh, r.at, r.len) catch |err| m.fail(x.unique, m.number(err));
        }
    }

    fn readAgain(m: *Mount, unique: u64, fh: u64, at: u64, len: u32) Error!void {
        const h = try m.handle(fh);
        const c = try m.client();
        c.begin(wire.Op.read);
        c.w.int(u32, h.fid);
        c.w.int(u64, at);
        c.w.int(u32, len);
        var r = try c.call();
        const n = try r.int(u32);
        m.reply(unique, try r.bytes(n));
    }

    // The reply to a read or write sent ahead
    fn takeOne(m: *Mount) void {
        m.takeReply() catch m.drop();
    }

    fn takeReply(m: *Mount) Error!void {
        const c = m.c.?;
        var x = try c.receive();
        const i = for (m.waiting.slice(), 0..) |w, i| {
            if (w.tag == x.tag) break i;
        } else return;
        const w = m.waiting.get(i);
        const n = try x.r.int(u32);
        if (x.op == wire.Op.error_ + 1) {
            c.keepMessage(n);
            _ = m.waiting.orderedRemove(i);
            return m.fail(w.unique, m.number(error.Failure));
        }
        if (w.read != null) {
            const data = try x.r.bytes(n);
            _ = m.waiting.orderedRemove(i);
            return m.reply(w.unique, data);
        }
        _ = m.waiting.orderedRemove(i);
        var b: [8]u8 = undefined;
        std.mem.writeInt(u64, &b, n, .little);
        m.reply(w.unique, &b);
    }

    fn finish(m: *Mount) void {
        while (m.waiting.len > 0) m.takeOne();
    }

    // Before a write: a server busy sending wouldn't take it
    fn finishReads(m: *Mount) void {
        for (m.waiting.slice()) |w| if (w.read != null) return m.finish();
    }

    // ANSWERS

    fn reply(m: *Mount, unique: u64, data: []const u8) void {
        m.send(unique, .SUCCESS, data);
    }

    fn fail(m: *Mount, unique: u64, e: E) void {
        m.send(unique, e, "");
    }

    fn send(m: *Mount, unique: u64, e: E, data: []const u8) void {
        var head: [fuse.out_head]u8 = undefined;
        std.mem.writeInt(u32, head[0..4], @intCast(head.len + data.len), .little);
        std.mem.writeInt(i32, head[4..8], -@as(i32, @intFromEnum(e)), .little);
        std.mem.writeInt(u64, head[8..16], unique, .little);
        const parts = [2]posix.iovec_const{ .{ .base = &head, .len = head.len }, .{ .base = data.ptr, .len = data.len } };
        // An error: the request was interrupted meanwhile:
        _ = posix.writev(m.fd, &parts) catch {};
    }

    fn number(m: *Mount, err: Error) E {
        return switch (err) {
            error.Errno => m.errno,
            error.Gone => .STALE,
            error.OutOfMemory => .NOMEM,
            error.Malformed, error.NoAnswer, error.NotP9, error.Lost => .IO,
            error.WrongKey, error.NeedsKey => .ACCES,
            else => blk: {
                const n = if (m.c) |c| c.number else 5;
                if (n == 1002) break :blk .NOENT;
                break :blk if (n > 0 and n < 134) @enumFromInt(n) else .IO;
            },
        };
    }

    fn refuse(m: *Mount, e: E) Error {
        m.errno = e;
        return error.Errno;
    }

    fn answer(m: *Mount, message: []align(8) const u8) void {
        const h: *const fuse.Head = @ptrCast(message.ptr);
        var r: wire.Reader = .{ .data = message[@sizeOf(fuse.Head)..] };
        switch (h.op) {
            fuse.Op.forget => return m.nodes.forget(h.node, r.int(u64) catch 0),
            fuse.Op.batch_forget => {
                const n = r.int(u32) catch return;
                _ = r.int(u32) catch return;
                for (0..n) |_| {
                    const id = r.int(u64) catch return;
                    m.nodes.forget(id, r.int(u64) catch return);
                }
                return;
            },
            fuse.Op.interrupt => return,
            else => {},
        }
        const again = r;
        if (h.op != fuse.Op.read and h.op != fuse.Op.write) m.finish();
        m.handleOne(h, &r) catch |first| {
            var err = first;
            if (lost(err)) {
                m.drop();
                // What changes nothing is asked again:
                switch (h.op) {
                    fuse.Op.lookup, fuse.Op.getattr, fuse.Op.readlink, fuse.Op.open, fuse.Op.opendir, fuse.Op.read, fuse.Op.readdir, fuse.Op.readdirplus, fuse.Op.statfs => {
                        r = again;
                        m.handleOne(h, &r) catch |second| {
                            if (lost(second)) m.drop();
                            err = second;
                            return m.fail(h.unique, m.number(err));
                        };
                        return;
                    },
                    else => {},
                }
            }
            m.fail(h.unique, m.number(err));
        };
    }

    fn lost(err: Error) bool {
        return err == error.Lost or err == error.NotP9 or err == error.Malformed;
    }

    fn handleOne(m: *Mount, h: *const fuse.Head, r: *wire.Reader) Error!void {
        var w: wire.Writer = .{ .buf = m.out };
        switch (h.op) {
            fuse.Op.init => try m.start(r, &w),
            fuse.Op.destroy => m.done = true,
            fuse.Op.lookup => {
                const p = try m.child(h.node, try nameOf(r));
                defer m.a.free(p);
                const x = m.look(p) catch |err| {
                    if (m.number(err) != .NOENT or lost(err)) return err;
                    // Not there, to be remembered as well:
                    @memset(m.out[0..128], 0);
                    std.mem.writeInt(u64, m.out[16..24], fresh_s, .little);
                    return m.reply(h.unique, m.out[0..128]);
                };
                try m.putEntry(&w, p, &x);
            },
            fuse.Op.getattr => {
                const flags = try r.int(u32);
                _ = try r.int(u32);
                const fh = try r.int(u64);
                putAttrOut(m, &w, &(try m.attrOf(h.node, if (flags & fuse.getattr_fh != 0) fh else null)));
            },
            fuse.Op.setattr => try m.setAttr(h.node, r, &w),
            fuse.Op.readlink => {
                const c = try m.client();
                try m.walk(c, try m.nodes.path(h.node));
                defer m.clunk(c, scratch_fid);
                c.begin(wire.Op.readlink);
                c.w.int(u32, scratch_fid);
                var x = try c.call();
                w.bytes(try x.text());
            },
            fuse.Op.mkdir => {
                const mode = try r.int(u32);
                _ = try r.int(u32);
                const p = try m.child(h.node, try nameOf(r));
                defer m.a.free(p);
                const c = try m.client();
                const x = try m.within(c, p);
                c.begin(wire.Op.mkdir);
                c.w.int(u32, x.fid);
                try c.text(x.rest);
                c.w.int(u32, mode & 0o7777);
                c.w.int(u32, 0);
                _ = try c.call();
                try m.putEntry(&w, p, &(try m.look(p)));
            },
            fuse.Op.unlink, fuse.Op.rmdir => {
                const p = try m.child(h.node, try nameOf(r));
                defer m.a.free(p);
                const c = try m.client();
                const x = try m.within(c, p);
                c.begin(wire.Op.unlinkat);
                c.w.int(u32, x.fid);
                try c.text(x.rest);
                c.w.int(u32, if (h.op == fuse.Op.rmdir) wire.Flag.remove_dir else 0);
                _ = try c.call();
                m.nodes.delete(p);
            },
            fuse.Op.rename, fuse.Op.rename2 => {
                const folder = try r.int(u64);
                const flags = if (h.op == fuse.Op.rename2) try r.int(u32) else 0;
                if (h.op == fuse.Op.rename2) _ = try r.int(u32);
                try m.rename(h.node, try nameOf(r), folder, try nameOf(r), flags);
            },
            fuse.Op.open, fuse.Op.opendir => {
                const flags = try r.int(u32);
                const p = try m.nodes.path(h.node);
                const fh = try m.open(h.node, p, flags & (wire.Flag.access | wire.Flag.append | wire.Flag.truncate), h.op == fuse.Op.opendir);
                putOpen(&w, fh);
            },
            fuse.Op.create => {
                const flags = try r.int(u32);
                const mode = try r.int(u32);
                _ = try r.int(u64);
                const p = try m.child(h.node, try nameOf(r));
                defer m.a.free(p);
                const F = wire.Flag;
                const c = try m.client();
                const f, var x = try c.openWith(try m.within(c, p), flags & (F.access | F.append | F.truncate | F.exclusive) | F.create, mode & 0o7777);
                const attr = try Attr.read(&x);
                errdefer m.clunk(c, f.fid);
                try m.putEntry(&w, p, &attr);
                putOpen(&w, try m.keep(.{ .node = std.mem.readInt(u64, m.out[0..8], .little), .fid = f.fid, .connection = m.connection, .flags = flags & (F.access | F.append) }));
            },
            fuse.Op.read => return m.read(h.unique, r),
            fuse.Op.write => return m.write(h.unique, r),
            fuse.Op.symlink, fuse.Op.mknod, fuse.Op.link => return m.refuse(.PERM),
            fuse.Op.statfs => try m.space(h.node, &w),
            fuse.Op.release, fuse.Op.releasedir => {
                const fh = try r.int(u64);
                if (fh < m.handles.items.len) {
                    const x = &m.handles.items[@intCast(fh)];
                    if (m.c) |c| if (x.connection == m.connection and !x.top) m.clunk(c, x.fid);
                    m.a.free(x.data);
                    x.* = .{};
                }
            },
            fuse.Op.fsync => {
                const x = try m.handle(try r.int(u64));
                const c = try m.client();
                c.begin(wire.Op.fsync);
                c.w.int(u32, x.fid);
                c.w.int(u32, 0);
                _ = try c.call();
            },
            fuse.Op.readdir, fuse.Op.readdirplus => try m.readDir(r, &w, h.op == fuse.Op.readdirplus),
            else => return m.refuse(.NOSYS),
        }
        m.reply(h.unique, w.buf[0..w.at]);
    }

    fn start(m: *Mount, r: *wire.Reader, w: *wire.Writer) Error!void {
        const major = try r.int(u32);
        const minor = try r.int(u32);
        if (major != 7 or minor < 23) return m.refuse(.PROTO);
        const ahead = try r.int(u32);
        const I = fuse.Init;
        const wanted: u32 = I.async_read | I.atomic_truncate | I.big_writes | I.auto_invalidate | I.readdirplus | I.readdirplus_auto | I.parallel_dirops;
        w.int(u32, 7);
        w.int(u32, 31);
        w.int(u32, ahead);
        w.int(u32, try r.int(u32) & wanted);
        w.int(u16, most_ahead);
        w.int(u16, most_ahead * 3 / 4);
        w.int(u32, p9.piece);
        w.int(u32, 1); // times in nanoseconds
        for (0..9) |_| w.int(u32, 0);
    }

    // PATHS

    fn nameOf(r: *wire.Reader) error{Malformed}![]const u8 {
        const rest = r.data[r.at..];
        const n = std.mem.indexOfScalar(u8, rest, 0) orelse return error.Malformed;
        r.at += n + 1;
        return rest[0..n];
    }

    fn child(m: *Mount, id: u64, name: []const u8) Error![]u8 {
        const p = try m.nodes.path(id);
        if (m.target.folder.len + p.len + 1 + name.len > 4096) return m.refuse(.NAMETOOLONG);
        return std.mem.concat(m.a, u8, &.{ p, "/", name });
    }

    // On the server; null: where its shared folders are. Two last
    // at once (rename)
    fn placeOf(m: *Mount, c: *Client, p: []const u8) Error!?Client.Place {
        m.which = 1 - m.which;
        const all = std.fmt.bufPrint(&m.paths[m.which], "{s}{s}", .{ m.target.folder, p }) catch return m.refuse(.NAMETOOLONG);
        c.number = 2;
        return c.place(all);
    }

    // One to change: not a shared folder itself
    fn within(m: *Mount, c: *Client, p: []const u8) Error!Client.Place {
        const x = m.placeOf(c, p) catch |err| {
            return if (err == error.NoSuchFile and m.target.folder.len == 0) m.refuse(.ROFS) else err;
        } orelse return m.refuse(.ROFS);
        return if (x.rest.len == 0) m.refuse(.ROFS) else x;
    }

    fn walk(m: *Mount, c: *Client, p: []const u8) Error!void {
        const x = try m.placeOf(c, p) orelse return m.refuse(.ROFS);
        c.begin(wire.Op.walk);
        c.w.int(u32, x.fid);
        c.w.int(u32, scratch_fid);
        c.w.int(u16, @intFromBool(x.rest.len > 0));
        if (x.rest.len > 0) try c.text(x.rest);
        _ = try c.call();
    }

    fn clunk(m: *Mount, c: *Client, fid: u32) void {
        _ = m;
        c.begin(wire.Op.clunk);
        c.w.int(u32, fid);
        _ = c.call() catch {};
    }

    // ATTRIBUTES

    fn look(m: *Mount, p: []const u8) Error!Attr {
        const c = try m.client();
        const x = try m.placeOf(c, p) orelse return .{};
        c.begin(wire.Op.look);
        c.w.int(u32, x.fid);
        try c.text(x.rest);
        var r = try c.call();
        return Attr.read(&r);
    }

    // A deleted file is still there for those that have it open
    fn attrOf(m: *Mount, id: u64, fh: ?u64) Error!Attr {
        const p = m.nodes.path(id) catch {
            const x = try m.handle(fh orelse m.anyHandle(id) orelse return error.Gone);
            const c = try m.client();
            c.begin(wire.Op.getattr);
            c.w.int(u32, x.fid);
            c.w.int(u64, 0x7FF);
            var r = try c.call();
            return Attr.read(&r);
        };
        return m.look(p);
    }

    fn anyHandle(m: *Mount, id: u64) ?u64 {
        for (m.handles.items, 0..) |*x, i| if (x.node == id) return i;
        return null;
    }

    fn setAttr(m: *Mount, id: u64, r: *wire.Reader, w: *wire.Writer) Error!void {
        const asked = try r.int(u32);
        _ = try r.int(u32);
        const given = try r.int(u64);
        const size = try r.int(u64);
        _ = try r.int(u64);
        const atime = try r.int(u64);
        const mtime = try r.int(u64);
        _ = try r.int(u64);
        const atime_ns = try r.int(u32);
        const mtime_ns = try r.int(u32);
        _ = try r.int(u32);
        const mode = try r.int(u32);
        _ = try r.int(u32);
        const uid = try r.int(u32);
        const gid = try r.int(u32);
        // Everything here belongs to one user:
        const S = fuse.Set;
        if (asked & S.uid != 0 and uid != m.uid or asked & S.gid != 0 and gid != m.gid) return m.refuse(.PERM);
        var valid: u32 = 0;
        if (asked & S.mode != 0) valid |= wire.Set.mode;
        if (asked & S.size != 0) valid |= wire.Set.size;
        if (asked & (S.atime | S.atime_now) != 0) valid |= wire.Set.atime;
        if (asked & (S.mtime | S.mtime_now) != 0) valid |= wire.Set.mtime;
        if (asked & S.atime != 0 and asked & S.atime_now == 0) valid |= wire.Set.atime_given;
        if (asked & S.mtime != 0 and asked & S.mtime_now == 0) valid |= wire.Set.mtime_given;
        const fh: ?u64 = if (asked & S.fh != 0) given else null;
        if (valid != 0) {
            var fid: u32 = scratch_fid;
            if (m.nodes.path(id)) |p| {
                try m.walk(try m.client(), p);
            } else |_| fid = (try m.handle(fh orelse m.anyHandle(id) orelse return error.Gone)).fid;
            const c = try m.client();
            c.begin(wire.Op.setattr);
            c.w.int(u32, fid);
            c.w.int(u32, valid);
            c.w.int(u32, mode & 0o7777);
            c.w.int(u64, 0);
            for ([_]u64{ size, atime, atime_ns, mtime, mtime_ns }) |v| c.w.int(u64, v);
            const x = c.call();
            const e = c.number;
            if (fid == scratch_fid) m.clunk(c, fid);
            c.number = e;
            _ = try x;
        }
        putAttrOut(m, w, &(try m.attrOf(id, fh)));
    }

    fn space(m: *Mount, id: u64, w: *wire.Writer) Error!void {
        const c = try m.client();
        const place = try m.placeOf(c, m.nodes.path(id) catch "") orelse {
            @memset(w.buf[0..80], 0);
            w.at = 80;
            return;
        };
        c.begin(wire.Op.statfs);
        c.w.int(u32, place.fid);
        var r = try c.call();
        _ = try r.int(u32);
        const block = try r.int(u32);
        for (0..5) |_| w.int(u64, try r.int(u64));
        w.int(u32, block);
        w.int(u32, 255);
        w.int(u32, block);
        for (0..7) |_| w.int(u32, 0);
    }

    fn putAttr(m: *Mount, w: *wire.Writer, x: *const Attr) void {
        for ([_]u64{ x.ino, x.size, x.blocks }) |v| w.int(u64, v);
        for (x.times) |t| w.int(u64, t[0]);
        for (x.times) |t| w.int(u32, @truncate(t[1]));
        for ([_]u32{ x.mode, @truncate(x.links), m.uid, m.gid, 0, 4096, 0 }) |v| w.int(u32, v);
    }

    fn putAttrOut(m: *Mount, w: *wire.Writer, x: *const Attr) void {
        w.int(u64, fresh_s);
        w.int(u64, 0);
        m.putAttr(w, x);
    }

    fn putEntry(m: *Mount, w: *wire.Writer, p: []const u8, x: *const Attr) Error!void {
        const id = try m.nodes.look(p);
        w.int(u64, id);
        w.int(u64, m.nodes.at(id).?.generation);
        w.int(u64, fresh_s);
        w.int(u64, fresh_s);
        w.int(u64, 0);
        m.putAttr(w, x);
    }

    fn rename(m: *Mount, from: u64, old: []const u8, to: u64, new: []const u8, flags: u32) Error!void {
        const p = try m.child(from, old);
        defer m.a.free(p);
        const q = try m.child(to, new);
        defer m.a.free(q);
        if (flags & ~@as(u32, fuse.no_replace) != 0) return m.refuse(.INVAL);
        if (flags != 0) {
            if (m.look(q)) |_| return m.refuse(.EXIST) else |err| if (lost(err) or m.number(err) != .NOENT) return err;
        }
        const c = try m.client();
        const x = try m.within(c, p);
        const y = try m.within(c, q);
        c.begin(wire.Op.renameat);
        c.w.int(u32, x.fid);
        try c.text(x.rest);
        c.w.int(u32, y.fid);
        try c.text(y.rest);
        _ = try c.call();
        try m.nodes.rename(p, q);
    }

    // OPEN FILES

    fn putOpen(w: *wire.Writer, fh: u64) void {
        w.int(u64, fh);
        w.int(u64, 0);
    }

    fn keep(m: *Mount, x: Handle) Error!u64 {
        for (m.handles.items, 0..) |*h, i| if (h.node == 0) {
            h.* = x;
            return i;
        };
        try m.handles.append(m.a, x);
        return m.handles.items.len - 1;
    }

    fn open(m: *Mount, id: u64, p: []const u8, flags: u32, list: bool) Error!u64 {
        const c = try m.client();
        var h: Handle = .{ .node = id, .connection = m.connection, .list = list, .flags = flags & ~@as(u32, wire.Flag.truncate) };
        if (try m.placeOf(c, p)) |x| {
            h.fid = (try c.openWith(x, flags, 0))[0].fid;
        } else h.top = true;
        errdefer if (!h.top) m.clunk(c, h.fid);
        return m.keep(h);
    }

    // Opened again when the connection is another
    fn handle(m: *Mount, fh: u64) Error!*Handle {
        if (fh >= m.handles.items.len) return error.Gone;
        const h = &m.handles.items[@intCast(fh)];
        if (h.node == 0) return error.Gone;
        if (m.c != null and h.connection != m.connection) m.finish();
        const c = try m.client();
        if (h.connection == m.connection or h.top) return h;
        const x = try m.placeOf(c, try m.nodes.path(h.node)) orelse return error.Gone;
        h.fid = (try c.openWith(x, h.flags, 0))[0].fid;
        h.connection = m.connection;
        return h;
    }

    fn read(m: *Mount, unique: u64, r: *wire.Reader) Error!void {
        const fh = try r.int(u64);
        const at = try r.int(u64);
        const len = @min(try r.int(u32), p9.piece);
        while (m.waiting.len == most_ahead) m.takeOne();
        const h = try m.handle(fh);
        const c = try m.client();
        const tag = try c.sendRead(&.{ .fid = h.fid }, at, len);
        m.waiting.appendAssumeCapacity(.{ .unique = unique, .tag = @intCast(tag), .read = .{ .fh = fh, .at = at, .len = len } });
    }

    fn write(m: *Mount, unique: u64, r: *wire.Reader) Error!void {
        const fh = try r.int(u64);
        const at = try r.int(u64);
        const len = try r.int(u32);
        _ = try r.bytes(20);
        const data = try r.bytes(len);
        if (len > p9.piece) return m.refuse(.INVAL);
        m.finishReads();
        while (m.waiting.len == most_ahead) m.takeOne();
        const h = try m.handle(fh);
        const c = try m.client();
        const tag = try c.sendWrite(&.{ .fid = h.fid }, at, data);
        m.waiting.appendAssumeCapacity(.{ .unique = unique, .tag = @intCast(tag), .read = null });
    }

    // FOLDERS

    fn readDir(m: *Mount, r: *wire.Reader, w: *wire.Writer, plus: bool) Error!void {
        const fh = try r.int(u64);
        var at = try r.int(u64);
        const most = @min(try r.int(u32), w.buf.len);
        const h = try m.handle(fh);
        const c = try m.client();
        if (h.top) {
            while (at < c.shares.items.len) : (at += 1) {
                if (!try m.putName(w, most, null, &.{ .name = c.shares.items[@intCast(at)].name(), .attr = .{}, .next = at + 1 }, plus)) return;
            }
            return;
        }
        if (at != h.next) h.at = h.data.len;
        h.next = at;
        while (true) {
            if (h.at == h.data.len) {
                c.begin(wire.Op.list);
                c.w.int(u32, h.fid);
                c.w.int(u64, h.next);
                c.w.int(u32, list_bytes);
                var x = try c.call();
                const n = try x.int(u32);
                if (n == 0) return;
                const new = try m.a.dupe(u8, try x.bytes(n));
                m.a.free(h.data);
                h.data = new;
                h.at = 0;
            }
            var x: wire.Reader = .{ .data = h.data, .at = h.at };
            _ = try x.bytes(13);
            const next = try x.int(u64);
            _ = try x.int(u8);
            const name = try x.text();
            const e: Entry = .{ .name = name, .next = next, .attr = try Attr.read(&x) };
            if (!try m.putName(w, most, h.node, &e, plus)) return;
            h.at = x.at;
            h.next = next;
        }
    }

    // False: no room. folder: null where the shared folders are
    fn putName(m: *Mount, w: *wire.Writer, most: usize, folder: ?u64, e: *const Entry, plus: bool) Error!bool {
        const bytes = std.mem.alignForward(usize, 24 + e.name.len, 8);
        if (w.at + bytes + (if (plus) @as(usize, 128) else 0) > most) return false;
        if (plus) {
            const p = if (folder) |f| m.child(f, e.name) catch null else null;
            if (p) |x| {
                defer m.a.free(x);
                try m.putEntry(w, x, &e.attr);
            } else {
                @memset(w.buf[w.at..][0..128], 0); // looked up when used
                w.at += 128;
            }
        }
        const end = w.at + bytes;
        w.int(u64, e.attr.ino);
        w.int(u64, e.next);
        w.int(u32, @intCast(e.name.len));
        w.int(u32, e.attr.mode >> 12 & 15);
        w.bytes(e.name);
        @memset(w.buf[w.at..end], 0);
        w.at = end;
        return true;
    }
};
