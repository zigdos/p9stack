const std = @import("std");
const builtin = @import("builtin");
const freetype = @import("freetype.zig");
pub const Time = @import("abi").Time;

pub const allocator = std.heap.c_allocator;
pub const win32 = @import("win32.zig");

pub const Mod = struct {
    pub const left_shift = 0x0001;
    pub const right_shift = 0x0002;
    pub const left_ctrl = 0x0004;
    pub const right_ctrl = 0x0008;
    pub const left_alt = 0x0010;
    pub const right_alt = 0x0020;
    pub const left_logo = 0x0040;
    pub const right_logo = 0x0080;
    pub const menu = 0x0100;
    pub const caps_lock = 0x1000;
    pub const num_lock = 0x2000;
    pub const scroll_lock = 0x4000;
};

pub const Error = error{ NotFound, AccessDenied, OutOfMemory, ReadError, WriteError, DiskFull, AlreadyExists, NotSupported, BadPath, Busy };

pub const separator = if (builtin.os.tag == .windows) "\\" else "/";

pub fn absolute(path: []const u8) bool {
    return std.fs.path.isAbsolute(path);
}

fn plain(e: anyerror) Error {
    return switch (e) {
        error.FileNotFound, error.NoDevice => error.NotFound,
        error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => error.AccessDenied,
        error.OutOfMemory => error.OutOfMemory,
        error.NoSpaceLeft, error.DiskQuota, error.FileTooBig => error.DiskFull,
        error.PathAlreadyExists => error.AlreadyExists,
        error.NameTooLong, error.BadPathName, error.InvalidUtf8, error.InvalidWtf8, error.NotDir, error.IsDir => error.BadPath,
        error.FileBusy, error.DeviceBusy, error.WouldBlock => error.Busy,
        else => error.ReadError,
    };
}

pub fn message(e: anyerror) []const u8 {
    return switch (e) {
        error.NotFound => "not found",
        error.AccessDenied => "access denied",
        error.OutOfMemory => "out of memory",
        error.ReadError => "can't be read",
        error.WriteError => "can't be written",
        error.DiskFull => "the disk is full",
        error.AlreadyExists => "it exists already",
        error.BadPath => "not a usable name",
        error.Busy => "in use",
        else => @errorName(e),
    };
}

pub fn millis() u64 {
    return @intCast(std.time.milliTimestamp());
}

pub fn getTime() Time {
    return timeOf(std.time.timestamp());
}

const libc = struct {
    const Tm = extern struct { sec: c_int = 0, min: c_int = 0, hour: c_int = 0, mday: c_int = 0, mon: c_int = 0, year: c_int = 0, wday: c_int = 0, yday: c_int = 0, is_dst: c_int = 0, rest: [8]c_long = @splat(0) };
    const localtime_r = @extern(*const fn (*const i64, *Tm) callconv(.c) ?*Tm, .{ .name = if (builtin.os.tag == .netbsd) "__localtime_r50" else "localtime_r" });
    extern fn _localtime64(*const i64) ?*Tm;
    extern fn mktime(*Tm) i64;
    extern fn _mktime64(*Tm) i64;
};

pub fn sleep(ms: u32) void {
    std.time.sleep(@as(u64, ms) * std.time.ns_per_ms);
}

pub fn printf(comptime f: []const u8, args: anytype) void {
    std.debug.print(f, args);
}

// A thread of ZDOS prepares itself
pub const cc: std.builtin.CallingConvention = .c;
pub fn tlsStart() bool {
    return true;
}

pub fn secondsOf(t: Time) ?i64 {
    if (t.year < 1970 or t.month == 0) return null;
    var x: libc.Tm = .{ .sec = t.second, .min = t.minute, .hour = t.hour, .mday = t.day, .mon = @as(c_int, t.month) - 1, .year = @as(c_int, t.year) - 1900 };
    // summer time or not is found out:
    x.is_dst = -1;
    const s = if (builtin.os.tag == .windows) libc._mktime64(&x) else libc.mktime(&x);
    return if (s < 0) null else s;
}

pub fn timeOf(s: i64) Time {
    var room: libc.Tm = .{};
    const t = (if (builtin.os.tag == .windows) libc._localtime64(&s) else libc.localtime_r(&s, &room)) orelse return .{};
    return .{ .year = @intCast(t.year + 1900), .month = @intCast(t.mon + 1), .day = @intCast(t.mday), .hour = @intCast(t.hour), .minute = @intCast(t.min), .second = @intCast(t.sec) };
}

