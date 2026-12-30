// The Objective-C runtime, loaded at run time: any system can build this
const std = @import("std");
const builtin = @import("builtin");
const gdi = @import("gdi/gdi.zig");
const zdos = @import("zdos.zig");
const events = @import("events.zig");
const drag = @import("cocoa_drag.zig");
const Error = events.Error;
const Event = events.Event;
const Flag = events.Flag;
const K = events.EventKind;
const M = zdos.Mod;
const Window = events.Window;
const a = zdos.allocator;
pub const P = ?*anyopaque;
pub const Point = extern struct { x: f64 = 0, y: f64 = 0 };
pub const Box = extern struct { x: f64 = 0, y: f64 = 0, w: f64 = 0, h: f64 = 0 };

const Api = struct {
    objc_getClass: *const fn ([*:0]const u8) callconv(.c) P,
    sel_registerName: *const fn ([*:0]const u8) callconv(.c) P,
    objc_msgSend: *const fn () callconv(.c) void,
    objc_msgSend_stret: *const fn () callconv(.c) void,
    objc_allocateClassPair: *const fn (P, [*:0]const u8, usize) callconv(.c) P,
    objc_registerClassPair: *const fn (P) callconv(.c) void,
    class_addMethod: *const fn (P, P, *const anyopaque, [*:0]const u8) callconv(.c) bool,
    objc_autoreleasePoolPush: *const fn () callconv(.c) P,
    objc_autoreleasePoolPop: *const fn (P) callconv(.c) void,
    CGColorSpaceCreateDeviceRGB: *const fn () callconv(.c) P,
    CGDataProviderCreateWithCFData: *const fn (P) callconv(.c) P,
    CGDataProviderRelease: *const fn (P) callconv(.c) void,
    CGImageCreate: *const fn (usize, usize, usize, usize, usize, P, u32, P, ?*const f64, bool, i32) callconv(.c) P,
    CGImageRelease: *const fn (P) callconv(.c) void,
    CFDataCreate: *const fn (P, [*]const u8, isize) callconv(.c) P,
    CFRelease: *const fn (P) callconv(.c) void,
};
var x: Api = undefined;
const places = [_][]const u8{
    "/usr/lib/libobjc.A.dylib",
    "/System/Library/Frameworks/AppKit.framework/AppKit",
    "/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
    "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
    "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
};

fn load() bool {
    var l: [places.len]?std.DynLib = undefined;
    for (&l, places) |*q, n| q.* = std.DynLib.open(n) catch null;
    inline for (@typeInfo(Api).@"struct".fields) |f| {
        const got = for (&l) |*q| {
            if (q.*) |*d| if (d.lookup(f.type, f.name)) |v| break v;
        } else null;
        // only Intel has it:
        if (got) |v| @field(x, f.name) = v else if (!std.mem.eql(u8, f.name, "objc_msgSend_stret")) return false;
    }
    return true;
}

pub fn class(name: [*:0]const u8) P {
    return x.objc_getClass(name);
}

pub fn send(comptime R: type, o: P, name: [*:0]const u8, args: anytype) R {
    const fields = @typeInfo(@TypeOf(args)).@"struct".fields;
    const F = comptime blk: {
        var p: [fields.len + 2]std.builtin.Type.Fn.Param = undefined;
        p[0] = .{ .is_generic = false, .is_noalias = false, .type = P };
        p[1] = p[0];
        for (fields, 2..) |f, i| p[i] = .{ .is_generic = false, .is_noalias = false, .type = f.type };
        const all = p;
        break :blk @Type(.{ .@"fn" = .{ .calling_convention = .c, .is_generic = false, .is_var_args = false, .return_type = R, .params = &all } });
    };
    // Intel returns large structs through memory:
    const f: *const F = @ptrCast(if (R == Box and builtin.cpu.arch == .x86_64) x.objc_msgSend_stret else x.objc_msgSend);
    return @call(.auto, f, .{ o, x.sel_registerName(name) } ++ args);
}

pub fn string(s: []const u8) P {
    const z = a.dupeZ(u8, s) catch return null;
    defer a.free(z);
    return send(P, class("NSString"), "stringWithUTF8String:", .{@as([*:0]const u8, z.ptr)});
}

pub fn utf8(s: P) []const u8 {
    if (s == null) return "";
    return std.mem.span(send(?[*:0]const u8, s, "UTF8String", .{}) orelse return "");
}

const Host = struct {
    id: u32,
    win: P,
    view: P,
    pixels: []u32 = &.{},
    changed: bool = false,
    drawn: struct { w: i32 = 0, h: i32 = 0 } = .{},
    w: i32,
    h: i32,
    x: i32 = 0,
    y: i32 = 0,
    popup: bool,
    owner: P = null,

    fn holds(h: *const Host, px: i32, py: i32) bool {
        return px >= h.x and py >= h.y and px < h.x + h.w and py < h.y + h.h;
    }
};

