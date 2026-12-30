// Linux, macOS, and the BSDs. Every name is opened relative to
// the handle of its folder, so nothing outside can be reached.
const std = @import("std");
const builtin = @import("builtin");
const files = @import("files.zig");
const posix = std.posix;
const sys = posix.system;
const linux = std.os.linux;
const on_linux = builtin.os.tag == .linux;

const Error = files.Error;
const Attr = files.Attr;
const Name = [256]u8;

fn failure(e: posix.E) Error {
    return switch (e) {
        .NOENT => error.NotFound,
        .PERM, .ACCES => error.Denied,
        .EXIST => error.Exists,
        .NOTDIR => error.NotDir,
        .ISDIR => error.IsDir,
        .NOTEMPTY => error.NotEmpty,
        .INVAL => error.Invalid,
        .NAMETOOLONG => error.NameTooLong,
        .MFILE, .NFILE => error.TooManyOpen,
        .NOMEM => error.OutOfMemory,
        .NOSPC, .DQUOT => error.Full,
        .ROFS => error.ReadOnly,
        .BUSY, .TXTBSY => error.Busy,
        .XDEV => error.OtherDisk,
        .LOOP => error.IsLink,
        .FBIG => error.TooBig,
        .OPNOTSUPP, .NOSYS => error.NotSupported,
        else => error.Io,
    };
}

threadlocal var user: files.Owner = .{};

// On Linux root's threads work as the owner of the folder
pub fn become(owner: files.Owner) Error!void {
    if (!on_linux or std.meta.eql(user, owner) or linux.geteuid() != 0) return;
    if (linux.setgroups(0, &[0]linux.gid_t{}) != 0) return error.Denied;
    user = .{ .uid = no_id, .gid = no_id };
    // They return the old id, also when they fail:
    for ([_]linux.SYS{ .setfsgid, .setfsuid }, [_]u32{ owner.gid, owner.uid }) |call, id| {
        _ = linux.syscall1(call, id);
        if (@as(u32, @truncate(linux.syscall1(call, no_id))) != id) return error.Denied;
    }
    user = owner;
}

const no_id = std.math.maxInt(u32);

fn check(rc: anytype) Error!usize {
    const e = posix.errno(rc);
    if (e != .SUCCESS) return failure(e);
    return @intCast(rc);
}

fn terminated(name: []const u8, buf: *Name) Error![*:0]const u8 {
    if (name.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    return @ptrCast(buf);
}

fn openName(dir: posix.fd_t, name: []const u8, flags: posix.O, mode: u32) Error!posix.fd_t {
    var buf: Name = undefined;
    const z = try terminated(name, &buf);
    while (true) {
        const rc = sys.openat(dir, z, flags, @as(posix.mode_t, @intCast(mode)));
        if (posix.errno(rc) == .INTR) continue;
        return @intCast(try check(rc));
    }
}

const folder_flags: posix.O = blk: {
    var o: posix.O = .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .NOFOLLOW = true, .CLOEXEC = true };
    if (on_linux) o.PATH = true;
    break :blk o;
};

const Folder = struct {
    fd: posix.fd_t,
    own: bool,

    fn close(f: Folder) void {
        if (f.own) posix.close(f.fd);
    }
};

var no_openat2 = std.atomic.Value(bool).init(false);

fn openat2(dir: posix.fd_t, path: []const u8) ?Error!posix.fd_t {
    if (!on_linux or no_openat2.load(.monotonic) or path.len >= 4096) return null;
    var buf: [4096]u8 = undefined;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    // RESOLVE_NO_MAGICLINKS, NO_SYMLINKS, BENEATH:
    const how: extern struct { flags: u64, mode: u64 = 0, resolve: u64 = 2 | 4 | 8 } = .{ .flags = @as(u32, @bitCast(folder_flags)) };
    while (true) {
        const rc = linux.syscall4(.openat2, @bitCast(@as(isize, dir)), @intFromPtr(&buf), @intFromPtr(&how), @sizeOf(@TypeOf(how)));
        switch (posix.errno(rc)) {
            .SUCCESS => return @as(posix.fd_t, @intCast(rc)),
            .INTR, .AGAIN => continue,
            // Before Linux 5.6, or in a sandbox:
            .NOSYS, .PERM => {
                no_openat2.store(true, .monotonic);
                return null;
            },
            else => |e| return failure(e),
        }
    }
}

