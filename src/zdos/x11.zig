const std = @import("std");
const builtin = @import("builtin");
const zdos = @import("zdos.zig");
const gdi = @import("gdi/gdi.zig");
const events = @import("events.zig");
const Error = events.Error;
const Flag = events.Flag;
const EventKind = events.EventKind;
const Event = events.Event;
const Window = events.Window;
const Info = events.Info;

pub const Dpy = opaque {};
const Xid = c_ulong;
const Image = extern struct { w: c_int, h: c_int, xoff: c_int, format: c_int, data: ?[*]u8, order: c_int, unit: c_int, bit: c_int, pad: c_int, depth: c_int, bpl: c_int, bpp: c_int, rm: c_ulong, gm: c_ulong, bm: c_ulong, ob: ?*anyopaque, f: [6]?*anyopaque };
const Segment = extern struct { seg: Xid = 0, id: c_int = -1, addr: ?*anyopaque = null, read_only: c_int = 0 };
const Attributes = extern struct { back_pixmap: Xid = 0, back: c_ulong = 0, border_pixmap: Xid = 0, border: c_ulong = 0, gravity: c_int = 0, win_gravity: c_int = 0, store: c_int = 0, planes: c_ulong = 0, pixel: c_ulong = 0, save_under: c_int = 0, events: c_long = 0, no_propagate: c_long = 0, override: c_int = 0, colormap: Xid = 0, cursor: Xid = 0 };
const Hints = extern struct { flags: c_long, x: c_int, y: c_int, w: c_int, h: c_int, min_w: c_int, min_h: c_int, max_w: c_int, max_h: c_int, rest: [7]c_int = @splat(0) };
pub const Ev = extern union {
    type: c_int,
    any: extern struct { type: c_int, serial: c_ulong, send: c_int, d: ?*Dpy, win: Xid },
    key: extern struct { type: c_int, serial: c_ulong, send: c_int, d: ?*Dpy, win: Xid, root: Xid, sub: Xid, time: c_ulong, x: c_int, y: c_int, xr: c_int, yr: c_int, state: c_uint, code: c_uint, same: c_int },
    focus: extern struct { type: c_int, serial: c_ulong, send: c_int, d: ?*Dpy, win: Xid, mode: c_int, detail: c_int },
    conf: extern struct { type: c_int, serial: c_ulong, send: c_int, d: ?*Dpy, ev: Xid, win: Xid, x: c_int, y: c_int, w: c_int, h: c_int },
    msg: extern struct { type: c_int, serial: c_ulong, send: c_int, d: ?*Dpy, win: Xid, kind: Xid, fmt: c_int, l: [5]c_long },
    req: extern struct { type: c_int, serial: c_ulong, send: c_int, d: ?*Dpy, owner: Xid, requestor: Xid, selection: Xid, target: Xid, property: Xid, time: c_ulong },
    sel: extern struct { type: c_int, serial: c_ulong, send: c_int, d: ?*Dpy, requestor: Xid, selection: Xid, target: Xid, property: Xid, time: c_ulong },
    pad: [24]c_long,
};

const Drag = @import("x11_drag.zig").Drag;

