// The kernel's side: mounting without root by fusermount3, and the
// messages of /dev/fuse (linux/fuse.h)
const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;

pub const Op = struct {
    pub const lookup = 1;
    pub const forget = 2;
    pub const getattr = 3;
    pub const setattr = 4;
    pub const readlink = 5;
    pub const symlink = 6;
    pub const mknod = 8;
    pub const mkdir = 9;
    pub const unlink = 10;
    pub const rmdir = 11;
    pub const rename = 12;
    pub const link = 13;
    pub const open = 14;
    pub const read = 15;
    pub const write = 16;
    pub const statfs = 17;
    pub const release = 18;
    pub const fsync = 20;
    pub const init = 26;
    pub const opendir = 27;
    pub const readdir = 28;
    pub const releasedir = 29;
    pub const create = 35;
    pub const interrupt = 36;
    pub const destroy = 38;
    pub const batch_forget = 42;
    pub const readdirplus = 44;
    pub const rename2 = 45;
};

pub const Set = struct {
    pub const mode = 1;
    pub const uid = 2;
    pub const gid = 4;
    pub const size = 8;
    pub const atime = 16;
    pub const mtime = 32;
    pub const fh = 64;
    pub const atime_now = 128;
    pub const mtime_now = 256;
};

pub const Init = struct {
    pub const async_read = 1;
    pub const atomic_truncate = 1 << 3;
    pub const big_writes = 1 << 5;
    pub const auto_invalidate = 1 << 12;
    pub const readdirplus = 1 << 13;
    pub const readdirplus_auto = 1 << 14;
    pub const parallel_dirops = 1 << 18;
};

pub const getattr_fh = 1;
pub const no_replace = 1;

pub const Head = extern struct {
    len: u32,
    op: u32,
    unique: u64,
    node: u64,
    uid: u32,
    gid: u32,
    pid: u32,
    pad: u32,
};
pub const out_head = 16;
pub const root = 1;

const helpers = [_][:0]const u8{ "fusermount3", "fusermount" };

fn start(args: []const ?[*:0]const u8, env: [*:null]const ?[*:0]const u8) !posix.pid_t {
    const pid = try posix.fork();
    if (pid != 0) return pid;
    for (helpers) |h| {
        var argv: [8:null]?[*:0]const u8 = @splat(null);
        argv[0] = h;
        @memcpy(argv[1..][0..args.len], args);
        posix.execvpeZ(h, &argv, env) catch {};
    }
    posix.exit(127);
}

pub const Problem = error{ NoHelper, Refused };

pub fn mount(a: std.mem.Allocator, folder: [:0]const u8, options: [:0]const u8) !posix.fd_t {
    var pair: [2]i32 = undefined;
    if (linux.E.init(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM, 0, &pair)) != .SUCCESS) return error.Refused;
    defer posix.close(pair[0]);
    _ = try posix.fcntl(pair[0], posix.F.SETFD, posix.FD_CLOEXEC);
    var map = try std.process.getEnvMap(a);
    defer map.deinit();
    var number: [12]u8 = undefined;
    try map.put("_FUSE_COMMFD", try std.fmt.bufPrint(&number, "{d}", .{pair[1]}));
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const env = try std.process.createEnvironFromMap(arena.allocator(), &map, .{});
    const pid = try start(&.{ "-o", options, "--", folder }, env);
    posix.close(pair[1]);
    const fd = take(pair[0]);
    const status = posix.waitpid(pid, 0).status;
    if (posix.W.IFEXITED(status) and posix.W.EXITSTATUS(status) == 127) return error.NoHelper;
    return fd orelse error.Refused;
}

// The open /dev/fuse, passed through the socket
fn take(s: i32) ?posix.fd_t {
    var byte: [1]u8 = undefined;
    var part = [1]posix.iovec{.{ .base = &byte, .len = 1 }};
    const Control = extern struct { len: usize, level: i32, kind: i32, fd: i32, pad: i32 };
    var c: Control = undefined;
    var m: linux.msghdr = .{ .name = null, .namelen = 0, .iov = &part, .iovlen = 1, .control = &c, .controllen = @sizeOf(Control), .flags = 0 };
    while (true) {
        const rc = linux.recvmsg(s, &m, linux.MSG.CMSG_CLOEXEC);
        switch (linux.E.init(rc)) {
            .INTR => continue,
            .SUCCESS => {},
            else => return null,
        }
        if (rc == 0 or m.controllen < 20 or c.level != linux.SOL.SOCKET or c.kind != 1) return null;
        return c.fd;
    }
}

pub fn unmount(folder: [:0]const u8) !posix.pid_t {
    return start(&.{ "-u", "--", folder }, @ptrCast(std.os.environ.ptr));
}
