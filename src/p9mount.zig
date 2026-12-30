const std = @import("std");
const p9 = @import("p9client/client.zig");
const fuse = @import("p9mount/fuse.zig");
const serve = @import("p9mount/serve.zig");
const version = @import("build_options").version;
const posix = std.posix;
const linux = std.os.linux;

const usage =
    \\p9mount [OPTION...] 9p://HOST[:PORT][/NAME[/FOLDER]] FOLDER
    \\Mounts folders of a 9P server, without root.
    \\p9mount -u FOLDER
    \\Unmounts it.
    \\
    \\  -k, --key FILE     the key of the server
    \\  -r, --read-only
    \\  -f, --foreground   stays until it is unmounted
    \\  -h, --help
    \\      --version
    \\
;

const default_port = 5640;

fn fail(comptime format: []const u8, args: anytype) noreturn {
    std.debug.print("p9mount: " ++ format ++ "\n", args);
    std.process.exit(1);
}

fn is(x: []const u8, short: []const u8, long: []const u8) bool {
    return std.mem.eql(u8, x, long) or std.mem.eql(u8, x, short);
}

pub fn main() !void {
    const a = std.heap.smp_allocator;
    const args = try std.process.argsAlloc(a);
    var names: [2][]const u8 = undefined;
    var count: usize = 0;
    var key: []const u8 = "";
    var read_only = false;
    var foreground = false;
    var unmount = false;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const x = args[i];
        if (is(x, "-h", "--help")) return std.io.getStdOut().writeAll(usage);
        if (is(x, "--version", "--version")) return std.io.getStdOut().writeAll("p9mount " ++ version ++ "\n");
        if (is(x, "-r", "--read-only")) {
            read_only = true;
        } else if (is(x, "-f", "--foreground")) {
            foreground = true;
        } else if (is(x, "-u", "--unmount")) {
            unmount = true;
        } else if (is(x, "-k", "--key")) {
            i += 1;
            if (i == args.len) fail("{s} needs a file", .{x});
            const text = std.fs.cwd().readFileAlloc(a, args[i], 4096) catch |err| fail("{s}: {s}", .{ args[i], @errorName(err) });
            key = std.mem.trim(u8, text, " \t\r\n");
        } else if (x.len > 1 and x[0] == '-') {
            fail("unknown option {s} (-h: help)", .{x});
        } else {
            if (count == names.len) fail("too many names (-h: help)", .{});
            names[count] = x;
            count += 1;
        }
    }
    if (count != @as(usize, if (unmount) 1 else 2)) {
        std.debug.print(usage, .{});
        std.process.exit(2);
    }
    if (unmount) {
        const status = posix.waitpid(try fuse.unmount(try a.dupeZ(u8, names[0])), 0).status;
        std.process.exit(if (posix.W.IFEXITED(status)) posix.W.EXITSTATUS(status) else 1);
    }

    var target = parse(a, names[0]) orelse fail("not an address: {s}", .{names[0]});
    target.key = key;
    const full = std.fs.cwd().realpathAlloc(a, names[1]) catch |err| fail("{s}: {s}", .{ names[1], switch (err) {
        error.FileNotFound => "no such folder",
        else => @errorName(err),
    } });
    const folder = try a.dupeZ(u8, full);
    const c = p9.Client.open(a, target.host, target.port, key) catch |err| fail("{s}: {s}", .{ target.host, p9.errorText(err) });
    if (target.folder.len > 0) {
        const x = c.stat(target.folder) catch |err| fail("{s}: {s}", .{ target.folder, p9.errorText(err) });
        if (x.mode.? & 0o170000 != 0o040000) fail("{s}: not a folder", .{target.folder});
        const name = target.folder[1 .. std.mem.indexOfScalarPos(u8, target.folder, 1, '/') orelse target.folder.len];
        for (c.shares.items) |*s| if (std.mem.eql(u8, s.name(), name) and !s.writable) {
            read_only = true;
        };
    }

    const source = try a.dupe(u8, names[0]);
    // Options end at commas:
    std.mem.replaceScalar(u8, source, ',', '_');
    std.mem.replaceScalar(u8, source, '\\', '_');
    const options = try std.fmt.allocPrintZ(a, "fsname={s},subtype=p9mount{s}", .{ source, if (read_only) ",ro" else "" });
    const fd = fuse.mount(a, folder, options) catch |err| switch (err) {
        error.NoHelper => fail("it needs fusermount3 (the package fuse3)", .{}),
        else => fail("{s} is not mounted", .{names[1]}),
    };
    if (!foreground) {
        if (try posix.fork() != 0) std.process.exit(0);
        _ = linux.setsid();
        posix.chdir("/") catch {};
        const none = try posix.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
        for (0..3) |n| try posix.dup2(none, @intCast(n));
        if (none > 2) posix.close(none);
    }
    var mask = posix.empty_sigset;
    for ([_]u6{ linux.SIG.INT, linux.SIG.TERM, linux.SIG.HUP, linux.SIG.CHLD }) |s| linux.sigaddset(&mask, s);
    posix.sigprocmask(linux.SIG.BLOCK, &mask, null);
    const signals = try posix.signalfd(-1, &mask, linux.SFD.CLOEXEC);
    const m = try a.create(serve.Mount);
    m.* = try serve.Mount.init(a, fd, target, c);
    try m.run(signals, folder);
}

fn parse(a: std.mem.Allocator, text: []const u8) ?serve.Target {
    const scheme = "9p://";
    if (!std.ascii.startsWithIgnoreCase(text, scheme)) return null;
    const rest = text[scheme.len..];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    var host = rest[0..slash];
    var port: u16 = default_port;
    const bracket = std.mem.lastIndexOfScalar(u8, host, ']') orelse 0;
    if (std.mem.indexOfScalarPos(u8, host, bracket, ':')) |k| {
        port = std.fmt.parseInt(u16, host[k + 1 ..], 10) catch return null;
        host = host[0..k];
    }
    host = std.mem.trim(u8, host, "[]");
    if (host.len == 0) return null;
    var folder: std.ArrayListUnmanaged(u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, rest[slash..], '/');
    while (it.next()) |x| {
        if (std.mem.eql(u8, x, ".") or std.mem.eql(u8, x, "..")) return null;
        folder.append(a, '/') catch return null;
        folder.appendSlice(a, x) catch return null;
    }
    return .{ .host = host, .port = port, .folder = folder.items };
}