extern fn XOpenDisplay(?[*:0]const u8) ?*Dpy;
extern fn XCloseDisplay(*Dpy) c_int;
extern fn XDefaultScreen(*Dpy) c_int;
pub extern fn XRootWindow(*Dpy, c_int) Xid;
extern fn XDefaultVisual(*Dpy, c_int) ?*anyopaque;
extern fn XDefaultDepth(*Dpy, c_int) c_int;
extern fn XDefaultGC(*Dpy, c_int) ?*anyopaque;
extern fn XCreateWindow(*Dpy, Xid, c_int, c_int, c_uint, c_uint, c_uint, c_int, c_uint, ?*anyopaque, c_ulong, *Attributes) Xid;
extern fn XSetWMNormalHints(*Dpy, Xid, *Hints) void;
extern fn XDisplayWidth(*Dpy, c_int) c_int;
extern fn XDisplayHeight(*Dpy, c_int) c_int;
extern fn XMapRaised(*Dpy, Xid) c_int;
extern fn XUnmapWindow(*Dpy, Xid) c_int;
extern fn XDestroyWindow(*Dpy, Xid) c_int;
extern fn XResizeWindow(*Dpy, Xid, c_uint, c_uint) c_int;
extern fn XMoveResizeWindow(*Dpy, Xid, c_int, c_int, c_uint, c_uint) c_int;
pub extern fn XQueryPointer(*Dpy, Xid, *Xid, *Xid, *c_int, *c_int, *c_int, *c_int, *c_uint) c_int;
extern fn XSetErrorHandler(?*const fn (*Dpy, *anyopaque) callconv(.c) c_int) ?*anyopaque;
extern fn XTranslateCoordinates(*Dpy, Xid, Xid, c_int, c_int, *c_int, *c_int, *Xid) c_int;
pub extern fn XInternAtom(*Dpy, [*:0]const u8, c_int) Xid;
extern fn XSetWMProtocols(*Dpy, Xid, [*]Xid, c_int) c_int;
extern fn XChangeProperty(*Dpy, Xid, Xid, Xid, c_int, c_int, [*]const u8, c_int) c_int;
extern fn XSelectInput(*Dpy, Xid, c_long) c_int;
extern fn XPending(*Dpy) c_int;
extern fn XNextEvent(*Dpy, *Ev) c_int;
extern fn XPeekEvent(*Dpy, *Ev) c_int;
pub extern fn XFlush(*Dpy) c_int;
extern fn XSync(*Dpy, c_int) c_int;
extern fn XConnectionNumber(*Dpy) c_int;
extern fn XPutImage(*Dpy, Xid, ?*anyopaque, *Image, c_int, c_int, c_int, c_int, c_uint, c_uint) c_int;
extern fn XCreateImage(*Dpy, ?*anyopaque, c_uint, c_int, c_int, ?[*]u8, c_uint, c_uint, c_int, c_int) ?*Image;
extern fn XCreateFontCursor(*Dpy, c_uint) Xid;
extern fn XDefineCursor(*Dpy, Xid, Xid) c_int;
pub extern fn XGrabPointer(*Dpy, Xid, c_int, c_uint, c_int, c_int, Xid, Xid, c_ulong) c_int;
pub extern fn XUngrabPointer(*Dpy, c_ulong) c_int;
pub extern fn XSetSelectionOwner(*Dpy, Xid, Xid, c_ulong) c_int;
extern fn XGetSelectionOwner(*Dpy, Xid) Xid;
pub extern fn XConvertSelection(*Dpy, Xid, Xid, Xid, Xid, c_ulong) c_int;
pub extern fn XGetWindowProperty(*Dpy, Xid, Xid, c_long, c_long, c_int, Xid, *Xid, *c_int, *c_ulong, *c_ulong, *?[*]u8) c_int;
pub extern fn XSendEvent(*Dpy, Xid, c_int, c_long, *Ev) c_int;
pub extern fn XFree(*anyopaque) c_int;
extern fn XOpenIM(*Dpy, ?*anyopaque, ?[*:0]u8, ?[*:0]u8) ?*anyopaque;
extern fn XCreateIC(?*anyopaque, ...) ?*anyopaque;
extern fn XSetICFocus(?*anyopaque) void;
extern fn XFilterEvent(*Ev, Xid) c_int;
extern fn XSetLocaleModifiers([*:0]const u8) ?[*:0]u8;
extern fn Xutf8LookupString(?*anyopaque, *Ev, [*]u8, c_int, *Xid, *c_int) c_int;
extern fn XGetDefault(*Dpy, [*:0]const u8, [*:0]const u8) ?[*:0]const u8;
extern fn XLookupString(*Ev, [*]u8, c_int, *Xid, ?*anyopaque) c_int;
extern fn XLookupKeysym(*Ev, c_int) Xid;
extern fn XkbSetDetectableAutoRepeat(*Dpy, c_int, ?*c_int) c_int;
extern fn XShmQueryExtension(*Dpy) c_int;
extern fn XShmAttach(*Dpy, *Segment) c_int;
extern fn XShmDetach(*Dpy, *Segment) c_int;
extern fn XShmCreateImage(*Dpy, ?*anyopaque, c_uint, c_int, ?[*]u8, *Segment, c_uint, c_uint) ?*Image;
extern fn XShmPutImage(*Dpy, Xid, ?*anyopaque, *Image, c_int, c_int, c_int, c_int, c_uint, c_uint, c_int) c_int;
extern fn shmget(c_int, usize, c_int) c_int;
extern fn shmat(c_int, ?*const anyopaque, c_int) *anyopaque;
extern fn shmdt(*const anyopaque) c_int;
extern fn shmctl(c_int, c_int, ?*anyopaque) c_int;
extern fn setlocale(c_int, [*:0]const u8) ?[*:0]u8;

pub const Host = struct {
    id: u32,
    xid: Xid,
    ic: ?*anyopaque = null,
    img: ?*Image = null,
    seg: Segment = .{},
    pixels: []u32 = &.{},
    w: i32,
    h: i32,
    x: i32,
    y: i32,
    popup: bool,
    fixed: bool = false,
};

