// Drag and drop on Windows (OLE), both ways. A drop on another
// program is held until dragReady: its files are there
const std = @import("std");
const zdos = @import("zdos.zig");
const events = @import("events.zig");
const win = @import("win.zig");
const Client = win.Client;
const K = events.EventKind;
const a = zdos.allocator;
const cc: std.builtin.CallingConvention = .winapi;
const H = ?*anyopaque;
const Result = i32;

const ok: Result = 0;
const no: Result = 1;
const drop_now: Result = 0x40100;
const canceled: Result = 0x40101;
const default_cursors: Result = 0x40102;
const not_supported: Result = @bitCast(@as(u32, 0x80004001));
const no_interface: Result = @bitCast(@as(u32, 0x80004002));
const no_memory: Result = @bitCast(@as(u32, 0x8007000E));
const bad_format: Result = @bitCast(@as(u32, 0x80040064));

const Guid = extern struct { a: u32, b: u16 = 0, c: u16 = 0, d: [8]u8 = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };
const Format = extern struct { kind: u16, device: H = null, aspect: u32 = 1, index: i32 = -1, medium: u32 = 1 };
const Medium = extern struct { medium: u32 = 0, handle: H = null, owner: H = null };
const Files = extern struct { offset: u32 = @sizeOf(Files), x: i32 = 0, y: i32 = 0, outside: i32 = 0, wide: i32 = 1 };
const hdrop: Format = .{ .kind = 15 };

extern "ole32" fn OleInitialize(H) callconv(cc) Result;
extern "ole32" fn RegisterDragDrop(H, *const Object) callconv(cc) Result;
extern "ole32" fn RevokeDragDrop(H) callconv(cc) Result;
extern "ole32" fn DoDragDrop(*const Object, *const Object, u32, *u32) callconv(cc) Result;
extern "ole32" fn ReleaseStgMedium(*Medium) callconv(cc) void;
extern "shell32" fn SHCreateStdEnumFmtEtc(u32, *const Format, *H) callconv(cc) Result;
extern "shell32" fn DragQueryFileW(H, u32, ?[*]u16, u32) callconv(cc) u32;
extern "kernel32" fn GlobalAlloc(u32, usize) callconv(cc) H;
extern "kernel32" fn GlobalLock(H) callconv(cc) ?[*]u8;
extern "kernel32" fn GlobalUnlock(H) callconv(cc) i32;
extern "user32" fn ReleaseCapture() callconv(cc) i32;
extern "user32" fn GetAsyncKeyState(i32) callconv(cc) i16;

// Static objects: no count of references
const Object = extern struct { table: *const anyopaque };
const Unknown = extern struct {
    query: *const fn (*Object, *const Guid, *?*Object) callconv(cc) Result,
    hold: *const fn (*Object) callconv(cc) u32 = &one,
    release: *const fn (*Object) callconv(cc) u32 = &one,

    fn of(comptime id: Guid) Unknown {
        return .{ .query = &struct {
            fn query(o: *Object, asked: *const Guid, out: *?*Object) callconv(cc) Result {
                const unknown: Guid = .{ .a = 0 };
                const has = std.meta.eql(asked.*, id) or std.meta.eql(asked.*, unknown);
                out.* = if (has) o else null;
                return if (has) ok else no_interface;
            }
        }.query };
    }
};
fn one(_: *Object) callconv(cc) u32 {
    return 1;
}