pub fn getVar(name: []const u8, buf: []u8) ?[]const u8 {
    const real = if (builtin.os.tag == .windows and std.mem.eql(u8, name, "HOME")) "USERPROFILE" else name;
    const v = std.process.getEnvVarOwned(allocator, real) catch return null;
    defer allocator.free(v);
    if (v.len > buf.len) return null;
    @memcpy(buf[0..v.len], v);
    return buf[0..v.len];
}

const embedded = .{
    .{ "Inter-var_opsz_wght.ttf", @embedFile("inter") },
    .{ "Inter-Italic-var_opsz_wght.ttf", @embedFile("inter_italic") },
};

pub const seek_end = std.math.maxInt(u64);

pub const File = struct {
    f: std.fs.File = undefined,
    data: ?[]const u8 = null,
    at: ?*u64 = null,

    pub fn close(f: File) void {
        if (f.at) |p| allocator.destroy(p) else f.f.close();
    }
    pub fn size(f: File) Error!u64 {
        if (f.data) |d| return d.len;
        return f.f.getEndPos() catch |e| plain(e);
    }
    pub fn seek(f: File, pos: u64) Error!void {
        if (f.at) |p| {
            p.* = pos;
        } else (if (pos == seek_end) f.f.seekFromEnd(0) else f.f.seekTo(pos)) catch |e| return plain(e);
    }
    pub fn read(f: File, buf: []u8) Error!usize {
        const d = f.data orelse return f.f.read(buf) catch |e| plain(e);
        const from: usize = @intCast(@min(f.at.?.*, d.len));
        const n = @min(buf.len, d.len - from);
        @memcpy(buf[0..n], d[from..][0..n]);
        f.at.?.* += n;
        return n;
    }
    pub fn write(f: File, b: []const u8) Error!usize {
        return f.f.write(b) catch |e| switch (plain(e)) {
            error.ReadError => error.WriteError,
            else => |x| x,
        };
    }
    pub fn writeAll(f: File, b: []const u8) Error!void {
        var done: usize = 0;
        while (done < b.len) done += try f.write(b[done..]);
    }
    pub fn setTime(f: File, t: Time) Error!void {
        const s = secondsOf(t) orelse return;
        const ns = @as(i128, s) * std.time.ns_per_s;
        f.f.updateTimes(ns, ns) catch |e| return plain(e);
    }
    pub fn commit(f: File) Error!void {
        f.f.sync() catch {};
    }
};

pub const OpenMode = enum { read, write, update };

pub fn open(path: []const u8, mode: OpenMode) Error!File {
    // The toolkit's fonts, by their name on ZDOS:
    const name = path[if (std.mem.lastIndexOfScalar(u8, path, '\\')) |i| i + 1 else 0..];
    inline for (embedded) |e| if (mode == .read and std.mem.eql(u8, name, e[0])) {
        const at = try allocator.create(u64);
        at.* = 0;
        return .{ .data = e[1], .at = at };
    };
    const d = std.fs.cwd();
    return .{ .f = (switch (mode) {
        .read => d.openFile(path, .{}),
        .write => d.createFile(path, .{ .read = true }),
        .update => d.openFile(path, .{ .mode = .read_write }),
    }) catch |e| return plain(e) };
}

pub fn delete(path: []const u8) Error!void {
    std.fs.cwd().deleteFile(path) catch |e| return plain(e);
}

pub fn move(from: []const u8, to: []const u8) Error!void {
    std.fs.cwd().rename(from, to) catch |e| return plain(e);
}

pub fn makeDir(path: []const u8) Error!void {
    std.fs.cwd().makeDir(path) catch |e| return plain(e);
}

pub const DirEntry = struct {
    name_buf: [768]u8 = undefined,
    name_len: usize = 0,
    is_dir: bool = false,
    size: u64 = 0,
    modified: Time = .{},

    pub fn name(e: *const DirEntry) []const u8 {
        return e.name_buf[0..e.name_len];
    }
};

pub fn stat(path: []const u8) Error!DirEntry {
    if (path.len == 0) return error.NotFound;
    const s = std.fs.cwd().statFile(path) catch |e| {
        if (e != error.IsDir) return plain(e);
        return .{ .is_dir = true };
    };
    return .{ .is_dir = s.kind == .directory, .size = s.size, .modified = timeOf(@intCast(@divFloor(s.mtime, std.time.ns_per_s))) };
}

pub const StatEx = struct { valid: u32, mode: u32 };
pub const StatValid = struct {
    pub const mode = 1;
};

pub fn statEx(path: []const u8) Error!StatEx {
    if (builtin.os.tag == .windows) return .{ .valid = 0, .mode = 0 };
    const s = std.fs.cwd().statFile(path) catch |e| return plain(e);
    return .{ .valid = StatValid.mode, .mode = @intCast(s.mode) };
}

