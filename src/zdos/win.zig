const std = @import("std");
const zdos = @import("zdos.zig");
const gdi = @import("gdi/gdi.zig");
const events = @import("events.zig");
const drag = @import("win_drag.zig");
const Error = events.Error;
const Flag = events.Flag;
const K = events.EventKind;
const Event = events.Event;
const Window = events.Window;
const a = zdos.allocator;
const W = std.unicode.utf8ToUtf16LeStringLiteral;
const cc: std.builtin.CallingConvention = .winapi;
const H = ?*anyopaque;
const Wide = [*:0]const u16;

const Point = extern struct { x: i32 = 0, y: i32 = 0 };
const Box = extern struct { left: i32 = 0, top: i32 = 0, right: i32 = 0, bottom: i32 = 0 };
const Msg = extern struct { win: H, msg: u32, w: usize, l: isize, time: u32, pt: Point, private: u32 };
const Class = extern struct { size: u32 = @sizeOf(Class), style: u32 = 0, proc: *const fn (H, u32, usize, isize) callconv(cc) isize, class_extra: i32 = 0, win_extra: i32 = 0, instance: H, icon: H = null, cursor: H = null, back: H = null, menu: ?Wide = null, name: Wide, small: H = null };
const Paint = extern struct { dc: H, erase: i32, r: Box, restore: i32, update: i32, reserved: [32]u8 };
const Bitmap = extern struct { size: u32 = 40, w: i32, h: i32, planes: u16 = 1, bits: u16 = 32, rest: [6]u32 = @splat(0) };
const Limits = extern struct { reserved: Point, max_size: Point, max_pos: Point, min: Point, max: Point };
const Track = extern struct { size: u32 = @sizeOf(Track), flags: u32 = 2, win: H, time: u32 = 0 };

extern "user32" fn RegisterClassExW(*const Class) callconv(cc) u16;
extern "user32" fn CreateWindowExW(u32, Wide, Wide, u32, i32, i32, i32, i32, H, H, H, H) callconv(cc) H;
extern "user32" fn DestroyWindow(H) callconv(cc) i32;
extern "user32" fn DefWindowProcW(H, u32, usize, isize) callconv(cc) isize;
extern "user32" fn ShowWindow(H, i32) callconv(cc) i32;
extern "user32" fn SetWindowTextW(H, Wide) callconv(cc) i32;
extern "user32" fn SetWindowPos(H, H, i32, i32, i32, i32, u32) callconv(cc) i32;
extern "user32" fn AdjustWindowRectEx(*Box, u32, i32, u32) callconv(cc) i32;
extern "user32" fn GetClientRect(H, *Box) callconv(cc) i32;
extern "user32" fn GetWindowRect(H, *Box) callconv(cc) i32;
extern "user32" fn ClientToScreen(H, *Point) callconv(cc) i32;
extern "user32" fn PeekMessageW(*Msg, H, u32, u32, u32) callconv(cc) i32;
extern "user32" fn TranslateMessage(*const Msg) callconv(cc) i32;
extern "user32" fn DispatchMessageW(*const Msg) callconv(cc) isize;
extern "user32" fn MsgWaitForMultipleObjects(u32, ?*const H, i32, u32, u32) callconv(cc) u32;
extern "user32" fn GetDC(H) callconv(cc) H;
extern "user32" fn ReleaseDC(H, H) callconv(cc) i32;
extern "user32" fn BeginPaint(H, *Paint) callconv(cc) H;
extern "user32" fn EndPaint(H, *const Paint) callconv(cc) i32;
extern "user32" fn LoadCursorW(H, usize) callconv(cc) H;
extern "user32" fn LoadIconW(H, usize) callconv(cc) H;
extern "user32" fn SetCursor(H) callconv(cc) H;
extern "user32" fn SetCapture(H) callconv(cc) H;
extern "user32" fn GetCapture() callconv(cc) H;
extern "user32" fn ReleaseCapture() callconv(cc) i32;
extern "user32" fn GetKeyState(i32) callconv(cc) i16;
extern "user32" fn GetSystemMetrics(i32) callconv(cc) i32;
extern "user32" fn SystemParametersInfoW(u32, u32, ?*anyopaque, u32) callconv(cc) i32;
extern "user32" fn EnableWindow(H, i32) callconv(cc) i32;
extern "user32" fn SetForegroundWindow(H) callconv(cc) i32;
extern "user32" fn TrackMouseEvent(*Track) callconv(cc) i32;
extern "user32" fn OpenClipboard(H) callconv(cc) i32;
extern "user32" fn CloseClipboard() callconv(cc) i32;
extern "user32" fn EmptyClipboard() callconv(cc) i32;
extern "user32" fn SetClipboardData(u32, H) callconv(cc) H;
extern "user32" fn GetClipboardData(u32) callconv(cc) H;
extern "user32" fn SetTimer(H, usize, u32, H) callconv(cc) usize;
extern "user32" fn KillTimer(H, usize) callconv(cc) i32;
extern "user32" fn SetProcessDPIAware() callconv(cc) i32;
extern "user32" fn ScreenToClient(H, *Point) callconv(cc) i32;
extern "gdi32" fn SetDIBitsToDevice(H, i32, i32, u32, u32, i32, i32, u32, u32, *const anyopaque, *const Bitmap, u32) callconv(cc) i32;
extern "gdi32" fn GetDeviceCaps(H, i32) callconv(cc) i32;
extern "kernel32" fn GetModuleHandleW(?Wide) callconv(cc) H;
extern "kernel32" fn GetProcAddress(H, [*:0]const u8) callconv(cc) ?*const anyopaque;
extern "kernel32" fn GlobalAlloc(u32, usize) callconv(cc) H;
extern "kernel32" fn GlobalLock(H) callconv(cc) ?*anyopaque;
extern "kernel32" fn GlobalUnlock(H) callconv(cc) i32;
extern "user32" fn PostThreadMessageW(u32, u32, usize, isize) callconv(cc) i32;
extern "kernel32" fn GetCurrentThreadId() callconv(cc) u32;
extern "dwmapi" fn DwmSetWindowAttribute(H, u32, *const i32, u32) callconv(cc) i32;
extern "advapi32" fn RegGetValueW(H, Wide, Wide, u32, ?*u32, ?*anyopaque, ?*u32) callconv(cc) i32;