fn folderOf(root: posix.fd_t, path: []const u8) Error!Folder {
    if (path.len == 0) return .{ .fd = root, .own = false };
    const fd = openFolder(root, path) catch |err| return switch (err) {
        error.NotFound, error.NotDir, error.IsLink => error.NoParent,
        else => err,
    };
    return .{ .fd = fd, .own = true };
}

fn openFolder(root: posix.fd_t, path: []const u8) Error!posix.fd_t {
    if (openat2(root, path)) |r| return r;
    var at: Folder = .{ .fd = root, .own = false };
    var names = std.mem.tokenizeScalar(u8, path, '/');
    while (names.next()) |name| {
        const next = openName(at.fd, name, folder_flags, 0) catch |err| {
            at.close();
            return err;
        };
        at.close();
        at = .{ .fd = next, .own = true };
    }
    return at.fd;
}

fn kindOf(mode: u32) files.Kind {
    return switch (mode & 0o170000) {
        0o100000 => .file,
        0o040000 => .dir,
        0o120000 => .link,
        else => .other,
    };
}

fn statOf(dir: posix.fd_t, name: ?[]const u8) Error!Attr {
    var buf: Name = undefined;
    const z: [*:0]const u8 = if (name) |n| try terminated(n, &buf) else "";
    if (on_linux) {
        var x: linux.Statx = undefined;
        const flags: u32 = linux.AT.SYMLINK_NOFOLLOW | linux.AT.NO_AUTOMOUNT | if (name == null) @as(u32, linux.AT.EMPTY_PATH) else 0;
        _ = try check(linux.statx(dir, z, flags, linux.STATX_BASIC_STATS | linux.STATX_BTIME, &x));
        const dev = @as(u64, x.dev_major) << 20 | x.dev_minor;
        const changed: files.Time = .{ .sec = x.ctime.sec, .nsec = x.ctime.nsec };
        return .{
            .kind = kindOf(x.mode),
            .id = x.ino ^ dev << 44,
            .mode = x.mode,
            .uid = x.uid,
            .gid = x.gid,
            .links = x.nlink,
            .size = x.size,
            .blocks = x.blocks,
            .accessed = .{ .sec = x.atime.sec, .nsec = x.atime.nsec },
            .modified = .{ .sec = x.mtime.sec, .nsec = x.mtime.nsec },
            .changed = changed,
            .created = if (x.mask & linux.STATX_BTIME != 0) .{ .sec = x.btime.sec, .nsec = x.btime.nsec } else changed,
        };
    }
    var s: posix.Stat = undefined;
    _ = try check(if (name == null) sys.fstat(dir, &s) else sys.fstatat(dir, z, &s, posix.AT.SYMLINK_NOFOLLOW));
    const changed = timeOf(s.ctime());
    return .{
        .kind = kindOf(s.mode),
        .id = @as(u64, @intCast(s.ino)) ^ @as(u64, @as(u32, @truncate(@as(u64, @bitCast(@as(i64, s.dev)))))) << 44,
        .mode = s.mode,
        .uid = s.uid,
        .gid = s.gid,
        .links = @intCast(s.nlink),
        .size = @intCast(s.size),
        .blocks = @intCast(s.blocks),
        .accessed = timeOf(s.atime()),
        .modified = timeOf(s.mtime()),
        .changed = changed,
        .created = if (@hasDecl(posix.Stat, "birthtime")) timeOf(s.birthtime()) else changed,
    };
}

fn timeOf(t: anytype) files.Time {
    return .{ .sec = t.sec, .nsec = @intCast(t.nsec) };
}

fn spec(w: ?files.Change.When) posix.timespec {
    const omit = if (on_linux) 0x3FFFFFFE else -2;
    const now = if (on_linux) 0x3FFFFFFF else -1;
    const v = w orelse return .{ .sec = 0, .nsec = omit };
    return switch (v) {
        .now => .{ .sec = 0, .nsec = now },
        .at => |t| .{ .sec = @intCast(t.sec), .nsec = @intCast(@min(t.nsec, 999_999_999)) },
    };
}

pub fn validName(_: []const u8) bool {
    return true;
}

