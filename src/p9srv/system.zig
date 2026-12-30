// What differs by system: files, the socket, the log
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const windows = builtin.os.tag == .windows;
const ws = std.os.windows.ws2_32;

const os = if (windows) @import("windows.zig") else @import("posix.zig");
pub const Root = os.Root;
pub const File = os.File;
pub const List = os.List;
pub const validName = os.validName;
pub const mode_by_handle = true;
pub const become = os.become;

pub const most_data = 1 << 20; // of a message
pub const most_fids = 16384;
pub const most_path = 8192;

// THE SOCKET

pub const Socket = posix.socket_t;

pub fn receive(socket: Socket, buf: []u8) !usize {
    if (windows) {
        const n = ws.recv(socket, buf.ptr, @intCast(buf.len), 0);
        return if (n < 0) error.Lost else @intCast(n);
    }
    return posix.recv(socket, buf, 0);
}

pub fn transmit(socket: Socket, data: []const u8) !usize {
    if (windows) {
        const n = ws.send(socket, data.ptr, @intCast(data.len), 0);
        return if (n < 0) error.Lost else @intCast(n);
    }
    return posix.send(socket, data, if (builtin.os.tag.isDarwin()) 0 else posix.MSG.NOSIGNAL);
}

// How long a client may stay silent (0: any time)
pub fn setTimeouts(socket: Socket, silent_ms: u32) void {
    timeout(socket, posix.SO.RCVTIMEO, silent_ms);
    timeout(socket, posix.SO.SNDTIMEO, 60_000);
}

fn timeout(socket: Socket, option: u32, ms: u32) void {
    const t: posix.timeval = .{ .sec = @intCast(ms / 1000), .usec = 0 };
    posix.setsockopt(socket, posix.SOL.SOCKET, option, if (windows) std.mem.asBytes(&ms) else std.mem.asBytes(&t)) catch {};
}

// A client that is gone without a word is noticed in 2 minutes
pub fn prepare(socket: Socket) void {
    const Option = struct { u32, c_int };
    const probes: []const Option = switch (builtin.os.tag) {
        .linux => &.{ .{ 4, 60 }, .{ 5, 15 }, .{ 6, 4 } },
        .windows => &.{ .{ 3, 60 }, .{ 17, 15 }, .{ 16, 4 } },
        .macos => &.{ .{ 0x10, 60 }, .{ 0x101, 15 }, .{ 0x102, 4 } },
        else => &.{},
    };
    set(socket, posix.SOL.SOCKET, posix.SO.KEEPALIVE, 1);
    set(socket, posix.IPPROTO.TCP, posix.TCP.NODELAY, 1);
    for (probes) |p| set(socket, posix.IPPROTO.TCP, p[0], p[1]);
}

fn set(socket: Socket, level: i32, option: u32, value: c_int) void {
    posix.setsockopt(socket, level, option, std.mem.asBytes(&value)) catch {};
}

pub fn peer(socket: Socket, buf: []u8) []const u8 {
    var x: posix.sockaddr.storage = std.mem.zeroes(posix.sockaddr.storage);
    var len: posix.socklen_t = @sizeOf(@TypeOf(x));
    posix.getpeername(socket, @ptrCast(&x), &len) catch {};
    return std.fmt.bufPrint(buf, "{}", .{std.net.Address.initPosix(@ptrCast(&x))}) catch "";
}

// THE REST

pub fn random(out: []u8) void {
    std.crypto.random.bytes(out);
}

pub fn millis() u64 {
    if (windows) return GetTickCount64();
    const t = posix.clock_gettime(.MONOTONIC) catch return 0;
    return @as(u64, @intCast(t.sec)) * 1000 + @as(u64, @intCast(t.nsec)) / 1_000_000;
}

pub fn sleep(ms: u32) void {
    std.time.sleep(@as(u64, ms) * std.time.ns_per_ms);
}

pub var quiet = false;

pub fn log(comptime format: []const u8, args: anytype) void {
    if (!quiet) std.debug.print(format ++ "\n", args);
}

extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