const Host = struct { id: u32, win: H, pixels: []u32 = &.{}, drawn: Point = .{}, w: i32, h: i32, x: i32 = 0, y: i32 = 0, style: u32, ex: u32, popup: bool, owner: H = null, modal: bool = false, inside: bool = false, high: u16 = 0, limit: Point = .{} };

// The window procedure has no context until the window exists
var self: *Client = undefined;
pub fn current() *Client {
    return self;
}

const class = W("P9CLIENT");
const overlapped = 0x00CF0000;

var adjust_for: ?*const fn (*Box, u32, i32, u32, u32) callconv(cc) i32 = null;

fn around(c: *const Client, r: *Box, style: u32, ex: u32) void {
    _ = if (adjust_for) |f| f(r, style, 0, ex, c.dpi) else AdjustWindowRectEx(r, style, 0, ex);
}

pub const Client = struct {
    hosts: std.ArrayListUnmanaged(*Host) = .empty,
    last_id: u32 = 0,
    queue: std.fifo.LinearFifo(Event, .Dynamic),
    dpi: u32,
    shape: Pointer = .arrow,
    thread: u32,
    idle: ?*const fn () void = null,
    stepping: bool = false,
    turned: i32 = 0,

    pub const Pointer = events.Pointer;

    pub fn connect() Error!Client {
        // Windows 10 of 2017 and newer: each monitor has a scale of its own
        const user = GetModuleHandleW(W("user32"));
        adjust_for = @ptrCast(@alignCast(GetProcAddress(user, "AdjustWindowRectExForDpi")));
        const aware: ?*const fn (isize) callconv(cc) i32 = @ptrCast(@alignCast(GetProcAddress(user, "SetProcessDpiAwarenessContext")));
        const per_monitor_v2 = -4;
        if (if (aware) |f| f(per_monitor_v2) == 0 else true) _ = SetProcessDPIAware();
        const dc = GetDC(null);
        defer _ = ReleaseDC(null, dc);
        const me = GetModuleHandleW(null);
        drag.begin();
        const icon = LoadIconW(me, 1);
        if (RegisterClassExW(&.{ .proc = &procedure, .instance = me, .name = class, .icon = icon, .small = icon }) == 0) return error.NoServer;
        const log_pixels = 88;
        return .{ .queue = .init(a), .thread = GetCurrentThreadId(), .dpi = @intCast(@max(96, GetDeviceCaps(dc, log_pixels))) };
    }

    pub fn disconnect(c: *Client) void {
        while (c.hosts.items.len > 0) c.drop(c.hosts.items.len - 1);
        c.hosts.deinit(a);
        c.queue.deinit();
    }

    pub fn info(c: *Client) Error!events.Info {
        var r: Box = .{};
        const get_work_area = 48;
        _ = SystemParametersInfoW(get_work_area, 0, &r, 0);
        return .{ .width = GetSystemMetrics(76) + GetSystemMetrics(78), .height = GetSystemMetrics(77) + GetSystemMetrics(79), .dpi = c.dpi, .work = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom } };
    }

    pub fn look(c: *Client) Error!events.Look {
        var v: u32 = 1;
        var n: u32 = 4;
        const user: H = @ptrFromInt(@as(usize, @bitCast(@as(isize, @as(i32, @bitCast(@as(u32, 0x80000001)))))));
        const dword = 0x10;
        _ = RegGetValueW(user, W("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"), W("AppsUseLightTheme"), dword, null, &v, &n);
        return .{ .light = v != 0, .dpi = c.dpi };
    }

    fn host(c: *Client, id: u32) Error!*Host {
        for (c.hosts.items) |h| if (h.id == id) return h;
        return error.BadWindow;
    }

    fn of(c: *Client, win: H) ?*Host {
        for (c.hosts.items) |h| if (h.win == win) return h;
        return null;
    }

    pub fn create(c: *Client, title: []const u8, x: i32, y: i32, w: i32, h: i32, flags: u32) Error!Window {
        self = c;
        const popup = flags & Flag.popup != 0;
        var style: u32 = if (popup) 0x80000000 else overlapped;
        if (flags & Flag.fixed != 0) style &= ~@as(u32, 0x50000);
        if (flags & Flag.no_minimize != 0) style &= ~@as(u32, 0x20000);
        if (flags & Flag.no_maximize != 0) style &= ~@as(u32, 0x10000);
        const ex: u32 = if (popup) 0x08000088 else 0;
        const n = try a.create(Host);
        c.last_id += 1;
        n.* = .{ .id = c.last_id, .win = null, .w = w, .h = h, .style = style, .ex = ex, .popup = popup };
        try c.hosts.append(a, n);
        var r: Box = .{ .right = w, .bottom = h };
        around(c, &r, style, ex);
        const use_default = @as(i32, @bitCast(@as(u32, 0x80000000)));
        const wide = std.unicode.utf8ToUtf16LeAllocZ(a, title) catch return error.OutOfMemory;
        defer a.free(wide);
        n.win = CreateWindowExW(ex, class, wide, style, if (x < 0 and !popup) use_default else x + r.left, if (y < 0 and !popup) use_default else y + r.top, r.right - r.left, r.bottom - r.top, null, null, GetModuleHandleW(null), null) orelse return error.NoSlot;
        if (!popup) drag.accept(n.id, n.win);
        const dark: i32 = @intFromBool(!(try c.look()).light);
        const dark_title = 20;
        _ = DwmSetWindowAttribute(n.win, dark_title, &dark, 4);
        fit(n, w, h);
        c.placed(n);
        const win = Window{ .id = n.id, .surface = try c.picture(n), .x = n.x, .y = n.y, .dpi = c.dpi };
        if (flags & Flag.hidden == 0) try c.show(&win, true);
        return win;
    }

    // The frame may use the scale of another monitor
    fn fit(h: *Host, width: i32, height: i32) void {
        var in: Box = .{};
        var out: Box = .{};
        _ = GetClientRect(h.win, &in);
        _ = GetWindowRect(h.win, &out);
        if (in.right == width and in.bottom == height) return;
        const only_size = 0x16;
        _ = SetWindowPos(h.win, null, 0, 0, out.right - out.left + width - in.right, out.bottom - out.top + height - in.bottom, only_size);
    }

    fn placed(_: *Client, h: *Host) void {
        var p: Point = .{};
        _ = ClientToScreen(h.win, &p);
        h.x = p.x;
        h.y = p.y;
    }

    fn picture(_: *Client, h: *Host) Error!gdi.Surface {
        a.free(h.pixels);
        h.pixels = &.{};
        h.pixels = try a.alloc(u32, @intCast(h.w * h.h));
        @memset(h.pixels, 0);
        h.drawn = .{ .x = h.w, .y = h.h };
        return .{ .pixels = h.pixels.ptr, .width = h.w, .height = h.h, .stride = h.w };
    }

    fn drop(c: *Client, i: usize) void {
        const h = c.hosts.orderedRemove(i);
        if (GetCapture() == h.win) _ = ReleaseCapture();
        if (h.modal) {
            _ = EnableWindow(h.owner, 1);
            _ = SetForegroundWindow(h.owner);
        }
        if (!h.popup) drag.refuse(h.win);
        _ = DestroyWindow(h.win);
        a.free(h.pixels);
        a.destroy(h);
    }

    pub fn destroy(c: *Client, w: *const Window) void {
        for (c.hosts.items, 0..) |h, i| if (h.id == w.id) return c.drop(i);
    }

    pub fn show(c: *Client, w: *const Window, on: bool) Error!void {
        const h = try c.host(w.id);
        _ = ShowWindow(h.win, if (!on) 0 else if (h.popup) 4 else 5);
    }

    pub fn setTitle(c: *Client, w: *const Window, title: []const u8) Error!void {
        const h = try c.host(w.id);
        const wide = std.unicode.utf8ToUtf16LeAllocZ(a, title) catch return error.OutOfMemory;
        defer a.free(wide);
        _ = SetWindowTextW(h.win, wide);
    }

    pub fn present(c: *Client, w: *const Window, r: gdi.Rect) Error!void {
        const h = try c.host(w.id);
        const dc = GetDC(h.win);
        defer _ = ReleaseDC(h.win, dc);
        put(h, dc, r.intersect(w.surface.bounds()));
    }

    fn put(h: *Host, dc: H, r: gdi.Rect) void {
        if (r.isEmpty() or h.pixels.len == 0) return;
        // only these rows, so their bottom-up count doesn't matter:
        const from = h.pixels.ptr + @as(usize, @intCast(r.top * h.drawn.x));
        const info_: Bitmap = .{ .w = h.drawn.x, .h = -r.height() };
        _ = SetDIBitsToDevice(dc, r.left, r.top, @intCast(r.width()), @intCast(r.height()), r.left, 0, 0, @intCast(r.height()), from, &info_, 0);
    }

    pub fn refresh(c: *Client, w: *Window) Error!void {
        const h = try c.host(w.id);
        if (w.surface.width != h.w or w.surface.height != h.h) w.surface = try c.picture(h);
        w.x = h.x;
        w.y = h.y;
    }

    pub fn move(c: *Client, w: *Window, x: i32, y: i32, width: i32, height: i32) Error!void {
        const h = try c.host(w.id);
        var r: Box = .{ .left = x, .top = y, .right = x + width, .bottom = y + height };
        around(c, &r, h.style, h.ex);
        h.w = width;
        h.h = height;
        const keep_order_and_focus = 0x14;
        _ = SetWindowPos(h.win, null, r.left, r.top, r.right - r.left, r.bottom - r.top, keep_order_and_focus);
        fit(h, width, height);
        try c.refresh(w);
    }

    pub fn setLimits(c: *Client, w: *const Window, min_w: i32, min_h: i32, _: i32, _: i32) Error!void {
        (try c.host(w.id)).limit = .{ .x = min_w, .y = min_h };
    }

    pub fn setOwner(c: *Client, w: *const Window, owner: u32, modal: bool) Error!void {
        const h = try c.host(w.id);
        const o = c.host(owner) catch return;
        h.owner = o.win;
        h.modal = modal;
        const owner_index = -8;
        _ = setLong(h.win, owner_index, @bitCast(@intFromPtr(o.win)));
        if (modal) _ = EnableWindow(o.win, 0);
    }

    const setLong = if (@sizeOf(usize) == 8) struct {
        extern "user32" fn SetWindowLongPtrW(H, i32, isize) callconv(cc) isize;
    }.SetWindowLongPtrW else struct {
        extern "user32" fn SetWindowLongW(H, i32, isize) callconv(cc) isize;
    }.SetWindowLongW;

    // A menu takes the mouse, so that a click elsewhere closes it
    pub fn activate(c: *Client, w: *const Window) Error!void {
        const h = try c.host(w.id);
        if (h.popup) _ = SetCapture(h.win) else _ = SetForegroundWindow(h.win);
    }

    pub fn setPointer(c: *Client, shape: Pointer) Error!void {
        if (c.shape == shape) return;
        c.shape = shape;
        c.cursor();
    }

    fn cursor(c: *Client) void {
        const ids = [_]usize{ 32512, 32512, 32644, 32645, 32642, 32643, 32649, 32513, 32512, 32512 };
        _ = SetCursor(LoadCursorW(null, ids[@intFromEnum(c.shape)]));
    }

    const unicode_text = 13;

    pub fn setClipboard(c: *Client, text: []const u8) Error!void {
        const wide = std.unicode.utf8ToUtf16LeAllocZ(a, text) catch return error.OutOfMemory;
        defer a.free(wide);
        const n = (wide.len + 1) * 2;
        const m = GlobalAlloc(2, n) orelse return error.OutOfMemory;
        @memcpy(@as([*]u8, @ptrCast(GlobalLock(m).?))[0..n], @as([*]const u8, @ptrCast(wide.ptr))[0..n]);
        _ = GlobalUnlock(m);
        if (OpenClipboard(if (c.hosts.items.len > 0) c.hosts.items[0].win else null) == 0) return;
        _ = EmptyClipboard();
        _ = SetClipboardData(unicode_text, m);
        _ = CloseClipboard();
    }

    pub fn getClipboard(_: *Client, buf: []u8) Error!usize {
        if (OpenClipboard(null) == 0) return 0;
        defer _ = CloseClipboard();
        const m = GetClipboardData(unicode_text) orelse return 0;
        const p: [*:0]const u16 = @ptrCast(@alignCast(GlobalLock(m) orelse return 0));
        defer _ = GlobalUnlock(m);
        const text = std.unicode.utf16LeToUtf8Alloc(a, std.mem.span(p)) catch return 0;
        defer a.free(text);
        const n = @min(buf.len, text.len);
        @memcpy(buf[0..n], text[0..n]);
        return text.len;
    }

    pub fn dragStart(c: *Client, w: u32, paths: []const u8, _: u32, _: u32) Error!void {
        _ = try c.host(w);
        try drag.start(w, paths);
    }
    pub fn dragReady(_: *Client, ok: bool) void {
        drag.isReady(ok);
    }
    pub fn dragAnswer(_: *Client, _: u32, effect: u32) void {
        drag.answer(effect);
    }
    pub fn dragDone(_: *Client, _: u32) void {}
    pub fn dragData(_: *Client, al: std.mem.Allocator) ?events.Dragged {
        return .{ .data = drag.taken(al) orelse return null, .format = events.Drop.files };
    }

    pub fn tell(c: *Client, id: u32, kind: u32, x: i32, y: i32, v: u32) void {
        c.add(c.host(id) catch return, kind, x, y, v, 0);
    }

    pub fn within(_: *Client, win: H, x: i32, y: i32) [2]i32 {
        var p: Point = .{ .x = x, .y = y };
        _ = ScreenToClient(win, &p);
        return .{ p.x, p.y };
    }

    // Steps while Windows blocks the event loop
    pub fn timer(c: *Client, id: u32, on: bool) bool {
        const h = c.host(id) catch return false;
        if (on) _ = SetTimer(h.win, 1, 30, null) else _ = KillTimer(h.win, 1);
        return true;
    }

    pub fn step(c: *Client) void {
        if (c.stepping) return;
        c.stepping = true;
        defer c.stepping = false;
        if (c.idle) |f| f();
    }

    pub fn pump(c: *Client, ms: u32) void {
        var m: Msg = undefined;
        while (PeekMessageW(&m, null, 0, 0, 1) != 0) {
            _ = TranslateMessage(&m);
            _ = DispatchMessageW(&m);
        }
        c.step();
        _ = MsgWaitForMultipleObjects(0, null, 0, ms, any_input);
    }

    // By any thread
    pub fn poke(c: *Client) void {
        const nothing = 0;
        _ = PostThreadMessageW(c.thread, nothing, 0, 0);
    }

    pub fn queueEvent(c: *Client, e: Event) bool {
        c.queue.writeItem(e) catch return false;
        return true;
    }

    pub fn nextEvent(c: *Client) ?Event {
        self = c;
        var m: Msg = undefined;
        while (c.queue.count == 0 and !c.stepping and PeekMessageW(&m, null, 0, 0, 1) != 0) {
            _ = TranslateMessage(&m);
            _ = DispatchMessageW(&m);
        }
        return c.queue.readItem();
    }

    const any_input = 0x4FF;

    // Until an event, a poke, or the time
    pub fn waitAny(c: *Client, ms: ?u32) Error!bool {
        if (drag.run(c) or c.queue.count > 0) return true;
        _ = MsgWaitForMultipleObjects(0, null, 0, ms orelse 0xFFFFFFFF, any_input);
        return true;
    }

    fn add(c: *Client, h: *const Host, kind: u32, x: i32, y: i32, v: u32, b: u32) void {
        _ = c.queueEvent(.{ .kind = kind, .window = h.id, .x = x, .y = y, .a = v, .b = b });
    }

    fn mouse(c: *Client, h: *Host, kind: u32, l: isize, button: u32) void {
        const x: i32 = @as(i16, @truncate(l));
        const y: i32 = @as(i16, @truncate(l >> 16));
        const top = c.hosts.items[c.hosts.items.len - 1];
        if (kind != K.mouse_move and top.popup) {
            if (!h.popup or x < 0 or y < 0 or x >= h.w or y >= h.h) {
                var p: Point = .{ .x = x, .y = y };
                _ = ClientToScreen(h.win, &p);
                for (c.hosts.items) |o| if (o.popup and p.x >= o.x and p.y >= o.y and p.x < o.x + o.w and p.y < o.y + o.h) {
                    return c.add(o, kind, p.x - o.x, p.y - o.y, button, mods());
                };
                if (kind == K.button_down) c.add(top, K.activate, 0, 0, 0, 0);
                return;
            }
        }
        if (kind == K.button_down and !h.popup) _ = SetCapture(h.win);
        if (kind == K.button_up and !h.popup) _ = ReleaseCapture();
        if (!h.inside) {
            h.inside = true;
            var t: Track = .{ .win = h.win };
            _ = TrackMouseEvent(&t);
        }
        c.add(h, kind, x, y, button, mods());
    }
};