// The methods AppKit calls get no context argument
var self: *Client = undefined;
pub fn current() *Client {
    return self;
}

pub const Client = struct {
    pub const Pointer = events.Pointer;
    app: P,
    delegate: P,
    views: P,
    space: P,
    scale: f64,
    hosts: std.ArrayListUnmanaged(*Host) = .empty,
    last_id: u32 = 0,
    queue: std.fifo.LinearFifo(Event, .Dynamic),
    dropped: []u8 = &.{},
    shape: Pointer = .arrow,
    held: u32 = 0, // the window that has the mouse until the button is up
    button: u32 = 0,
    over: u32 = 0,
    turned: Point = .{},
    effect: u32 = 0,
    stepping: bool = false,
    pinched: f64 = 0,
    idle: ?*const fn () void = null,

    pub fn connect() Error!Client {
        if (!load()) return error.NoServer;
        _ = x.objc_autoreleasePoolPush();
        const app = send(P, class("NSApplication"), "sharedApplication", .{}) orelse return error.NoServer;
        _ = send(bool, app, "setActivationPolicy:", .{@as(isize, 0)});

        const d = x.objc_allocateClassPair(class("NSObject"), "P9clientDelegate", 0);
        const v = x.objc_allocateClassPair(class("NSView"), "P9clientView", 0);
        const Method = struct { P, [*:0]const u8, *const anyopaque, [*:0]const u8 };
        for ([_]Method{
            .{ d, "windowShouldClose:", &on.shouldClose, "c@:@" },
            .{ d, "windowDidResize:", &on.resized, "v@:@" },
            .{ d, "windowDidMove:", &on.moved, "v@:@" },
            .{ d, "windowDidChangeBackingProperties:", &on.rescaled, "v@:@" },
            .{ d, "windowDidBecomeKey:", &on.gotKeys, "v@:@" },
            .{ d, "windowDidResignKey:", &on.lostKeys, "v@:@" },
            .{ d, "applicationDidResignActive:", &on.left, "v@:@" },
            .{ d, "applicationShouldTerminate:", &on.shouldQuit, "Q@:@" },
            .{ d, "tick:", &on.tick, "v@:@" },
            .{ v, "acceptsFirstResponder", &on.yes, "c@:" },
            .{ v, "viewDidChangeEffectiveAppearance", &on.recolored, "v@:" },
            .{ v, "draggingEntered:", &on.dragEntered, "Q@:@" },
            .{ v, "draggingUpdated:", &on.dragMoved, "Q@:@" },
            .{ v, "draggingExited:", &on.dragLeft, "v@:@" },
            .{ v, "performDragOperation:", &on.dropped, "c@:@" },
        }) |m| _ = x.class_addMethod(m[0], x.sel_registerName(m[1]), m[2], m[3]);
        for (drag.of_view) |m| _ = x.class_addMethod(v, x.sel_registerName(m[0]), m[1], m[2]);
        for (drag.of_delegate) |m| _ = x.class_addMethod(d, x.sel_registerName(m[0]), m[1], m[2]);
        x.objc_registerClassPair(d);
        x.objc_registerClassPair(v);

        const screen = send(P, class("NSScreen"), "mainScreen", .{});
        const delegate = send(P, send(P, d, "alloc", .{}), "init", .{});
        send(void, app, "setDelegate:", .{delegate});
        send(void, app, "finishLaunching", .{});
        return .{
            .app = app,
            .delegate = delegate,
            .views = v,
            .space = x.CGColorSpaceCreateDeviceRGB(),
            .scale = if (screen != null) send(f64, screen, "backingScaleFactor", .{}) else 1,
            .queue = .init(a),
        };
    }

    pub fn disconnect(c: *Client) void {
        while (c.hosts.items.len > 0) c.drop(c.hosts.items.len - 1);
        c.hosts.deinit(a);
        c.queue.deinit();
    }

    fn dots(c: *const Client, v: f64) i32 {
        return @intFromFloat(@round(v * c.scale));
    }
    fn points(c: *const Client, v: i32) f64 {
        return @as(f64, @floatFromInt(v)) / c.scale;
    }

    // Cocoa counts from the bottom of the first screen
    fn top() f64 {
        const f = send(Box, send(P, send(P, class("NSScreen"), "screens", .{}), "firstObject", .{}), "frame", .{});
        return f.h;
    }
    fn ours(c: *const Client, b: Box) gdi.Rect {
        return .xywh(c.dots(b.x), c.dots(top() - b.y - b.h), c.dots(b.w), c.dots(b.h));
    }
    fn theirs(c: *const Client, px: i32, py: i32, w: i32, h: i32) Box {
        return .{ .x = c.points(px), .y = top() - c.points(py) - c.points(h), .w = c.points(w), .h = c.points(h) };
    }

    pub fn info(c: *Client) Error!events.Info {
        const pool = x.objc_autoreleasePoolPush();
        defer x.objc_autoreleasePoolPop(pool);
        var right: i32 = 0;
        var bottom: i32 = 0;
        const list = send(P, class("NSScreen"), "screens", .{});
        for (0..send(usize, list, "count", .{})) |i| {
            const r = c.ours(send(Box, send(P, list, "objectAtIndex:", .{i}), "frame", .{}));
            right = @max(right, r.right);
            bottom = @max(bottom, r.bottom);
        }
        const main = send(P, class("NSScreen"), "mainScreen", .{});
        if (main == null) return error.NoServer;
        return .{ .width = right, .height = bottom, .dpi = c.dpi(), .work = c.ours(send(Box, main, "visibleFrame", .{})) };
    }

    fn dpi(c: *const Client) u32 {
        return @intFromFloat(@round(96 * c.scale));
    }

    pub fn look(c: *Client) Error!events.Look {
        const pool = x.objc_autoreleasePoolPush();
        defer x.objc_autoreleasePoolPop(pool);
        const style = utf8(send(P, send(P, class("NSUserDefaults"), "standardUserDefaults", .{}), "stringForKey:", .{string("AppleInterfaceStyle")}));
        return .{ .light = !std.mem.eql(u8, style, "Dark"), .dpi = c.dpi() };
    }

    fn host(c: *Client, id: u32) Error!*Host {
        for (c.hosts.items) |h| if (h.id == id) return h;
        return error.BadWindow;
    }
    fn of(c: *Client, win: P) ?*Host {
        for (c.hosts.items) |h| if (h.win == win) return h;
        return null;
    }

    pub fn create(c: *Client, title: []const u8, px: i32, py: i32, w: i32, h: i32, flags: u32) Error!Window {
        self = c;
        const pool = x.objc_autoreleasePoolPush();
        defer x.objc_autoreleasePoolPop(pool);
        const popup = flags & Flag.popup != 0;
        const titled = 1;
        const closable = 2;
        const minimizable = 4;
        const resizable = 8;
        var style: usize = titled | closable | minimizable | resizable;
        if (flags & Flag.fixed != 0) style &= ~@as(usize, resizable);
        if (flags & Flag.no_minimize != 0) style &= ~@as(usize, minimizable);
        if (popup) style = 0;
        const buffered: usize = 2;
        const win = send(P, send(P, class("NSWindow"), "alloc", .{}), "initWithContentRect:styleMask:backing:defer:", .{ c.theirs(px, py, w, h), style, buffered, false }) orelse return error.NoSlot;
        const view = send(P, send(P, c.views, "alloc", .{}), "init", .{});
        // a layer of its own, so that AppKit doesn't redraw it:
        const layer = send(P, class("CALayer"), "layer", .{});
        send(void, layer, "setContentsGravity:", .{string("topLeft")});
        send(void, view, "setLayer:", .{layer});
        send(void, view, "setWantsLayer:", .{true});
        send(void, win, "setContentView:", .{view});
        send(void, win, "setReleasedWhenClosed:", .{false});
        send(void, win, "setAcceptsMouseMovedEvents:", .{true});
        const entered_moved_always_visible: usize = 1 | 2 | 0x80 | 0x200;
        const area = send(P, send(P, class("NSTrackingArea"), "alloc", .{}), "initWithRect:options:owner:userInfo:", .{ Box{}, entered_moved_always_visible, view, @as(P, null) });
        send(void, view, "addTrackingArea:", .{area});
        send(void, area, "release", .{});
        if (popup) {
            const menu_level: isize = 101;
            send(void, win, "setLevel:", .{menu_level});
            send(void, win, "setHasShadow:", .{true});
        } else {
            send(void, win, "setTitle:", .{string(title)});
            send(void, win, "setDelegate:", .{c.delegate});
            send(void, view, "registerForDraggedTypes:", .{drag.types()});
            const full_screen: usize = 1 << 7;
            if (style & resizable != 0) send(void, win, "setCollectionBehavior:", .{full_screen});
        }
        const n = try a.create(Host);
        c.last_id += 1;
        n.* = .{ .id = c.last_id, .win = win, .view = view, .w = w, .h = h, .popup = popup };
        try c.hosts.append(a, n);
        c.placed(n);
        const r = Window{ .id = n.id, .surface = try c.picture(n), .x = n.x, .y = n.y, .dpi = c.dpi() };
        if (flags & Flag.hidden == 0) try c.show(&r, true);
        return r;
    }

    fn placed(c: *Client, h: *Host) void {
        const r = c.ours(send(Box, h.win, "contentRectForFrameRect:", .{send(Box, h.win, "frame", .{})}));
        h.x = r.left;
        h.y = r.top;
    }

    fn measure(c: *Client, h: *Host) void {
        const b = send(Box, h.view, "bounds", .{});
        const w = @max(1, c.dots(b.w));
        const ht = @max(1, c.dots(b.h));
        const was = [2]i32{ h.x, h.y };
        c.placed(h);
        if (was[0] != h.x or was[1] != h.y) c.add(h, K.moved, h.x, h.y, 0, 0);
        if (w == h.w and ht == h.h) return;
        h.w = w;
        h.h = ht;
        c.add(h, K.size, w, ht, 0, 0);
    }

    fn picture(_: *Client, h: *Host) Error!gdi.Surface {
        a.free(h.pixels);
        h.pixels = &.{};
        h.pixels = try a.alloc(u32, @intCast(h.w * h.h));
        @memset(h.pixels, 0);
        h.drawn = .{ .w = h.w, .h = h.h };
        h.changed = false;
        return .{ .pixels = h.pixels.ptr, .width = h.w, .height = h.h, .stride = h.w };
    }

    fn drop(c: *Client, i: usize) void {
        const pool = x.objc_autoreleasePoolPush();
        defer x.objc_autoreleasePoolPop(pool);
        const h = c.hosts.orderedRemove(i);
        if (c.held == h.id) c.held = 0;
        if (c.over == h.id) c.over = 0;
        send(void, h.win, "setDelegate:", .{@as(P, null)});
        if (h.owner != null) send(void, h.owner, "removeChildWindow:", .{h.win});
        send(void, h.win, "orderOut:", .{@as(P, null)});
        if (h.owner != null) send(void, h.owner, "makeKeyAndOrderFront:", .{@as(P, null)});
        send(void, h.view, "release", .{});
        send(void, h.win, "release", .{});
        a.free(h.pixels);
        a.destroy(h);
    }

    pub fn destroy(c: *Client, w: *const Window) void {
        for (c.hosts.items, 0..) |h, i| if (h.id == w.id) return c.drop(i);
    }

    pub fn show(c: *Client, w: *const Window, visible: bool) Error!void {
        const h = try c.host(w.id);
        const none: P = null;
        if (!visible) return send(void, h.win, "orderOut:", .{none});
        c.flush();
        if (h.popup) return send(void, h.win, "orderFrontRegardless", .{});
        const above: isize = 1;
        // it would show at once, so not before now:
        if (h.owner != null) send(void, h.owner, "addChildWindow:ordered:", .{ h.win, above });
        send(void, h.win, "makeKeyAndOrderFront:", .{none});
        if (h == c.hosts.items[0]) send(void, c.app, "activateIgnoringOtherApps:", .{true});
    }

    pub fn setTitle(c: *Client, w: *const Window, title: []const u8) Error!void {
        const pool = x.objc_autoreleasePoolPush();
        defer x.objc_autoreleasePoolPop(pool);
        send(void, (try c.host(w.id)).win, "setTitle:", .{string(title)});
    }

    pub fn present(c: *Client, w: *const Window, r: gdi.Rect) Error!void {
        const h = try c.host(w.id);
        if (!r.isEmpty()) h.changed = true;
    }

    fn flush(c: *Client) void {
        for (c.hosts.items) |h| if (h.changed) {
            h.changed = false;
            const pool = x.objc_autoreleasePoolPush();
            defer x.objc_autoreleasePoolPop(pool);
            const w: usize = @intCast(h.drawn.w);
            const data = x.CFDataCreate(null, @ptrCast(h.pixels.ptr), @intCast(h.pixels.len * 4));
            const from = x.CGDataProviderCreateWithCFData(data);
            const first_ignored_little_endian = 2 << 12 | 6;
            const image = x.CGImageCreate(w, @intCast(h.drawn.h), 8, 32, w * 4, c.space, first_ignored_little_endian, from, null, false, 0);
            const layer = send(P, h.view, "layer", .{});
            const transaction = class("CATransaction");
            send(void, transaction, "begin", .{});
            send(void, transaction, "setDisableActions:", .{true});
            send(void, layer, "setContentsScale:", .{c.scale});
            send(void, layer, "setContents:", .{image});
            send(void, transaction, "commit", .{});
            send(void, transaction, "flush", .{});
            x.CGImageRelease(image);
            x.CGDataProviderRelease(from);
            x.CFRelease(data);
        };
    }

    pub fn refresh(c: *Client, w: *Window) Error!void {
        const h = try c.host(w.id);
        if (w.surface.width != h.w or w.surface.height != h.h) w.surface = try c.picture(h);
        w.x = h.x;
        w.y = h.y;
    }

    pub fn move(c: *Client, w: *Window, px: i32, py: i32, width: i32, height: i32) Error!void {
        const h = try c.host(w.id);
        h.w = width;
        h.h = height;
        send(void, h.win, "setFrame:display:", .{ send(Box, h.win, "frameRectForContentRect:", .{c.theirs(px, py, width, height)}), false });
        c.placed(h);
        try c.refresh(w);
    }

    pub fn setLimits(c: *Client, w: *const Window, min_w: i32, min_h: i32, _: i32, _: i32) Error!void {
        send(void, (try c.host(w.id)).win, "setContentMinSize:", .{Point{ .x = c.points(min_w), .y = c.points(min_h) }});
    }

    pub fn setOwner(c: *Client, w: *const Window, owner: u32, _: bool) Error!void {
        const o = c.host(owner) catch return;
        (try c.host(w.id)).owner = o.win;
    }

    // A menu takes the mouse, so that a click elsewhere closes it
    pub fn activate(c: *Client, w: *const Window) Error!void {
        const h = try c.host(w.id);
        if (h.popup) c.held = 0 else send(void, h.win, "makeKeyAndOrderFront:", .{@as(P, null)});
    }

    pub fn setPointer(c: *Client, shape: Pointer) Error!void {
        if (c.shape == shape) return;
        c.shape = shape;
        c.cursor();
    }

    fn cursor(c: *Client) void {
        send(void, send(P, class("NSCursor"), switch (c.shape) {
            .horizontal => "resizeLeftRightCursor",
            .vertical => "resizeUpDownCursor",
            .hand => "pointingHandCursor",
            .text => "IBeamCursor",
            else => "arrowCursor",
        }, .{}), "set", .{});
    }

    const text_type = "public.utf8-plain-text";

    pub fn setClipboard(_: *Client, text: []const u8) Error!void {
        const pool = x.objc_autoreleasePoolPush();
        defer x.objc_autoreleasePoolPop(pool);
        const b = send(P, class("NSPasteboard"), "generalPasteboard", .{});
        _ = send(isize, b, "clearContents", .{});
        _ = send(bool, b, "setString:forType:", .{ string(text), string(text_type) });
    }

    pub fn getClipboard(_: *Client, buf: []u8) Error!usize {
        const pool = x.objc_autoreleasePoolPush();
        defer x.objc_autoreleasePoolPop(pool);
        const text = utf8(send(P, send(P, class("NSPasteboard"), "generalPasteboard", .{}), "stringForType:", .{string(text_type)}));
        const n = @min(buf.len, text.len);
        @memcpy(buf[0..n], text[0..n]);
        return text.len;
    }

    pub fn dragStart(c: *Client, w: u32, paths: []const u8, _: u32, _: u32) Error!void {
        const pool = x.objc_autoreleasePoolPush();
        defer x.objc_autoreleasePoolPop(pool);
        try drag.start(c, w, (try c.host(w)).view, c.delegate, paths);
    }
    pub fn dragReady(c: *Client, ok: bool) void {
        if (drag.active) drag.ready(c, ok);
    }
    pub fn dragAnswer(c: *Client, _: u32, effect: u32) void {
        c.effect = effect;
    }
    pub fn dragDone(_: *Client, _: u32) void {}
    pub fn dragData(c: *Client, al: std.mem.Allocator) ?events.Dragged {
        return .{ .data = al.dupe(u8, c.dropped) catch return null, .format = events.Drop.files };
    }

    pub fn tell(c: *Client, id: u32, kind: u32, px: i32, py: i32, v: u32) void {
        c.add(c.host(id) catch return, kind, px, py, v, 0);
    }

    // The button's end went to AppKit
    pub fn release(c: *Client) void {
        c.held = 0;
        c.button = 0;
    }

    // While AppKit blocks the event loop
    pub fn step(c: *Client) void {
        if (c.stepping) return;
        c.stepping = true;
        defer c.stepping = false;
        if (c.idle) |f| f();
        c.flush();
    }

    // By any thread
    pub fn poke(c: *Client) void {
        const pool = x.objc_autoreleasePoolPush();
        defer x.objc_autoreleasePoolPop(pool);
        const own: usize = 15;
        const e = send(P, class("NSEvent"), "otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:", .{ own, Point{}, @as(usize, 0), @as(f64, 0), @as(isize, 0), @as(P, null), @as(i16, 0), @as(isize, 0), @as(isize, 0) });
        send(void, c.app, "postEvent:atStart:", .{ e, false });
    }

    pub fn queueEvent(c: *Client, e: Event) bool {
        c.queue.writeItem(e) catch return false;
        return true;
    }

    pub fn nextEvent(c: *Client) ?Event {
        self = c;
        while (c.queue.count == 0 and !c.stepping) if (!c.take(null)) break;
        if (c.queue.count == 0) c.flush();
        return c.queue.readItem();
    }

    // Until an event, a poke, or the time
    pub fn waitAny(c: *Client, ms: ?u32) Error!bool {
        if (c.queue.count > 0) return true;
        c.flush();
        return c.take(if (ms) |v| @as(f64, @floatFromInt(v)) / 1000 else 1e9);
    }

    fn add(c: *Client, h: *const Host, kind: u32, px: i32, py: i32, v: u32, b: u32) void {
        _ = c.queueEvent(.{ .kind = kind, .window = h.id, .x = px, .y = py, .a = v, .b = b });
    }

    fn take(c: *Client, seconds: ?f64) bool {
        const pool = x.objc_autoreleasePoolPush();
        defer x.objc_autoreleasePoolPop(pool);
        const until: P = if (seconds) |v| send(P, class("NSDate"), "dateWithTimeIntervalSinceNow:", .{v}) else null;
        const e = send(P, c.app, "nextEventMatchingMask:untilDate:inMode:dequeue:", .{ @as(usize, std.math.maxInt(usize)), until, string("kCFRunLoopDefaultMode"), true }) orelse return false;
        c.translate(e);
        return true;
    }

    fn translate(c: *Client, e: P) void {
        const kind = send(usize, e, "type", .{});
        const flags = send(usize, e, "modifierFlags", .{});
        switch (kind) {
            10, 11 => return c.key(e, kind == 10, flags), // no beep
            1, 2, 3, 4, 25, 26 => {
                const h = c.of(send(P, e, "window", .{}));
                const was: ?Host = if (h) |q| q.* else null;
                if (kind == 1) c.timed(true);
                send(void, c.app, "sendEvent:", .{e});
                if (kind == 1) c.timed(false);
                if (kind == 1) if (h) |q| if (was.?.w != q.w or was.?.h != q.h or was.?.x != q.x or was.?.y != q.y) return;
                const down = kind == 1 or kind == 3 or kind == 25;
                const control = flags & 1 << 18 != 0;
                var b: u32 = if (kind <= 2) 1 else if (kind <= 4) 2 else 4;
                if (down and b == 1 and control) b = 2;
                if (!down and b == 1 and c.button == 2) b = 2;
                return c.pressed(down, b, mods(flags & ~@as(usize, if (b == 2) 1 << 18 else 0)));
            },
            5, 6, 7, 8, 9, 27 => {
                // the window's border has eaten the button's end:
                if (kind == 5 and c.held != 0) c.pressed(false, c.button, mods(flags));
                c.moved(mods(flags));
            },
            22 => c.wheel(e, flags),
            30 => {
                c.pinched += send(f64, e, "magnification", .{});
                const notch = 0.12;
                const n = @trunc(c.pinched / notch);
                c.pinched -= n * notch;
                if (n != 0) c.turn(n, mods(flags) | M.left_ctrl);
            },
            else => {},
        }
        send(void, c.app, "sendEvent:", .{e});
    }

    fn mouse(c: *const Client) [2]i32 {
        const p = send(Point, class("NSEvent"), "mouseLocation", .{});
        return .{ c.dots(p.x), c.dots(top() - p.y) };
    }

    fn menu(c: *Client) ?*Host {
        if (c.hosts.items.len == 0) return null;
        const h = c.hosts.items[c.hosts.items.len - 1];
        return if (h.popup) h else null;
    }

    fn under(c: *Client, p: [2]i32) ?*Host {
        var i = c.hosts.items.len;
        while (i > 0) {
            i -= 1;
            const h = c.hosts.items[i];
            if (h.holds(p[0], p[1]) and send(bool, h.win, "isVisible", .{})) return h;
        }
        return null;
    }

    fn pressed(c: *Client, down: bool, b: u32, m: u32) void {
        const p = c.mouse();
        const h = c.under(p);
        if (c.menu()) |q| if (h == null or !h.?.popup) {
            if (down) c.add(q, K.activate, 0, 0, 0, 0);
            return;
        };
        const to = if (down) h orelse return else c.host(c.held) catch h orelse return;
        c.held = if (down) to.id else 0;
        c.button = if (down) b else 0;
        c.add(to, if (down) K.button_down else K.button_up, p[0] - to.x, p[1] - to.y, b, m);
    }

    fn moved(c: *Client, m: u32) void {
        const p = c.mouse();
        const h: ?*Host = if (c.held != 0) c.host(c.held) catch null else c.under(p);
        const id = if (h) |q| q.id else 0;
        if (c.over != id) {
            if (c.host(c.over)) |q| c.add(q, K.mouse_leave, 0, 0, 0, 0) else |_| {}
            c.over = id;
        }
        const q = h orelse return;
        c.cursor();
        c.add(q, K.mouse_move, p[0] - q.x, p[1] - q.y, 0, m);
    }

    fn wheel(c: *Client, e: P, flags: usize) void {
        const fine = send(bool, e, "hasPreciseScrollingDeltas", .{});
        for ([_]*f64{ &c.turned.x, &c.turned.y }, [_][*:0]const u8{ "scrollingDeltaX", "scrollingDeltaY" }, 0..) |sum, name, i| {
            const d = send(f64, e, name, .{});
            if (d == 0) continue;
            var n = std.math.sign(d);
            if (fine) {
                const notch = 24;
                sum.* += d;
                n = @trunc(sum.* / notch);
                sum.* -= n * notch;
            }
            if (n != 0) c.turn(n, mods(flags) | if (i == 0) M.left_shift else @as(u32, 0));
        }
    }

    fn turn(c: *Client, n: f64, m: u32) void {
        const p = c.mouse();
        const h = c.under(p) orelse return;
        c.add(h, K.wheel, p[0] - h.x, p[1] - h.y, @bitCast(@as(i32, @intFromFloat(n))), m);
    }

    fn key(c: *Client, e: P, down: bool, flags: usize) void {
        const h = c.menu() orelse c.of(send(P, e, "window", .{})) orelse return;
        const command = flags & 1 << 20 != 0;
        const m = mods(flags) & ~@as(u32, M.left_alt);
        const code = scanCode(send(u16, e, "keyCode", .{}));
        if (code != 0) c.add(h, if (down) K.key_down else K.key_up, 0, 0, code, m);
        if (!down or command) return;
        var it = (std.unicode.Utf8View.init(utf8(send(P, e, "characters", .{}))) catch return).iterator();
        while (it.nextCodepoint()) |cp| {
            const arrows_and_such = cp >= 0xF700 and cp <= 0xF8FF;
            if (cp >= 32 and cp != 127 and !arrows_and_such) c.add(h, K.char, 0, 0, cp, m);
        }
    }

    // Keeps the program running while AppKit blocks the event loop
    pub fn timed(c: *Client, start: bool) void {
        const S = struct {
            var timer: P = null;
        };
        if (!start) {
            if (S.timer == null) return;
            send(void, S.timer, "invalidate", .{});
            S.timer = null;
            return;
        }
        S.timer = send(P, class("NSTimer"), "timerWithTimeInterval:target:selector:userInfo:repeats:", .{ @as(f64, 0.03), c.delegate, x.sel_registerName("tick:"), @as(P, null), true });
        send(void, send(P, class("NSRunLoop"), "currentRunLoop", .{}), "addTimer:forMode:", .{ S.timer, string("NSEventTrackingRunLoopMode") });
    }

    fn takeFiles(c: *Client, list: P) void {
        a.free(c.dropped);
        c.dropped = &.{};
        var out: std.ArrayListUnmanaged(u8) = .empty;
        if (list != null) for (0..send(usize, list, "count", .{})) |i| {
            out.appendSlice(a, utf8(send(P, list, "objectAtIndex:", .{i}))) catch return;
            out.append(a, '\n') catch return;
        };
        c.dropped = out.toOwnedSlice(a) catch &.{};
    }
};