pub fn deleteTree(path: []const u8) Error!void {
    std.fs.cwd().deleteTree(path) catch |e| return plain(e);
}

pub const Dir = struct {
    it: *std.fs.Dir.Iterator,

    pub fn next(d: Dir, e: *DirEntry) Error!bool {
        const x = (d.it.next() catch |err| return plain(err)) orelse return false;
        e.* = .{ .is_dir = x.kind == .directory };
        if (d.it.dir.statFile(x.name)) |s| {
            e.is_dir = s.kind == .directory;
            e.size = s.size;
            e.modified = timeOf(@intCast(@divFloor(s.mtime, std.time.ns_per_s)));
        } else |err| if (err == error.IsDir) {
            e.is_dir = true;
            if (folderTime(d.it.dir, x.name)) |t| e.modified = t;
        }
        e.name_len = @min(x.name.len, e.name_buf.len);
        @memcpy(e.name_buf[0..e.name_len], x.name[0..e.name_len]);
        return true;
    }
    pub fn close(d: Dir) void {
        d.it.dir.close();
        allocator.destroy(d.it);
    }
};

fn folderTime(in: std.fs.Dir, name: []const u8) ?Time {
    var d = in.openDir(name, .{}) catch return null;
    defer d.close();
    const s = d.stat() catch return null;
    return timeOf(@intCast(@divFloor(s.mtime, std.time.ns_per_s)));
}

pub fn openDir(path: []const u8) Error!Dir {
    var d = std.fs.cwd().openDir(path, .{ .iterate = true }) catch |e| return plain(e);
    errdefer d.close();
    const it = try allocator.create(std.fs.Dir.Iterator);
    it.* = d.iterate();
    return .{ .it = it };
}

// The slots harfbuzz.zig reads
const shaper = .{
    .{ "hb_font_destroy", 301 },               .{ "hb_buffer_create", 338 },   .{ "hb_buffer_destroy", 343 },            .{ "hb_buffer_guess_segment_properties", 358 },
    .{ "hb_buffer_clear_contents", 373 },      .{ "hb_buffer_add_utf8", 380 }, .{ "hb_buffer_get_length", 387 },         .{ "hb_buffer_get_glyph_infos", 388 },
    .{ "hb_buffer_get_glyph_positions", 389 }, .{ "hb_shape", 417 },           .{ "hb_ft_font_create_referenced", 549 }, .{ "hb_ft_font_set_load_flags", 553 },
    .{ "hb_ft_font_changed", 555 },
};

var ft_table: [freetype.names.len + 1]usize = undefined;
var hb_table: [556]usize = @splat(0);

fn absent() callconv(.c) noreturn {
    @panic("a function the system's library lacks");
}

const built_in = struct {
    extern fn freetype_table() [*]const ?*const anyopaque;
};

// The BSDs number libraries in their own ways and have more places for them
fn shared(comptime name: []const u8, comptime number: []const u8) ?std.DynLib {
    inline for (.{ "", "/usr/local/lib/", "/usr/X11R7/lib/", "/usr/X11R6/lib/" }) |d| inline for (.{ number, "" }) |n| {
        if (std.DynLib.open(d ++ name ++ ".so" ++ n)) |l| return l else |_| {}
    };
    return null;
}

// ZDOS's shape of a library: the count, then its functions by number
pub fn loadLibrary(name: []const u8) Error!*const anyopaque {
    if (builtin.os.tag == .windows or builtin.os.tag == .macos) {
        if (!std.mem.eql(u8, name, "FREETYPE")) return error.NotFound;
        ft_table[0] = freetype.names.len;
        const got = built_in.freetype_table();
        for (ft_table[1..], 0..) |*f, i| f.* = @intFromPtr(got[i] orelse @as(*const anyopaque, @ptrCast(&absent)));
        return &ft_table;
    }
    if (std.mem.eql(u8, name, "FREETYPE")) {
        var lib = shared("libfreetype", ".6") orelse return error.NotFound;
        ft_table[0] = freetype.names.len;
        @setEvalBranchQuota(100000);
        inline for (freetype.names, 1..) |n, i| ft_table[i] = @intFromPtr(lib.lookup(*const anyopaque, std.fmt.comptimePrint("{s}", .{n})) orelse @as(*const anyopaque, @ptrCast(&absent)));
        return &ft_table;
    }
    if (std.mem.eql(u8, name, "HARFBUZZ")) {
        var lib = shared("libharfbuzz", ".0") orelse return error.NotFound;
        hb_table[0] = hb_table.len - 1;
        inline for (shaper) |s| hb_table[s[1]] = @intFromPtr(lib.lookup(*const anyopaque, s[0]) orelse return error.NotFound);
        return &hb_table;
    }
    return error.NotFound;
}