const input_mask = 1 | 2 | 4 | 8 | 0x10 | 0x20 | 0x40 | 0x8000 | 0x20000 | 0x200000;

pub const Client = struct {
    pub const Pointer = events.Pointer;
    d: *Dpy,
    scr: c_int,
    shm: bool,
    im: ?*anyopaque,
    del: Xid,
    utf8: Xid,
    clip: Xid,
    prop: Xid,
    targets: Xid,
    drag: Drag,
    wake: [2]std.posix.fd_t,
    dpi: u32 = 96,
    hosts: std.ArrayListUnmanaged(*Host) = .empty,
    last_id: u32 = 0,
    queue: std.fifo.LinearFifo(Event, .Dynamic),
    own: []u8 = &.{},
    shape: events.Pointer = .arrow,
    cursors: [10]Xid = @splat(0),
    held_keys: c_uint = 0,

    pub fn connect() Error!Client {
        const every_category = if (builtin.os.tag == .linux) 6 else 0;
        _ = setlocale(every_category, "");
        const d = XOpenDisplay(null) orelse return error.NoServer;
        // the target of a drag may be gone at any time:
        _ = XSetErrorHandler(&ignore);
        _ = XSetLocaleModifiers("");
        _ = XkbSetDetectableAutoRepeat(d, 1, null);
        const property_changes = 0x400000;
        _ = XSelectInput(d, XRootWindow(d, XDefaultScreen(d)), property_changes);
        return .{
            .d = d,
            .scr = XDefaultScreen(d),
            .shm = XShmQueryExtension(d) != 0,
            .im = XOpenIM(d, null, null, null),
            .del = XInternAtom(d, "WM_DELETE_WINDOW", 0),
            .utf8 = XInternAtom(d, "UTF8_STRING", 0),
            .clip = XInternAtom(d, "CLIPBOARD", 0),
            .prop = XInternAtom(d, "P9CLIENT_SELECTION", 0),
            .targets = XInternAtom(d, "TARGETS", 0),
            .drag = .init(d),
            .wake = std.posix.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true }) catch return error.NoServer,
            .dpi = dpiOf(d),
            .queue = .init(zdos.allocator),
        };
    }

    pub fn disconnect(c: *Client) void {
        while (c.hosts.items.len > 0) c.drop(c.hosts.items.len - 1);
        c.hosts.deinit(zdos.allocator);
        c.queue.deinit();
        _ = XCloseDisplay(c.d);
    }

    pub fn info(c: *Client) Error!Info {
        const w = XDisplayWidth(c.d, c.scr);
        const h = XDisplayHeight(c.d, c.scr);
        return .{ .width = w, .height = h, .dpi = c.dpi, .work = .{ .right = w, .bottom = h } };
    }

    pub fn look(c: *Client) Error!events.Look {
        return .{ .light = false, .dpi = c.dpi };
    }

    pub fn setLimits(c: *Client, w: *const Window, min_w: i32, min_h: i32, _: i32, _: i32) Error!void {
        const h = try c.host(w.id);
        var hints: Hints = .{ .flags = 16, .x = 0, .y = 0, .w = 0, .h = 0, .min_w = min_w, .min_h = min_h, .max_w = 0, .max_h = 0 };
        XSetWMNormalHints(c.d, h.xid, &hints);
    }

    // By any thread
    pub fn poke(c: *Client) void {
        _ = std.posix.write(c.wake[1], "x") catch {};
    }

    pub fn dragStart(c: *Client, w: u32, paths: []const u8, _: u32, _: u32) Error!void {
        try c.drag.start(c, try c.host(w), paths);
    }
    pub fn dragReady(c: *Client, ok: bool) void {
        c.drag.ready(c, ok);
    }
    pub fn dragAnswer(c: *Client, _: u32, effect: u32) void {
        c.drag.answer(c, effect);
    }
    pub fn dragDone(c: *Client, _: u32) void {
        c.drag.done(c);
    }
    pub fn dragData(c: *Client, al: std.mem.Allocator) ?events.Dragged {
        return .{ .data = al.dupe(u8, c.drag.in.paths) catch return null, .format = events.Drop.files };
    }

    fn dropTaken(c: *Client, h: *const Host, property: Xid) void {
        var kind: Xid = 0;
        var fmt: c_int = 0;
        var count: c_ulong = 0;
        var left: c_ulong = 0;
        var p: ?[*]u8 = null;
        if (property != 0) _ = XGetWindowProperty(c.d, h.xid, property, 0, 1 << 20, 1, 0, &kind, &fmt, &count, &left, &p);
        defer if (p) |q| {
            _ = XFree(q);
        };
        c.drag.taken(c, h, if (p) |q| q[0..count] else "");
    }

    pub fn hostOf(c: *Client, xid: Xid) ?*Host {
        for (c.hosts.items) |h| if (h.xid == xid) return h;
        return null;
    }

    pub fn host(c: *Client, id: u32) Error!*Host {
        for (c.hosts.items) |h| if (h.id == id) return h;
        return error.BadWindow;
    }

    pub fn create(c: *Client, title: []const u8, x: i32, y: i32, w: i32, h: i32, flags: u32) Error!Window {
        const popup = flags & Flag.popup != 0;
        var at: Attributes = .{ .events = input_mask, .override = @intFromBool(popup) };
        const xid = XCreateWindow(c.d, XRootWindow(c.d, c.scr), @max(0, x), @max(0, y), @intCast(w), @intCast(h), 0, 0, 1, null, 1 | 0x200 | 0x800, &at);
        const n = try zdos.allocator.create(Host);
        c.last_id += 1;
        n.* = .{ .id = c.last_id, .xid = xid, .w = w, .h = h, .x = @max(0, x), .y = @max(0, y), .popup = popup };
        try c.hosts.append(zdos.allocator, n);
        if (!popup) {
            const names = "p9client\x00P9client\x00";
            _ = XSetWMProtocols(c.d, xid, @ptrCast(&c.del), 1);
            if (flags & Flag.fixed != 0) {
                n.fixed = true;
                c.fix(xid, w, h);
            }
            _ = XChangeProperty(c.d, xid, XInternAtom(c.d, "WM_CLASS", 0), 31, 8, 0, names, names.len);
            _ = XChangeProperty(c.d, xid, c.drag.atom.aware, 4, 32, 0, @ptrCast(&@as(c_ulong, 5)), 1);
            c.setIcon(xid);
            if (c.im) |im| n.ic = XCreateIC(im, "inputStyle", @as(c_long, 0x408), "clientWindow", xid, "focusWindow", xid, @as(?*anyopaque, null));
        }
        const win = Window{ .id = n.id, .surface = try c.picture(n), .x = n.x, .y = n.y, .dpi = c.dpi };
        try c.setTitle(&win, title);
        if (flags & Flag.hidden == 0) try c.show(&win, true);
        return win;
    }

    fn fix(c: *Client, xid: Xid, w: i32, h: i32) void {
        var hints: Hints = .{ .flags = 16 | 32, .x = 0, .y = 0, .w = 0, .h = 0, .min_w = w, .min_h = h, .max_w = w, .max_h = h };
        XSetWMNormalHints(c.d, xid, &hints);
    }

    fn setIcon(c: *Client, xid: Xid) void {
        const px = @embedFile("app_icon");
        const side = 64;
        const all = zdos.allocator.alloc(c_ulong, 2 + side * side) catch return;
        defer zdos.allocator.free(all);
        all[0] = side;
        all[1] = side;
        for (all[2..], 0..) |*o, i| o.* = std.mem.readInt(u32, px[i * 4 ..][0..4], .little);
        _ = XChangeProperty(c.d, xid, XInternAtom(c.d, "_NET_WM_ICON", 0), 6, 32, 0, @ptrCast(all.ptr), @intCast(all.len));
    }

    fn release(c: *Client, h: *Host) void {
        if (h.img) |i| {
            if (h.seg.addr) |a| {
                _ = XShmDetach(c.d, &h.seg);
                _ = XSync(c.d, 0);
                _ = shmdt(a);
            } else zdos.allocator.free(h.pixels);
            _ = XFree(i);
        }
        h.img = null;
        h.seg = .{};
    }

    fn picture(c: *Client, h: *Host) Error!gdi.Surface {
        c.release(h);
        const count: usize = @intCast(h.w * h.h);
        const visual = XDefaultVisual(c.d, c.scr);
        const depth: c_uint = @intCast(XDefaultDepth(c.d, c.scr));
        if (c.shm) {
            h.img = XShmCreateImage(c.d, visual, depth, 2, null, &h.seg, @intCast(h.w), @intCast(h.h)) orelse return error.OutOfMemory;
            h.seg.id = shmget(0, count * 4, 0o1600);
            if (h.seg.id < 0) return error.OutOfMemory;
            h.seg.addr = shmat(h.seg.id, null, 0);
            h.img.?.data = @ptrCast(h.seg.addr);
            _ = XShmAttach(c.d, &h.seg);
            _ = XSync(c.d, 0);
            // gone with the last process that has it attached:
            _ = shmctl(h.seg.id, 0, null);
            h.pixels = @as([*]u32, @ptrCast(@alignCast(h.seg.addr.?)))[0..count];
        } else {
            h.pixels = try zdos.allocator.alloc(u32, count);
            h.img = XCreateImage(c.d, visual, depth, 2, 0, @ptrCast(h.pixels.ptr), @intCast(h.w), @intCast(h.h), 32, 0) orelse return error.OutOfMemory;
        }
        return .{ .pixels = h.pixels.ptr, .width = h.w, .height = h.h, .stride = h.w };
    }

    fn drop(c: *Client, i: usize) void {
        const h = c.hosts.orderedRemove(i);
        if (h.popup) _ = XUngrabPointer(c.d, 0);
        c.release(h);
        _ = XDestroyWindow(c.d, h.xid);
        _ = XFlush(c.d);
        zdos.allocator.destroy(h);
    }

    pub fn destroy(c: *Client, w: *const Window) void {
        for (c.hosts.items, 0..) |h, i| if (h.id == w.id) return c.drop(i);
    }

    pub fn show(c: *Client, w: *const Window, on: bool) Error!void {
        const h = try c.host(w.id);
        _ = if (on) XMapRaised(c.d, h.xid) else XUnmapWindow(c.d, h.xid);
        _ = XFlush(c.d);
    }

    pub fn setTitle(c: *Client, w: *const Window, title: []const u8) Error!void {
        const h = try c.host(w.id);
        for ([_]Xid{ XInternAtom(c.d, "_NET_WM_NAME", 0), 39 }) |p| _ = XChangeProperty(c.d, h.xid, p, c.utf8, 8, 0, title.ptr, @intCast(title.len));
    }

    pub fn put(c: *Client, w: *const Window, r: gdi.Rect) Error!void {
        c.blit(try c.host(w.id), r.intersect(w.surface.bounds()));
    }

    fn blit(c: *Client, h: *const Host, a: gdi.Rect) void {
        if (a.isEmpty() or h.img == null) return;
        const gc = XDefaultGC(c.d, c.scr);
        _ = if (c.shm)
            XShmPutImage(c.d, h.xid, gc, h.img.?, a.left, a.top, a.left, a.top, @intCast(a.width()), @intCast(a.height()), 0)
        else
            XPutImage(c.d, h.xid, gc, h.img.?, a.left, a.top, a.left, a.top, @intCast(a.width()), @intCast(a.height()));
    }

    // Until the server has read the picture, so it may be drawn on again
    pub fn settle(c: *Client) void {
        _ = XSync(c.d, 0);
    }

    pub fn present(c: *Client, w: *const Window, r: gdi.Rect) Error!void {
        try c.put(w, r);
        c.settle();
    }

    pub fn refresh(c: *Client, w: *Window) Error!void {
        const h = try c.host(w.id);
        if (w.surface.width != h.w or w.surface.height != h.h) w.surface = try c.picture(h);
        w.x = h.x;
        w.y = h.y;
    }

    pub fn move(c: *Client, w: *Window, x: i32, y: i32, width: i32, height: i32) Error!void {
        const h = try c.host(w.id);
        if (h.fixed) c.fix(h.xid, width, height);
        _ = if (x == h.x and y == h.y) XResizeWindow(c.d, h.xid, @intCast(width), @intCast(height)) else XMoveResizeWindow(c.d, h.xid, x, y, @intCast(width), @intCast(height));
        h.* = .{ .id = h.id, .xid = h.xid, .ic = h.ic, .img = h.img, .seg = h.seg, .pixels = h.pixels, .popup = h.popup, .fixed = h.fixed, .x = x, .y = y, .w = width, .h = height };
        try c.refresh(w);
    }

    pub fn setOwner(c: *Client, w: *const Window, owner: u32, modal: bool) Error!void {
        _ = modal;
        const h = try c.host(w.id);
        const o = c.host(owner) catch return;
        _ = XChangeProperty(c.d, h.xid, 68, 33, 32, 0, @ptrCast(&o.xid), 1);
    }

    // A menu takes the pointer, so that a click elsewhere closes it
    pub fn activate(c: *Client, w: *const Window) Error!void {
        const h = try c.host(w.id);
        if (h.popup) _ = XGrabPointer(c.d, h.xid, 1, 4 | 8 | 0x40, 1, 1, 0, 0, 0);
    }

    pub fn setPointer(c: *Client, shape: Pointer) Error!void {
        if (c.shape == shape) return;
        c.shape = shape;
        const x = c.cursor(shape);
        for (c.hosts.items) |h| if (!h.popup) {
            _ = XDefineCursor(c.d, h.xid, x);
        };
    }

    pub fn cursor(c: *Client, shape: Pointer) Xid {
        const i = @intFromEnum(shape);
        const font = [_]c_uint{ 68, 68, 108, 116, 14, 12, 60, 152, 68, 94 };
        if (c.cursors[i] == 0) c.cursors[i] = XCreateFontCursor(c.d, font[i]);
        return c.cursors[i];
    }

    pub fn setClipboard(c: *Client, text: []const u8) Error!void {
        zdos.allocator.free(c.own);
        c.own = try zdos.allocator.dupe(u8, text);
        if (c.hosts.items.len > 0) _ = XSetSelectionOwner(c.d, c.clip, c.hosts.items[0].xid, 0);
    }

    pub fn getClipboard(c: *Client, buf: []u8) Error!usize {
        const owner = XGetSelectionOwner(c.d, c.clip);
        if (owner == 0 or c.hosts.items.len == 0) return 0;
        const me = c.hosts.items[0].xid;
        if (owner == me) {
            const n = @min(buf.len, c.own.len);
            @memcpy(buf[0..n], c.own[0..n]);
            return c.own.len;
        }
        _ = XConvertSelection(c.d, c.clip, c.utf8, c.prop, me, 0);
        const end = zdos.millis() + 1000;
        while (zdos.millis() < end) : (std.time.sleep(2 * std.time.ns_per_ms)) {
            while (XPending(c.d) > 0) {
                var e: Ev = undefined;
                _ = XNextEvent(c.d, &e);
                if (e.type != 31) {
                    c.translate(&e);
                    continue;
                }
                if (e.sel.property == 0) return 0;
                var kind: Xid = 0;
                var fmt: c_int = 0;
                var count: c_ulong = 0;
                var left: c_ulong = 0;
                var p: ?[*]u8 = null;
                _ = XGetWindowProperty(c.d, me, c.prop, 0, 1 << 22, 1, 0, &kind, &fmt, &count, &left, &p);
                const q = p orelse return 0;
                defer _ = XFree(q);
                const n = @min(buf.len, count);
                @memcpy(buf[0..n], q[0..n]);
                return count;
            }
        }
        return 0;
    }

    fn serve(c: *Client, q: @FieldType(Ev, "req")) void {
        var r: Ev = .{ .pad = @splat(0) };
        r.sel = .{ .type = 31, .serial = 0, .send = 1, .d = c.d, .requestor = q.requestor, .selection = q.selection, .target = q.target, .property = q.property, .time = q.time };
        const dragged = q.selection == c.drag.atom.selection;
        if (q.target == c.targets) {
            const l = [_]Xid{ c.targets, if (dragged) c.drag.atom.list else c.utf8, if (dragged) c.drag.atom.list else 31 };
            _ = XChangeProperty(c.d, q.requestor, q.property, 4, 32, 0, @ptrCast(&l), l.len);
        } else if (dragged) {
            if (q.target == c.drag.atom.list) {
                _ = XChangeProperty(c.d, q.requestor, q.property, q.target, 8, 0, c.drag.out.list.ptr, @intCast(c.drag.out.list.len));
            } else r.sel.property = 0;
        } else if (q.target == c.utf8 or q.target == 31) {
            _ = XChangeProperty(c.d, q.requestor, q.property, q.target, 8, 0, c.own.ptr, @intCast(c.own.len));
        } else r.sel.property = 0;
        _ = XSendEvent(c.d, q.requestor, 0, 0, &r);
        _ = XFlush(c.d);
    }

    pub fn queueEvent(c: *Client, e: Event) bool {
        c.queue.writeItem(e) catch return false;
        return true;
    }

    pub fn nextEvent(c: *Client) ?Event {
        while (c.queue.count == 0 and XPending(c.d) > 0) {
            var e: Ev = undefined;
            _ = XNextEvent(c.d, &e);
            if (XFilterEvent(&e, 0) == 0) c.translate(&e);
        }
        return c.queue.readItem();
    }

    // Until an event, a poke, or the time
    pub fn waitAny(c: *Client, ms: ?u32) Error!bool {
        if (c.queue.count > 0 or XPending(c.d) > 0) return true;
        _ = XFlush(c.d);
        var fds = [_]std.posix.pollfd{ .{ .fd = XConnectionNumber(c.d), .events = 1, .revents = 0 }, .{ .fd = c.wake[0], .events = 1, .revents = 0 } };
        _ = std.posix.poll(&fds, if (ms) |v| @intCast(v) else -1) catch {};
        var b: [64]u8 = undefined;
        _ = std.posix.read(c.wake[0], &b) catch 0;
        c.drag.tick(c);
        return true;
    }

    pub fn add(c: *Client, h: *const Host, kind: u32, x: i32, y: i32, a: u32, b: u32) void {
        _ = c.queueEvent(.{ .kind = kind, .window = h.id, .x = x, .y = y, .a = a, .b = b });
    }

    fn translate(c: *Client, e: *Ev) void {
        const K = EventKind;
        if (e.type == 30) return c.serve(e.req);
        const xid = if (e.type == 22) e.conf.win else e.any.win;
        if (e.type == 28 and xid == XRootWindow(c.d, c.scr) and c.hosts.items.len > 0) {
            const dpi = dpiNow(c.d, xid) orelse return;
            if (dpi == c.dpi) return;
            c.dpi = dpi;
            return c.add(c.hosts.items[0], K.settings, 0, 0, 0, 0);
        }
        const h = for (c.hosts.items) |h| {
            if (h.xid == xid) break h;
        } else return;
        const top = c.hosts.items[c.hosts.items.len - 1];
        const k = e.key;
        if (e.type >= 2 and e.type <= 6) c.held_keys = k.state;
        if (e.type >= 4 and e.type <= 6) {}
        if (c.drag.out.on) switch (e.type) {
            2 => if (scanCode(k.code) == 1) return c.drag.cancel(c),
            5 => if (k.code == 1) return c.drag.release(c),
            6 => return c.drag.motion(c),
            else => {},
        };
        switch (e.type) {
            2, 3 => {
                // a menu has no focus of its own:
                const to = if (top.popup) top else h;
                const code = named(e) orelse scanCode(k.code) orelse return;
                c.add(to, if (e.type == 2) K.key_down else K.key_up, 0, 0, code, mods(k.state));
                if (e.type == 3) return;
                var b: [32]u8 = undefined;
                var sym: Xid = 0;
                var status: c_int = 0;
                const n = if (h.ic) |ic| Xutf8LookupString(ic, e, &b, b.len, &sym, &status) else latin(e, &b);
                if (n <= 0 or n > b.len) return;
                var it = (std.unicode.Utf8View.init(b[0..@intCast(n)]) catch return).iterator();
                while (it.nextCodepoint()) |cp| if (cp >= 32 and cp != 127) c.add(to, K.char, 0, 0, cp, mods(k.state));
            },
            4, 5 => {
                if (k.code == 4 or k.code == 5) {
                    if (e.type == 4) c.add(h, K.wheel, k.x, k.y, if (k.code == 4) 1 else @bitCast(@as(i32, -1)), mods(k.state));
                    return;
                }
                if (k.code == 6 or k.code == 7) {
                    if (e.type == 4) c.add(h, K.wheel, k.x, k.y, if (k.code == 6) 1 else @bitCast(@as(i32, -1)), mods(k.state) | zdos.Mod.left_shift);
                    return;
                }
                if (k.code > 3) return;
                if (top.popup and (!h.popup or k.x < 0 or k.y < 0 or k.x >= h.w or k.y >= h.h)) {
                    if (e.type == 4) c.add(top, K.activate, 0, 0, 0, 0);
                    return;
                }
                c.add(h, if (e.type == 4) K.button_down else K.button_up, k.x, k.y, ([_]u32{ 1, 4, 2 })[k.code - 1], mods(k.state));
            },
            6 => {
                while (XPending(c.d) > 0) {
                    var f: Ev = undefined;
                    _ = XPeekEvent(c.d, &f);
                    if (f.type != 6 or f.key.win != xid) break;
                    _ = XNextEvent(c.d, e);
                }
                c.add(h, K.mouse_move, e.key.x, e.key.y, 0, mods(e.key.state));
            },
            8 => {
                c.add(h, K.mouse_leave, 0, 0, 0, 0);
            },
            9 => {
                if (h.ic) |ic| XSetICFocus(ic);
                c.add(h, K.activate, 0, 0, 1, 0);
            },
            10 => {
                const by_a_grab = e.focus.mode == 1;
                // a menu has no focus to lose:
                if (top.popup and !by_a_grab) c.add(top, K.activate, 0, 0, 0, 0);
                c.add(h, K.activate, 0, 0, 0, 0);
            },
            12 => {
                // the toolkit's dialogs don't know that a picture can get lost:
                c.blit(h, .{ .right = h.w, .bottom = h.h });
                c.add(h, K.expose, 0, 0, 0, 0);
            },
            22 => {
                var child: Xid = 0;
                _ = XTranslateCoordinates(c.d, xid, XRootWindow(c.d, c.scr), 0, 0, &h.x, &h.y, &child);
                c.add(h, K.moved, h.x, h.y, 0, 0);
                if (e.conf.w == h.w and e.conf.h == h.h) return;
                h.w = e.conf.w;
                h.h = e.conf.h;
                c.add(h, K.size, h.w, h.h, 0, 0);
            },
            31 => if (e.sel.selection == c.drag.atom.selection) c.dropTaken(h, e.sel.property),
            33 => if (!c.drag.message(c, h, e.msg.kind, e.msg.l) and e.msg.l[0] == @as(c_long, @bitCast(c.del))) c.add(h, K.close, 0, 0, 0, 0),
            else => {},
        }
    }
};

