// Files, folders, and times of this computer
const std = @import("std");
const builtin = @import("builtin");
const zdos = @import("../zdos/zdos.zig");
const sys = @import("../zdos/system.zig");
const app = @import("app.zig");
const link = @import("root").link;
const windows = builtin.os.tag == .windows;

pub const separator = zdos.separator;
// A file manager may copy after the end of a drag
pub const drags_end = false;

pub fn home(buf: []u8) []const u8 {
    return zdos.getVar("HOME", buf) orelse if (windows) "C:\\" else "/";
}

pub fn isPath(text: []const u8) bool {
    return zdos.absolute(text);
}

// With keys in it
pub fn openPrivate(path: []const u8) zdos.Error!zdos.File {
    const f = try zdos.open(path, .write);
    if (!windows) f.f.chmod(0o600) catch {};
    return f;
}

extern "shell32" fn ShellExecuteW(?*anyopaque, ?[*:0]const u16, [*:0]const u16, ?[*:0]const u16, ?[*:0]const u16, i32) callconv(.winapi) isize;

// A file by the program its type opens with
pub fn open(path: []const u8) void {
    if (windows) {
        const wide = std.unicode.wtf8ToWtf16LeAllocZ(zdos.allocator, path) catch return;
        defer zdos.allocator.free(wide);
        const show = 1;
        _ = ShellExecuteW(null, null, wide, null, null, show);
        return;
    }
    var child = std.process.Child.init(&.{ if (builtin.os.tag == .macos) "open" else "xdg-open", path }, zdos.allocator);
    child.spawn() catch return;
    const t = std.Thread.spawn(.{}, reap, .{child}) catch return;
    t.detach();
}

fn reap(child: std.process.Child) void {
    var c = child;
    _ = c.wait() catch {};
}

// step: the loop's, for drags and resizes that block it
pub fn begin(step: *const fn () void) void {
    if (@hasField(@TypeOf(app.client), "idle")) app.client.idle = step;
    clean();
}

pub fn end() void {
    clean();
}

pub fn dragReady(ok: bool) void {
    app.client.dragReady(ok);
}

// TEMPORARY FILES: a private folder; those of drags go an hour later

extern fn getuid() u32;

fn base(buf: []u8) []const u8 {
    var vb: [260]u8 = undefined;
    const v = zdos.getVar(if (windows) "TEMP" else "TMPDIR", &vb) orelse if (windows) "C:\\Windows\\Temp" else "/tmp";
    const t = std.mem.trimRight(u8, v, separator);
    if (windows) return std.fmt.bufPrint(buf, "{s}\\{s}", .{ t, link.name }) catch "";
    const user = getuid();
    const path = std.fmt.bufPrint(buf, "{s}/{s}-{d}", .{ t, link.name, user }) catch return "";
    std.posix.mkdir(path, 0o700) catch {};
    // made by another user, or a link: not used:
    var d = std.fs.openDirAbsolute(path, .{ .no_follow = true }) catch return "";
    defer d.close();
    const s = std.posix.fstat(d.fd) catch return "";
    return if (s.uid == user and s.mode & 0o077 == 0) path else "";
}

fn temp(buf: []u8, sub: []const u8) []const u8 {
    var bb: [300]u8 = undefined;
    const b = base(&bb);
    if (b.len == 0) return "";
    return std.fmt.bufPrint(buf, "{s}{s}{s}", .{ b, separator, sub }) catch "";
}

pub fn ownTemp(buf: []u8) []const u8 {
    var nb: [16]u8 = undefined;
    return temp(buf, std.fmt.bufPrint(&nb, "{d}", .{sys.taskId()}) catch "0");
}

pub fn openTemp(buf: []u8) []const u8 {
    return temp(buf, "OPEN");
}

fn clean() void {
    var bb: [300]u8 = undefined;
    const b = base(&bb);
    if (b.len == 0) return;
    var d = std.fs.openDirAbsolute(b, .{ .iterate = true }) catch return;
    defer d.close();
    const hour = 3600 * std.time.ns_per_s;
    var it = d.iterate();
    while (it.next() catch null) |e| {
        _ = std.fmt.parseInt(u32, e.name, 10) catch continue;
        var x = d.openDir(e.name, .{}) catch continue;
        const s = x.stat();
        x.close();
        const at = (s catch continue).mtime;
        if (std.time.nanoTimestamp() - at > hour) d.deleteTree(e.name) catch {};
    }
}

// TIMES

pub fn fromUnix(secs: u32) zdos.Time {
    return zdos.timeOf(secs);
}

pub fn unixTime(t: zdos.Time) ?u32 {
    return std.math.cast(u32, zdos.secondsOf(t) orelse return null);
}