const DataTable = extern struct {
    base: Unknown = .of(.{ .a = 0x10E }),
    get: *const fn (*Object, *const Format, *Medium) callconv(cc) Result = &getData,
    get_here: *const fn (*Object, *const Format, *Medium) callconv(cc) Result = &getHere,
    query: *const fn (*Object, *const Format) callconv(cc) Result = &queryData,
    canonical: *const fn (*Object, *const Format, *Format) callconv(cc) Result = &canonical,
    set: *const fn (*Object, *const Format, *Medium, i32) callconv(cc) Result = &setData,
    list: *const fn (*Object, u32, *H) callconv(cc) Result = &listFormats,
    advise: *const fn (*Object, *const Format, u32, H, *u32) callconv(cc) Result = &advise,
    unadvise: *const fn (*Object, u32) callconv(cc) Result = &unadvise,
    advises: *const fn (*Object, *H) callconv(cc) Result = &advises,
};
const SourceTable = extern struct {
    base: Unknown = .of(.{ .a = 0x121 }),
    go_on: *const fn (*Object, i32, u32) callconv(cc) Result = &goOn,
    feedback: *const fn (*Object, u32) callconv(cc) Result = &feedback,
};
// Points come as one number of 64 bits
const TargetTable = extern struct {
    base: Unknown = .of(.{ .a = 0x122 }),
    enter: *const fn (*Object, *Object, u32, u64, *u32) callconv(cc) Result = &enter,
    over: *const fn (*Object, u32, u64, *u32) callconv(cc) Result = &over,
    leave: *const fn (*Object) callconv(cc) Result = &leave,
    drop: *const fn (*Object, *Object, u32, u64, *u32) callconv(cc) Result = &drop,
};
const data_table: DataTable = .{};
const source_table: SourceTable = .{};
const target_table: TargetTable = .{};
const data: Object = .{ .table = &data_table };
const source: Object = .{ .table = &source_table };

const Target = extern struct { object: Object, window: u32, win: H };

var client: *Client = undefined;
// in:
var paths: []u8 = &.{};
var effect: u32 = 0;
var over_own = false;
// out:
var list: []u16 = &.{};
var window: u32 = 0;
var pending = false;
var active = false;
var target_takes = false;
var ready: ?bool = null;

pub fn begin() void {
    _ = OleInitialize(null);
}

pub fn accept(id: u32, handle: H) void {
    const t = a.create(Target) catch return;
    t.* = .{ .object = .{ .table = &target_table }, .window = id, .win = handle };
    if (RegisterDragDrop(handle, &t.object) != ok) a.destroy(t);
}

pub fn refuse(handle: H) void {
    _ = RevokeDragDrop(handle);
}

pub fn answer(e: u32) void {
    effect = e;
}

pub fn taken(al: std.mem.Allocator) ?[]u8 {
    return al.dupe(u8, paths) catch null;
}

// OUT

pub fn start(id: u32, text: []const u8) error{ OutOfMemory, BadRequest }!void {
    if (pending or active) return error.BadRequest;
    const wide = std.unicode.wtf8ToWtf16LeAlloc(a, text) catch return error.OutOfMemory;
    for (wide) |*u| if (u.* == '\n') {
        u.* = 0;
    };
    a.free(list);
    list = wide;
    window = id;
    ready = null;
    pending = true;
}

pub fn isReady(all: bool) void {
    ready = all;
}

// From the event loop: Windows doesn't return until the drop
pub fn run(c: *Client) bool {
    if (!pending) return false;
    pending = false;
    client = c;
    active = true;
    over_own = false;
    _ = ReleaseCapture();
    const copy = 1;
    var got: u32 = 0;
    const h = c.timer(window, true);
    const r = DoDragDrop(&data, &source, copy, &got);
    if (h) _ = c.timer(window, false);
    active = false;
    c.tell(window, K.drag_end, 0, 0, if (r != drop_now) 0 else if (over_own) events.Drop.move else got);
    return true;
}

fn goOn(_: *Object, escape: i32, keys: u32) callconv(cc) Result {
    if (escape != 0 or ready == false) return canceled;
    const mouse_buttons = 0x13;
    if (keys & mouse_buttons != 0) return ok;
    if (over_own) return drop_now;
    if (!target_takes) return canceled;
    _ = ReleaseCapture();
    const escape_key = 0x1B;
    while (ready == null) {
        if (GetAsyncKeyState(escape_key) < 0) return canceled;
        client.pump(50);
    }
    return if (ready.?) drop_now else canceled;
}

fn feedback(_: *Object, e: u32) callconv(cc) Result {
    target_takes = e & 0x7FFFFFFF != 0;
    return default_cursors;
}