fn ignore(_: *Dpy, _: *anyopaque) callconv(.c) c_int {
    return 0;
}

fn dpiOf(d: *Dpy) u32 {
    const v = XGetDefault(d, "Xft", "dpi") orelse return 96;
    return dpiFrom(std.mem.span(v));
}

// XGetDefault only knows what was there when the display was opened
fn dpiNow(d: *Dpy, root: Xid) ?u32 {
    const resource_manager = 23;
    const string = 31;
    var kind: Xid = 0;
    var bits: c_int = 0;
    var n: c_ulong = 0;
    var rest: c_ulong = 0;
    var p: ?[*]u8 = null;
    if (XGetWindowProperty(d, root, resource_manager, 0, 1 << 20, 0, string, &kind, &bits, &n, &rest, &p) != 0) return null;
    const text = p orelse return null;
    defer _ = XFree(text);
    var lines = std.mem.tokenizeScalar(u8, text[0..n], '\n');
    while (lines.next()) |l| if (std.mem.startsWith(u8, l, "Xft.dpi:")) return dpiFrom(std.mem.trim(u8, l["Xft.dpi:".len..], " \t"));
    return 96;
}

fn dpiFrom(v: []const u8) u32 {
    const n = std.fmt.parseFloat(f32, v) catch return 96;
    return if (n >= 72 and n <= 480) @intFromFloat(n) else 96;
}