pub const File = struct {
    fd: posix.fd_t,

    pub fn close(f: File) void {
        posix.close(f.fd);
    }

    pub fn read(f: File, buf: []u8, at: u64) Error!usize {
        var got: usize = 0;
        while (got < buf.len) {
            const rc = sys.pread(f.fd, buf[got..].ptr, buf.len - got, @bitCast(at + got));
            if (posix.errno(rc) == .INTR) continue;
            const n = check(rc) catch |err| return if (got > 0) got else err;
            if (n == 0) break;
            got += n;
        }
        return got;
    }

    pub fn write(f: File, data: []const u8, at: u64) Error!usize {
        var done: usize = 0;
        while (done < data.len) {
            const rc = sys.pwrite(f.fd, data[done..].ptr, data.len - done, @bitCast(at + done));
            if (posix.errno(rc) == .INTR) continue;
            const n = check(rc) catch |err| return if (done > 0) done else err;
            if (n == 0) break;
            done += n;
        }
        return done;
    }

    pub fn sync(f: File) Error!void {
        _ = try check(sys.fsync(f.fd));
    }

    pub fn attr(f: File) Error!Attr {
        return statOf(f.fd, null);
    }

    pub fn change(f: File, c: files.Change) Error!void {
        if (c.mode) |m| _ = try check(sys.fchmod(f.fd, @intCast(m & 0o777)));
        if (c.size) |s| _ = try check(sys.ftruncate(f.fd, @bitCast(s)));
        if (c.accessed != null or c.modified != null) {
            var t = [2]posix.timespec{ spec(c.accessed), spec(c.modified) };
            _ = &t;
            _ = try check(sys.futimens(f.fd, &t));
        }
    }
};

// The names of a folder when it was opened
pub const List = struct {
    fd: posix.fd_t,
    names: std.ArrayListUnmanaged(u8) = .{},
    starts: std.ArrayListUnmanaged(u32) = .{},

    pub fn close(l: *List, a: std.mem.Allocator) void {
        posix.close(l.fd);
        l.names.deinit(a);
        l.starts.deinit(a);
    }

    pub fn count(l: *const List) usize {
        return l.starts.items.len;
    }

    pub fn name(l: *const List, i: usize) []const u8 {
        const end = if (i + 1 < l.starts.items.len) l.starts.items[i + 1] else l.names.items.len;
        return l.names.items[l.starts.items[i]..end];
    }

    pub fn attr(l: *const List, i: usize) Error!Attr {
        return statOf(l.fd, l.name(i));
    }
};

const most_names = 256 << 20; // bytes of a list

