// Drag and drop on X11 (XDND 5), both ways. A drop on another
// program is held until dragReady: its files are there
const std = @import("std");
const zdos = @import("zdos.zig");
const events = @import("events.zig");
const x11 = @import("x11.zig");
const Client = x11.Client;
const Xid = c_ulong;
const K = events.EventKind;
const a = zdos.allocator;

const version = 5;
const button_1 = 0x100;
const patience = 10_000; // ms for a silent target

const names = [_][:0]const u8{ "XdndAware", "XdndEnter", "XdndPosition", "XdndStatus", "XdndDrop", "XdndFinished", "XdndLeave", "XdndActionCopy", "XdndSelection", "text/uri-list" };
const Atoms = extern struct { aware: Xid, enter: Xid, position: Xid, status: Xid, drop: Xid, finished: Xid, leave: Xid, copy: Xid, selection: Xid, list: Xid };

pub const Drag = struct {
    atom: Atoms,
    in: struct {
        source: Xid = 0,
        host: Xid = 0,
        at: [2]i32 = .{ 0, 0 },
        paths: []u8 = &.{},
        asked: bool = false,
        entered: bool = false,
        dropped: bool = false,
        effect: u32 = 0,
    } = .{},
    out: struct {
        on: bool = false,
        from: Xid = 0,
        window: u32 = 0,
        list: []u8 = &.{},
        target: Xid = 0,
        root: [2]i32 = .{ 0, 0 },
        own: u32 = 0, // the window of ours under the pointer
        waiting: bool = false, // for XdndStatus
        moved: bool = false,
        accepted: bool = false,
        released: bool = false,
        sent: bool = false,
        ready: ?bool = null,
        since: u64 = 0,
    } = .{},

    pub fn init(d: *x11.Dpy) Drag {
        var x: Drag = .{ .atom = undefined };
        const all: *[names.len]Xid = @ptrCast(&x.atom);
        for (all, names) |*q, n| q.* = x11.XInternAtom(d, n, 0);
        return x;
    }

    // IN

    // False: not a message of a drag
    pub fn message(g: *Drag, c: *Client, h: *const x11.Host, kind: Xid, l: [5]c_long) bool {
        const k = &g.atom;
        const in = &g.in;
        if (kind == k.enter) {
            in.* = .{ .source = @bitCast(l[0]), .host = h.xid, .paths = in.paths };
        } else if (kind == k.position) {
            if (l[0] != @as(c_long, @bitCast(in.source))) return true;
            const p: u32 = @truncate(@as(c_ulong, @bitCast(l[2])));
            in.at = .{ @as(i32, @intCast(p >> 16)) - h.x, @as(i32, @intCast(p & 0xFFFF)) - h.y };
            if (in.entered) {
                c.add(h, K.drag_over, in.at[0], in.at[1], events.Drop.copy, 0);
            } else {
                if (!in.asked) _ = x11.XConvertSelection(c.d, k.selection, k.list, c.prop, h.xid, @bitCast(l[3]));
                in.asked = true;
                g.answer(c, 0);
            }
        } else if (kind == k.leave) {
            if (in.entered) c.add(h, K.drag_leave, 0, 0, 0, 0);
            in.source = 0;
            in.entered = false;
        } else if (kind == k.drop) {
            in.dropped = true;
            if (in.entered) {
                c.add(h, K.drag_drop, in.at[0], in.at[1], events.Drop.copy, 0);
                // the files stay, so the source needn't wait:
                if (in.effect != 0) g.finish(c, true);
            } else if (!in.asked) g.finish(c, false);
        } else if (kind == k.status) {
            const out = &g.out;
            if (!out.on or l[0] != @as(c_long, @bitCast(out.target))) return true;
            out.waiting = false;
            out.accepted = l[1] & 1 != 0;
            if (out.moved and !out.released) g.position(c);
            g.settle(c);
        } else if (kind == k.finished) {
            if (g.out.sent) g.over(c, events.Drop.copy);
        } else return false;
        return true;
    }

    // The files, converted
    pub fn taken(g: *Drag, c: *Client, h: *const x11.Host, text: []const u8) void {
        const in = &g.in;
        a.free(in.paths);
        in.paths = &.{};
        in.paths = pathsOf(text) catch &.{};
        if (in.source == 0) return;
        if (in.paths.len == 0) {
            if (in.dropped) g.finish(c, false);
            return;
        }
        in.entered = true;
        c.add(h, K.drag_enter, in.at[0], in.at[1], events.Drop.copy, 0);
        if (in.dropped) c.add(h, K.drag_drop, in.at[0], in.at[1], events.Drop.copy, 0);
    }

    fn pathsOf(text: []const u8) error{OutOfMemory}![]u8 {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        errdefer out.deinit(a);
        var lines = std.mem.tokenizeAny(u8, text, "\r\n\x00");
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "file://")) continue;
            const from = std.mem.indexOfScalarPos(u8, line, 7, '/') orelse continue;
            const copy = try a.dupe(u8, line[from..]);
            defer a.free(copy);
            try out.appendSlice(a, std.Uri.percentDecodeInPlace(copy));
            try out.append(a, '\n');
        }
        return out.toOwnedSlice(a);
    }

    pub fn answer(g: *Drag, c: *Client, effect: u32) void {
        const in = &g.in;
        if (in.source == 0) return;
        in.effect = effect;
        const takes = effect != 0;
        // 2: every move is wanted
        send(c, in.source, g.atom.status, .{ @bitCast(in.host), @as(c_long, @intFromBool(takes)) | 2, 0, 0, if (takes) @bitCast(g.atom.copy) else 0 });
    }

    pub fn done(g: *Drag, c: *Client) void {
        if (g.in.dropped) g.finish(c, g.in.effect != 0);
    }

    fn finish(g: *Drag, c: *Client, took: bool) void {
        const in = &g.in;
        if (in.source != 0) send(c, in.source, g.atom.finished, .{ @bitCast(in.host), @intFromBool(took), if (took) @bitCast(g.atom.copy) else 0, 0, 0 });
        in.source = 0;
        in.entered = false;
        in.dropped = false;
    }

    // OUT

    pub fn start(g: *Drag, c: *Client, h: *const x11.Host, paths: []const u8) error{ OutOfMemory, BadRequest }!void {
        if (g.out.on) return error.BadRequest;
        var list: std.ArrayListUnmanaged(u8) = .empty;
        errdefer list.deinit(a);
        var it = std.mem.tokenizeScalar(u8, paths, '\n');
        while (it.next()) |p| try list.writer(a).print("file://{path}\r\n", .{std.Uri.Component{ .raw = p }});
        a.free(g.out.list);
        g.out = .{ .on = true, .from = h.xid, .window = h.id, .list = try list.toOwnedSlice(a) };
        _ = x11.XSetSelectionOwner(c.d, g.atom.selection, h.xid, 0);
        const move_and_release = 0x40 | 8;
        _ = x11.XGrabPointer(c.d, h.xid, 0, move_and_release, 1, 1, 0, c.cursor(.hand), 0);
        g.motion(c);
    }

    pub fn motion(g: *Drag, c: *Client) void {
        const out = &g.out;
        if (out.released) return;
        const root = x11.XRootWindow(c.d, c.scr);
        var under: Xid = root;
        var own: ?*x11.Host = null;
        var target: Xid = 0;
        var held: c_uint = 0;
        while (under != 0) {
            const w = under;
            var r: Xid = 0;
            var at: [2]c_int = undefined;
            if (x11.XQueryPointer(c.d, w, &r, &under, &out.root[0], &out.root[1], &at[0], &at[1], &held) == 0) break;
            own = c.hostOf(w);
            if (own != null or g.aware(c, w)) {
                target = w;
                break;
            }
        }
        const id = if (own) |h| h.id else 0;
        if (out.own != 0 and out.own != id) g.toOwn(c, K.drag_leave);
        if (own != null) target = 0;
        if (target != out.target) {
            if (out.target != 0) send(c, out.target, g.atom.leave, .{ @bitCast(out.from), 0, 0, 0, 0 });
            out.target = target;
            out.waiting = false;
            out.accepted = false;
            if (target != 0) send(c, target, g.atom.enter, .{ @bitCast(out.from), version << 24, @bitCast(g.atom.list), 0, 0 });
        }
        if (id != 0) {
            const entered = out.own == id;
            out.own = id;
            g.toOwn(c, if (entered) K.drag_over else K.drag_enter);
        } else out.own = 0;
        if (target != 0) g.position(c);
        // released before the pointer was grabbed:
        if (held & button_1 == 0) g.release(c);
    }

    fn toOwn(g: *Drag, c: *Client, kind: u32) void {
        const h = c.host(g.out.own) catch return;
        c.add(h, kind, g.out.root[0] - h.x, g.out.root[1] - h.y, events.Drop.move, 0);
    }

    fn position(g: *Drag, c: *Client) void {
        const out = &g.out;
        out.moved = out.waiting;
        if (out.waiting) return;
        out.waiting = true;
        out.since = zdos.millis();
        const at = @as(c_long, @max(0, out.root[0])) << 16 | @as(c_long, @max(0, out.root[1]));
        send(c, out.target, g.atom.position, .{ @bitCast(out.from), 0, at, 0, @bitCast(g.atom.copy) });
    }

    fn aware(g: *Drag, c: *Client, w: Xid) bool {
        var kind: Xid = 0;
        var fmt: c_int = 0;
        var count: c_ulong = 0;
        var left: c_ulong = 0;
        var p: ?[*]u8 = null;
        _ = x11.XGetWindowProperty(c.d, w, g.atom.aware, 0, 1, 0, 0, &kind, &fmt, &count, &left, &p);
        if (p) |q| _ = x11.XFree(q);
        return kind != 0;
    }

    pub fn release(g: *Drag, c: *Client) void {
        const out = &g.out;
        if (!out.on or out.released) return;
        out.released = true;
        out.since = zdos.millis();
        _ = x11.XUngrabPointer(c.d, 0);
        if (out.own != 0) {
            g.toOwn(c, K.drag_drop);
            return g.over(c, events.Drop.move);
        }
        g.settle(c);
    }

    pub fn ready(g: *Drag, c: *Client, ok: bool) void {
        if (!g.out.on) return;
        g.out.ready = ok;
        if (ok) g.settle(c) else g.cancel(c);
    }

    // The drop, when all is known
    fn settle(g: *Drag, c: *Client) void {
        const out = &g.out;
        if (!out.on or !out.released or out.waiting or out.sent) return;
        if (out.target == 0 or !out.accepted) return g.cancel(c);
        if (out.ready == null) return;
        out.sent = true;
        out.since = zdos.millis();
        send(c, out.target, g.atom.drop, .{ @bitCast(out.from), 0, 0, 0, 0 });
    }

    pub fn cancel(g: *Drag, c: *Client) void {
        const out = &g.out;
        if (!out.on) return;
        if (!out.released) _ = x11.XUngrabPointer(c.d, 0);
        if (out.own != 0) g.toOwn(c, K.drag_leave);
        if (out.target != 0 and !out.sent) send(c, out.target, g.atom.leave, .{ @bitCast(out.from), 0, 0, 0, 0 });
        g.over(c, 0);
    }

    fn over(g: *Drag, c: *Client, effect: u32) void {
        g.out.on = false;
        g.out.sent = false;
        g.out.target = 0;
        const h = c.host(g.out.window) catch return;
        c.add(h, K.drag_end, 0, 0, effect, 0);
    }

    // A target that doesn't answer
    pub fn tick(g: *Drag, c: *Client) void {
        const out = &g.out;
        if (!out.on or !(out.waiting or out.sent) or zdos.millis() - out.since < patience) return;
        if (out.sent) return g.over(c, events.Drop.copy);
        out.waiting = false;
        out.accepted = false;
        g.settle(c);
    }
};

fn send(c: *Client, to: Xid, kind: Xid, l: [5]c_long) void {
    var e: x11.Ev = .{ .pad = @splat(0) };
    e.msg = .{ .type = 33, .serial = 0, .send = 1, .d = c.d, .win = to, .kind = kind, .fmt = 32, .l = l };
    _ = x11.XSendEvent(c.d, to, 0, 0, &e);
    _ = x11.XFlush(c.d);
}