fn mods() u32 {
    const M = zdos.Mod;
    var m: u32 = 0;
    for ([_]struct { i32, u32 }{ .{ 0xA0, M.left_shift }, .{ 0xA1, M.right_shift }, .{ 0xA2, M.left_ctrl }, .{ 0xA3, M.right_ctrl }, .{ 0xA4, M.left_alt }, .{ 0xA5, M.right_alt } }) |p| {
        if (GetKeyState(p[0]) < 0) m |= p[1];
    }
    if (GetKeyState(0x14) & 1 != 0) m |= M.caps_lock;
    return m;
}

fn procedure(win: H, msg: u32, w: usize, l: isize) callconv(cc) isize {
    const c = self;
    const h = c.of(win) orelse return DefWindowProcW(win, msg, w, l);
    switch (msg) {
        0x0F => {
            var p: Paint = undefined;
            const dc = BeginPaint(win, &p);
            Client.put(h, dc, (gdi.Rect{ .left = p.r.left, .top = p.r.top, .right = p.r.right, .bottom = p.r.bottom }).intersect(.{ .right = h.drawn.x, .bottom = h.drawn.y }));
            _ = EndPaint(win, &p);
            return 0;
        },
        0x14 => return 1,
        0x05 => {
            const minimized = 1;
            if (w == minimized) return 0;
            const nw: i32 = @intCast(l & 0xFFFF);
            const nh: i32 = @intCast(l >> 16 & 0xFFFF);
            if (nw == 0 or nh == 0 or (nw == h.w and nh == h.h)) return 0;
            h.w = nw;
            h.h = nh;
            c.add(h, K.size, nw, nh, 0, 0);
            c.step();
            return 0;
        },
        0x03 => {
            c.placed(h);
            c.add(h, K.moved, h.x, h.y, 0, 0);
            return 0;
        },
        0x2E0 => {
            if (h != c.hosts.items[0]) return 0;
            c.dpi = @intCast(w & 0xFFFF);
            const r: *const Box = @ptrFromInt(@as(usize, @bitCast(l)));
            c.add(h, K.settings, 0, 0, 0, 0);
            _ = SetWindowPos(win, null, r.left, r.top, r.right - r.left, r.bottom - r.top, 0x14);
            c.step();
            return 0;
        },
        0x24 => {
            const m: *Limits = @ptrFromInt(@as(usize, @bitCast(l)));
            var r: Box = .{ .right = h.limit.x, .bottom = h.limit.y };
            around(c, &r, h.style, h.ex);
            if (h.limit.x > 0) m.min = .{ .x = r.right - r.left, .y = r.bottom - r.top };
            return 0;
        },
        // moving or resizing the window blocks the event loop
        0x231 => _ = SetTimer(win, 1, 30, null),
        0x232 => _ = KillTimer(win, 1),
        0x113 => {
            c.step();
            return 0;
        },
        0x10 => {
            c.add(h, K.close, 0, 0, 0, 0);
            return 0;
        },
        0x06 => {
            const active = w & 0xFFFF != 0;
            const top = c.hosts.items[c.hosts.items.len - 1];
            // a menu is never active itself:
            if (!active and top.popup) c.add(top, K.activate, 0, 0, 0, 0);
            c.add(h, K.activate, 0, 0, @intFromBool(active), 0);
        },
        0x20 => if (l & 0xFFFF == 1) {
            c.cursor();
            return 1;
        },
        0x200 => c.mouse(h, K.mouse_move, l, 0),
        0x2A3 => {
            h.inside = false;
            c.add(h, K.mouse_leave, 0, 0, 0, 0);
        },
        0x201, 0x203 => c.mouse(h, K.button_down, l, 1),
        0x202 => c.mouse(h, K.button_up, l, 1),
        0x204, 0x206 => c.mouse(h, K.button_down, l, 2),
        0x205 => c.mouse(h, K.button_up, l, 2),
        0x207, 0x209 => c.mouse(h, K.button_down, l, 4),
        0x208 => c.mouse(h, K.button_up, l, 4),
        0x20A, 0x20E => {
            var p: Point = .{ .x = @as(i16, @truncate(l)), .y = @as(i16, @truncate(l >> 16)) };
            _ = ScreenToClient(win, &p);
            const turned: i32 = @as(i16, @bitCast(@as(u16, @truncate(w >> 16))));
            const sideways = msg == 0x20E;
            c.turned += turned;
            const n = @divTrunc(c.turned, 120);
            c.turned -= n * 120;
            if (n != 0) c.add(h, K.wheel, p.x, p.y, @bitCast(if (sideways) -n else n), mods() | if (sideways) zdos.Mod.left_shift else @as(u32, 0));
            return 0;
        },
        0x100, 0x101, 0x104, 0x105 => {
            const top = c.hosts.items[c.hosts.items.len - 1];
            const scan: u32 = @intCast(l >> 16 & 0xFF);
            const extended = l >> 24 & 1 != 0;
            c.add(if (top.popup) top else h, if (msg & 1 == 0) K.key_down else K.key_up, 0, 0, if (extended) 0xE000 | scan else scan, mods());
            const f4 = 0x3E;
            if (msg == 0x104 and scan == f4) return DefWindowProcW(win, msg, w, l);
            return 0;
        },
        0x102 => {
            const unit: u16 = @truncate(w);
            if (unit < 32 or unit == 127) return 0;
            if (std.unicode.utf16IsHighSurrogate(unit)) {
                h.high = unit;
                return 0;
            }
            const cp: u32 = if (std.unicode.utf16IsLowSurrogate(unit)) std.unicode.utf16DecodeSurrogatePair(&.{ h.high, unit }) catch return 0 else unit;
            c.add(h, K.char, 0, 0, cp, mods());
            return 0;
        },
        else => {},
    }
    return DefWindowProcW(win, msg, w, l);
}