// Without an input method: XLookupString gives Latin-1
fn latin(e: *Ev, b: *[32]u8) c_int {
    var one: [4]u8 = undefined;
    var sym: Xid = 0;
    if (XLookupString(e, &one, one.len, &sym, null) != 1) return 0;
    return std.unicode.utf8Encode(one[0], b) catch 0;
}

fn mods(s: c_uint) u32 {
    const M = zdos.Mod;
    var m: u32 = 0;
    for ([_][2]u32{ .{ 1, M.left_shift }, .{ 2, M.caps_lock }, .{ 4, M.left_ctrl }, .{ 8, M.left_alt }, .{ 0x10, M.num_lock }, .{ 0x40, M.left_logo } }) |p| {
        if (s & p[0] != 0) m |= p[1];
    }
    return m;
}

// The BSDs' own keyboard drivers number these keys differently
fn named(e: *Ev) ?u32 {
    if (builtin.os.tag == .linux) return null;
    return switch (XLookupKeysym(e, 0)) {
        0xFF50 => 0xE047,
        0xFF51 => 0xE04B,
        0xFF52 => 0xE048,
        0xFF53 => 0xE04D,
        0xFF54 => 0xE050,
        0xFF55 => 0xE049,
        0xFF56 => 0xE051,
        0xFF57 => 0xE04F,
        0xFF63 => 0xE052,
        0xFFFF => 0xE053,
        0xFF8D => 0xE01C,
        0xFFAF => 0xE035,
        0xFFE4 => 0xE01D,
        0xFFEA => 0xE038,
        else => null,
    };
}

// X's key codes are Linux's and 8, which are the PC's scan codes up to F12
fn scanCode(key: u32) ?u32 {
    const k = key -% 8;
    return switch (k) {
        1...88 => k,
        96 => 0xE01C,
        97 => 0xE01D,
        98 => 0xE035,
        100 => 0xE038,
        102...104 => 0xE047 + k - 102,
        105 => 0xE04B,
        106 => 0xE04D,
        107...111 => 0xE04F + k - 107,
        125...127 => 0xE05B + k - 125,
        else => null,
    };
}