fn getData(_: *Object, f: *const Format, out: *Medium) callconv(cc) Result {
    out.* = .{};
    const r = queryData(undefined, f);
    if (r != ok) return r;
    const size = @sizeOf(Files) + (list.len + 2) * 2;
    const moveable_and_zero = 0x42;
    const m = GlobalAlloc(moveable_and_zero, size) orelse return no_memory;
    const p = GlobalLock(m) orelse return no_memory;
    @memcpy(p[0..@sizeOf(Files)], std.mem.asBytes(&Files{}));
    @memcpy(p[@sizeOf(Files)..][0 .. list.len * 2], std.mem.sliceAsBytes(list));
    _ = GlobalUnlock(m);
    out.* = .{ .medium = 1, .handle = m };
    return ok;
}

fn queryData(_: *Object, f: *const Format) callconv(cc) Result {
    return if (f.kind == hdrop.kind and f.aspect == hdrop.aspect and f.medium & hdrop.medium != 0) ok else bad_format;
}

fn listFormats(_: *Object, way: u32, out: *H) callconv(cc) Result {
    const of_get = 1;
    out.* = null;
    return if (way == of_get) SHCreateStdEnumFmtEtc(1, &hdrop, out) else not_supported;
}

fn getHere(_: *Object, _: *const Format, _: *Medium) callconv(cc) Result {
    return not_supported;
}
fn canonical(_: *Object, _: *const Format, out: *Format) callconv(cc) Result {
    out.device = null;
    return not_supported;
}
fn setData(_: *Object, _: *const Format, _: *Medium, _: i32) callconv(cc) Result {
    return not_supported;
}
fn advise(_: *Object, _: *const Format, _: u32, _: H, _: *u32) callconv(cc) Result {
    return not_supported;
}
fn unadvise(_: *Object, _: u32) callconv(cc) Result {
    return not_supported;
}
fn advises(_: *Object, _: *H) callconv(cc) Result {
    return not_supported;
}

// IN

fn of(o: *Object) *Target {
    return @fieldParentPtr("object", o);
}

fn tell(o: *Object, kind: u32, point: u64) void {
    const t = of(o);
    const at = client.within(t.win, @truncate(@as(i64, @bitCast(point))), @truncate(@as(i64, @bitCast(point)) >> 32));
    client.tell(t.window, kind, at[0], at[1], if (active) events.Drop.move else events.Drop.copy);
}

fn takes(e: *u32) void {
    const copy = 1;
    e.* = if (effect != 0) e.* & copy else 0;
}

fn enter(o: *Object, from: *Object, _: u32, point: u64, e: *u32) callconv(cc) Result {
    client = win.current();
    effect = 0;
    over_own = active;
    a.free(paths);
    paths = pathsOf(from) catch &.{};
    if (paths.len > 0) tell(o, K.drag_enter, point);
    if (active) client.step();
    takes(e);
    return ok;
}

fn over(o: *Object, _: u32, point: u64, e: *u32) callconv(cc) Result {
    if (paths.len > 0) tell(o, K.drag_over, point);
    if (active) client.step();
    takes(e);
    return ok;
}

fn leave(o: *Object) callconv(cc) Result {
    over_own = false;
    if (paths.len > 0) client.tell(of(o).window, K.drag_leave, 0, 0, 0);
    return ok;
}

fn drop(o: *Object, _: *Object, _: u32, point: u64, e: *u32) callconv(cc) Result {
    if (paths.len > 0) tell(o, K.drag_drop, point);
    takes(e);
    return ok;
}

fn pathsOf(from: *Object) error{ OutOfMemory, NoFiles }![]u8 {
    var m: Medium = .{};
    const table: *const DataTable = @ptrCast(@alignCast(from.table));
    if (table.get(from, &hdrop, &m) != ok) return error.NoFiles;
    defer ReleaseStgMedium(&m);
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(a);
    const all = 0xFFFFFFFF;
    for (0..DragQueryFileW(m.handle, all, null, 0)) |i| {
        const n = DragQueryFileW(m.handle, @intCast(i), null, 0);
        const wide = try a.alloc(u16, n + 1);
        defer a.free(wide);
        _ = DragQueryFileW(m.handle, @intCast(i), wide.ptr, n + 1);
        const path = std.unicode.wtf16LeToWtf8Alloc(a, wide[0..n]) catch return error.OutOfMemory;
        defer a.free(path);
        try out.appendSlice(a, path);
        try out.append(a, '\n');
    }
    return out.toOwnedSlice(a);
}