pub const Root = struct {
    fd: posix.fd_t,

    pub fn open(path: []const u8) !Root {
        const d = try std.fs.cwd().openDir(path, .{ .iterate = true });
        return .{ .fd = d.fd };
    }

    pub fn attr(r: Root, path: []const u8) Error!Attr {
        if (path.len == 0) return statOf(r.fd, null);
        const p = files.split(path);
        const f = try folderOf(r.fd, p[0]);
        defer f.close();
        return statOf(f.fd, p[1]);
    }

    pub fn openFile(r: Root, path: []const u8, how: files.How) Error!File {
        const p = files.split(path);
        if (p[1].len == 0) return error.IsDir;
        const f = try folderOf(r.fd, p[0]);
        defer f.close();
        const fd = try openName(f.fd, p[1], .{
            .ACCMODE = if (!how.write) .RDONLY else if (how.read) .RDWR else .WRONLY,
            .APPEND = how.append,
            .CREAT = how.create,
            .EXCL = how.exclusive,
            .TRUNC = how.truncate,
            .NOFOLLOW = true,
            .CLOEXEC = true,
            // Opening a pipe would wait:
            .NONBLOCK = true,
        }, how.mode & 0o777);
        errdefer posix.close(fd);
        return switch ((try statOf(fd, null)).kind) {
            .file => .{ .fd = fd },
            .dir => error.IsDir,
            else => error.NotSupported,
        };
    }

    pub fn list(r: Root, a: std.mem.Allocator, path: []const u8) Error!List {
        const p = files.split(path);
        const flags: posix.O = .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .NOFOLLOW = true, .CLOEXEC = true };
        const fd = if (path.len == 0) try openName(r.fd, ".", flags, 0) else blk: {
            const f = try folderOf(r.fd, p[0]);
            defer f.close();
            break :blk try openName(f.fd, p[1], flags, 0);
        };
        var l: List = .{ .fd = fd };
        errdefer l.close(a);
        var it = (std.fs.Dir{ .fd = fd }).iterateAssumeFirstIteration();
        while (it.next() catch |err| return switch (err) {
            error.AccessDenied => error.Denied,
            else => error.Io,
        }) |e| {
            if (l.names.items.len + e.name.len > most_names) return error.OutOfMemory;
            try l.starts.append(a, @intCast(l.names.items.len));
            try l.names.appendSlice(a, e.name);
        }
        return l;
    }

    pub fn makeDir(r: Root, path: []const u8, mode: u32) Error!void {
        const p = files.split(path);
        const f = try folderOf(r.fd, p[0]);
        defer f.close();
        var buf: Name = undefined;
        _ = try check(sys.mkdirat(f.fd, try terminated(p[1], &buf), @intCast(mode & 0o777)));
    }

    pub fn remove(r: Root, path: []const u8, dir: bool) Error!void {
        const p = files.split(path);
        if (p[1].len == 0) return error.Busy;
        const f = try folderOf(r.fd, p[0]);
        defer f.close();
        var buf: Name = undefined;
        _ = check(sys.unlinkat(f.fd, try terminated(p[1], &buf), if (dir) posix.AT.REMOVEDIR else 0)) catch |err| {
            // macOS: EPERM for a folder:
            if (err == error.Denied and !dir and (try statOf(f.fd, p[1])).kind == .dir) return error.IsDir;
            return err;
        };
    }

    pub fn rename(r: Root, from: []const u8, to: []const u8) Error!void {
        const a = files.split(from);
        const b = files.split(to);
        if (a[1].len == 0 or b[1].len == 0) return error.Busy;
        const fa = try folderOf(r.fd, a[0]);
        defer fa.close();
        const fb = try folderOf(r.fd, b[0]);
        defer fb.close();
        var ba: Name = undefined;
        var bb: Name = undefined;
        const za = try terminated(a[1], &ba);
        const zb = try terminated(b[1], &bb);
        _ = try check(if (on_linux) linux.renameat2(fa.fd, za, fb.fd, zb, 0) else sys.renameat(fa.fd, za, fb.fd, zb));
    }

    pub fn change(r: Root, path: []const u8, c: files.Change) Error!void {
        const p = files.split(path);
        const f = try folderOf(r.fd, p[0]);
        defer f.close();
        const name = if (path.len == 0) "." else p[1];
        if (c.mode == null and c.size == null) {
            var buf: Name = undefined;
            var t = [2]posix.timespec{ spec(c.accessed), spec(c.modified) };
            _ = &t;
            _ = try check(sys.utimensat(f.fd, try terminated(name, &buf), &t, posix.AT.SYMLINK_NOFOLLOW));
            return;
        }
        const fd = try openName(f.fd, name, .{ .ACCMODE = if (c.size != null) .WRONLY else .RDONLY, .NOFOLLOW = true, .CLOEXEC = true, .NONBLOCK = true }, 0);
        defer posix.close(fd);
        try (File{ .fd = fd }).change(c);
    }

    pub fn readLink(r: Root, path: []const u8, out: []u8) Error!usize {
        const p = files.split(path);
        const f = try folderOf(r.fd, p[0]);
        defer f.close();
        var buf: Name = undefined;
        return check(sys.readlinkat(f.fd, try terminated(p[1], &buf), out.ptr, out.len));
    }

    pub fn space(r: Root) Error!files.Space {
        if (on_linux and @sizeOf(usize) == 8) {
            var s: extern struct { type: i64, bsize: i64, blocks: u64, bfree: u64, bavail: u64, files: u64, ffree: u64, rest: [32]i64 } = undefined;
            _ = try check(linux.syscall2(.fstatfs, @bitCast(@as(isize, r.fd)), @intFromPtr(&s)));
            return .{ .block = @intCast(s.bsize), .blocks = s.blocks, .free = s.bfree, .available = s.bavail, .files = s.files, .files_free = s.ffree };
        }
        if (builtin.os.tag.isDarwin()) {
            const Vfs = extern struct { bsize: c_ulong, frsize: c_ulong, blocks: u32, bfree: u32, bavail: u32, files: u32, ffree: u32, favail: u32, fsid: c_ulong, flag: c_ulong, namemax: c_ulong };
            const c = struct {
                extern "c" fn fstatvfs(fd: c_int, buf: *Vfs) c_int;
            };
            var s: Vfs = undefined;
            _ = try check(c.fstatvfs(r.fd, &s));
            return .{ .block = @intCast(s.frsize), .blocks = s.blocks, .free = s.bfree, .available = s.bavail, .files = s.files, .files_free = s.ffree };
        }
        return error.NotSupported;
    }
};