const on = struct {
    fn yes(_: P, _: P) callconv(.c) bool {
        return true;
    }
    fn window(note: P) ?*Host {
        return self.of(send(P, note, "object", .{}));
    }
    fn shouldClose(_: P, _: P, win: P) callconv(.c) bool {
        if (self.of(win)) |h| self.add(h, K.close, 0, 0, 0, 0);
        return false;
    }
    fn resized(_: P, _: P, note: P) callconv(.c) void {
        self.measure(window(note) orelse return);
        tick(null, null, null);
    }
    fn moved(_: P, _: P, note: P) callconv(.c) void {
        self.measure(window(note) orelse return);
    }
    fn rescaled(_: P, _: P, note: P) callconv(.c) void {
        const h = window(note) orelse return;
        if (h != self.hosts.items[0]) return;
        const scale = send(f64, h.win, "backingScaleFactor", .{});
        if (scale == self.scale) return;
        self.scale = scale;
        self.add(h, K.settings, 0, 0, 0, 0);
        self.measure(h);
    }
    fn gotKeys(_: P, _: P, note: P) callconv(.c) void {
        self.add(window(note) orelse return, K.activate, 0, 0, 1, 0);
    }
    fn lostKeys(_: P, _: P, note: P) callconv(.c) void {
        self.add(window(note) orelse return, K.activate, 0, 0, 0, 0);
    }
    fn left(_: P, _: P, _: P) callconv(.c) void {
        if (self.menu()) |h| self.add(h, K.activate, 0, 0, 0, 0);
    }
    fn shouldQuit(_: P, _: P, _: P) callconv(.c) usize {
        const cancel = 0;
        // the program asks about unsaved work first, then quits by itself:
        if (self.hosts.items.len > 0) self.add(self.hosts.items[0], K.close, 0, 0, 0, 0);
        return cancel;
    }
    fn recolored(_: P, _: P) callconv(.c) void {
        if (self.hosts.items.len > 0) self.add(self.hosts.items[0], K.settings, 0, 0, 0, 0);
    }
    fn dragEvent(view: P, info: P, kind: u32) usize {
        if (self.dropped.len == 0 and !drag.active) return 0;
        const p = send(Point, info, "draggingLocation", .{});
        for (self.hosts.items) |h| if (h.view == view) {
            self.add(h, kind, self.dots(p.x), h.h - self.dots(p.y), if (drag.active) events.Drop.move else events.Drop.copy, 0);
        };
        self.step();
        const copy = 1;
        return if (self.effect != 0) copy else 0;
    }
    fn dragEntered(view: P, _: P, info: P) callconv(.c) usize {
        self.effect = 0;
        drag.over_own = drag.active;
        self.takeFiles(send(P, send(P, info, "draggingPasteboard", .{}), "propertyListForType:", .{string("NSFilenamesPboardType")}));
        return dragEvent(view, info, K.drag_enter);
    }
    fn dragMoved(view: P, _: P, info: P) callconv(.c) usize {
        return dragEvent(view, info, K.drag_over);
    }
    fn dragLeft(view: P, _: P, info: P) callconv(.c) void {
        drag.over_own = false;
        if (info != null) _ = dragEvent(view, info, K.drag_leave);
    }
    fn dropped(view: P, _: P, info: P) callconv(.c) bool {
        return dragEvent(view, info, K.drag_drop) != 0;
    }
    fn tick(_: P, _: P, _: P) callconv(.c) void {
        self.step();
    }
};

