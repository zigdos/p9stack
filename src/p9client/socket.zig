// The connection to a server
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const windows = builtin.os.tag == .windows;
const ws = std.os.windows.ws2_32;

pub fn random(out: []u8) void {
    std.crypto.random.bytes(out);
}

pub const Socket = struct {
    s: posix.socket_t,

    pub fn connect(host: []const u8, port: u16, ms: u32) error{NoAnswer}!Socket {
        // the names of Windows need its library started:
        if (windows) _ = std.os.windows.WSAStartup(2, 2) catch return error.NoAnswer;
        const list = std.net.getAddressList(std.heap.smp_allocator, host, port) catch return error.NoAnswer;
        defer list.deinit();
        for (list.addrs) |x| return .{ .s = open(x, ms) catch continue };
        return error.NoAnswer;
    }

    fn open(address: std.net.Address, ms: u32) !posix.socket_t {
        const s = try posix.socket(address.any.family, posix.SOCK.STREAM | if (windows) 0 else @as(u32, posix.SOCK.CLOEXEC), posix.IPPROTO.TCP);
        errdefer posix.close(s);
        try block(s, false);
        posix.connect(s, &address.any, address.getOsSockLen()) catch |err| if (err != error.WouldBlock) return err;
        var fds = [1]posix.pollfd{.{ .fd = s, .events = posix.POLL.OUT, .revents = 0 }};
        if (try poll(&fds, ms) <= 0) return error.TimedOut;
        if (windows) {
            var code: i32 = 0;
            var size: i32 = @sizeOf(i32);
            if (ws.getsockopt(s, posix.SOL.SOCKET, posix.SO.ERROR, std.mem.asBytes(&code), &size) != 0 or code != 0) return error.Failed;
        } else try posix.getsockoptError(s);
        try block(s, true);
        const on = std.mem.toBytes(@as(c_int, 1));
        posix.setsockopt(s, posix.IPPROTO.TCP, posix.TCP.NODELAY, &on) catch {};
        posix.setsockopt(s, posix.SOL.SOCKET, posix.SO.KEEPALIVE, &on) catch {};
        // no signal when the server is gone:
        if (builtin.os.tag == .macos) posix.setsockopt(s, posix.SOL.SOCKET, posix.SO.NOSIGPIPE, &on) catch {};
        return s;
    }

    fn block(s: posix.socket_t, on: bool) !void {
        if (windows) {
            var v: u32 = @intFromBool(!on);
            if (ws.ioctlsocket(s, ws.FIONBIO, &v) != 0) return error.Failed;
            return;
        }
        const nonblock = @as(usize, 1) << @bitOffsetOf(posix.O, "NONBLOCK");
        const flags = try posix.fcntl(s, posix.F.GETFL, 0);
        _ = try posix.fcntl(s, posix.F.SETFL, if (on) flags & ~nonblock else flags | nonblock);
    }

    fn poll(fds: []posix.pollfd, ms: u32) !isize {
        if (windows) return ws.WSAPoll(fds.ptr, @intCast(fds.len), @intCast(ms));
        return @intCast(try posix.poll(fds, @intCast(ms)));
    }

    // How long an answer may take
    pub fn setTimeout(c: Socket, ms: u32) void {
        const t: posix.timeval = .{ .sec = @intCast(ms / 1000), .usec = 0 };
        const v = if (windows) std.mem.asBytes(&ms) else std.mem.asBytes(&t);
        for ([_]u32{ posix.SO.RCVTIMEO, posix.SO.SNDTIMEO }) |o| posix.setsockopt(c.s, posix.SOL.SOCKET, o, v) catch {};
    }

    pub fn send(c: Socket, data: []const u8) error{Lost}!void {
        var n: usize = 0;
        while (n < data.len) {
            const rest = data[n..];
            if (windows) {
                const k = ws.send(c.s, rest.ptr, @intCast(rest.len), 0);
                if (k <= 0) return error.Lost;
                n += @intCast(k);
            } else n += posix.send(c.s, rest, if (builtin.os.tag == .macos) 0 else posix.MSG.NOSIGNAL) catch return error.Lost;
        }
    }

    pub fn receive(c: Socket, buf: []u8) error{Lost}!void {
        var n: usize = 0;
        while (n < buf.len) {
            const rest = buf[n..];
            const k: usize = if (windows) @intCast(@max(0, ws.recv(c.s, rest.ptr, @intCast(rest.len), 0))) else posix.recv(c.s, rest, 0) catch return error.Lost;
            if (k == 0) return error.Lost;
            n += k;
        }
    }

    pub fn close(c: Socket) void {
        posix.close(c.s);
    }
};