fn mods(f: usize) u32 {
    var m: u32 = 0;
    if (f & 1 << 16 != 0) m |= M.caps_lock;
    if (f & 1 << 17 != 0) m |= M.left_shift;
    if (f & (1 << 18 | 1 << 20) != 0) m |= M.left_ctrl;
    if (f & 1 << 19 != 0) m |= M.left_alt;
    return m;
}

// macOS key codes to the PC's scan codes
const scans = blk: {
    var k: [128]u16 = @splat(0);
    for ([_]u16{ 30, 31, 32, 33, 35, 34, 44, 45, 46, 47, 86, 48, 16, 17, 18, 19, 21, 20, 2, 3, 4, 5, 7, 6, 13, 10, 8, 12, 9, 11, 27, 24, 22, 26, 23, 25, 28, 38, 36, 40, 37, 39, 43, 51, 53, 49, 50, 52, 15, 57, 41, 14, 0, 1 }, 0..) |s, i| k[i] = s;
    for ([_][2]u16{ .{ 65, 0x53 }, .{ 67, 0x37 }, .{ 69, 0x4E }, .{ 75, 0xE035 }, .{ 76, 0xE01C }, .{ 78, 0x4A }, .{ 82, 0x52 }, .{ 83, 0x4F }, .{ 84, 0x50 }, .{ 85, 0x51 }, .{ 86, 0x4B }, .{ 87, 0x4C }, .{ 88, 0x4D }, .{ 89, 0x47 }, .{ 91, 0x48 }, .{ 92, 0x49 }, .{ 96, 0x3F }, .{ 97, 0x40 }, .{ 98, 0x41 }, .{ 99, 0x3D }, .{ 100, 0x42 }, .{ 101, 0x43 }, .{ 103, 0x57 }, .{ 109, 0x44 }, .{ 111, 0x58 }, .{ 115, 0xE047 }, .{ 116, 0xE049 }, .{ 117, 0xE053 }, .{ 118, 0x3E }, .{ 119, 0xE04F }, .{ 120, 0x3C }, .{ 121, 0xE051 }, .{ 122, 0x3B }, .{ 123, 0xE04B }, .{ 124, 0xE04D }, .{ 125, 0xE050 }, .{ 126, 0xE048 } }) |q| k[q[0]] = q[1];
    break :blk k;
};

fn scanCode(k: u16) u32 {
    return if (k < scans.len) scans[k] else 0;
}
