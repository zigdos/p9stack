const std = @import("std");
const builtin = @import("builtin");
const files = @import("p9srv/files.zig");
const session = @import("p9srv/session.zig");
const wire = @import("p9srv/wire.zig");
const system = @import("p9srv/system.zig");
const version = @import("build_options").version;

const usage =
    \\p9srv [OPTION...] [NAME=]FOLDER...
    \\Shares folders by the Plan 9 protocol (9P2000.L).
    \\
    \\  -w, --write            clients may write; else read only
    \\  -l, --listen ADDRESS   ADDRESS[:PORT], 127.0.0.1:5640 by default;
    \\                         0.0.0.0: every network of this computer
    \\  -k, --key FILE         a text the clients must know too
    \\      --no-key           lets any computer in
    \\  -q, --quiet            prints only errors
    \\  -h, --help
    \\      --version
    \\
;

const default_port = 5640;
const most_clients = 256;

var clients = std.atomic.Value(u32).init(0);

fn fail(comptime format: []const u8, args: anytype) noreturn {
    std.debug.print("p9srv: " ++ format ++ "\n", args);
    std.process.exit(1);
}

pub fn main() !void {
    const a = std.heap.smp_allocator;
    const args = try std.process.argsAlloc(a);
    var shares: std.ArrayListUnmanaged(session.Share) = .{};
    var options: session.Options = .{ .shares = &.{}, .key = null };
    var address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, default_port);
    var no_key = false;
    var write = false;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const x = args[i];
        if (is(x, "-w", "--write")) {
            write = true;
        } else if (is(x, "-q", "--quiet")) {
            system.quiet = true;
        } else if (is(x, "-h", "--help")) {
            return std.io.getStdOut().writeAll(usage);
        } else if (is(x, "", "--version")) {
            return std.io.getStdOut().writeAll("p9srv " ++ version ++ "\n");
        } else if (is(x, "", "--no-key")) {
            no_key = true;
        } else if (is(x, "-l", "--listen") or is(x, "-k", "--key")) {
            i += 1;
            if (i == args.len) fail("{s} needs a value", .{x});
            if (is(x, "-l", "--listen")) {
                address = parseAddress(args[i]) orelse fail("not an address: {s}", .{args[i]});
            } else options.key = readKey(a, args[i]);
        } else if (x.len > 1 and x[0] == '-') {
            fail("unknown option {s} (-h: help)", .{x});
        } else try addShare(a, &shares, x);
    }
    if (shares.items.len == 0) {
        std.debug.print("{s}", .{usage});
        std.process.exit(1);
    }
    for (shares.items) |*s| s.write = write;
    options.shares = shares.items;
    if (!isLocal(address) and options.key == null and !no_key) fail("other computers can reach {}: give a key (-k FILE) or --no-key", .{address});

    moreFiles();
    var server = address.listen(.{ .reuse_address = builtin.os.tag != .windows }) catch |err| fail("{}: {s}", .{ address, @errorName(err) });
    for (shares.items) |s| system.log("{s}", .{s.name});
    system.log("{s} on {}", .{ if (write) "writable" else "read only", server.listen_address });
    while (true) {
        // More clients wait to be accepted:
        while (clients.load(.monotonic) >= most_clients) std.time.sleep(20 * std.time.ns_per_ms);
        const c = server.accept() catch {
            std.time.sleep(50 * std.time.ns_per_ms);
            continue;
        };
        _ = clients.fetchAdd(1, .monotonic);
        const t = std.Thread.spawn(.{ .stack_size = 1 << 20 }, serve, .{ a, c.stream, &options }) catch {
            _ = clients.fetchSub(1, .monotonic);
            c.stream.close();
            continue;
        };
        t.detach();
    }
}

fn serve(a: std.mem.Allocator, stream: std.net.Stream, options: *const session.Options) void {
    defer _ = clients.fetchSub(1, .monotonic);
    defer stream.close();
    system.prepare(stream.handle);
    session.Session.run(a, stream.handle, options) catch {};
}

fn is(x: []const u8, short: []const u8, long: []const u8) bool {
    return std.mem.eql(u8, x, long) or short.len > 0 and std.mem.eql(u8, x, short);
}

fn addShare(a: std.mem.Allocator, shares: *std.ArrayListUnmanaged(session.Share), text: []const u8) !void {
    const eq = std.mem.indexOfScalar(u8, text, '=');
    // A folder may have '=' in its name:
    const named = eq != null and std.mem.indexOfAny(u8, text[0..eq.?], "/\\:") == null;
    const folder = if (named) text[eq.? + 1 ..] else text;
    const root = files.Root.open(folder) catch |err| fail("{s}: {s}", .{ folder, switch (err) {
        error.FileNotFound => "no such folder",
        error.NotDir => "not a folder",
        error.AccessDenied => "no access",
        else => @errorName(err),
    } });
    const name = if (named) text[0..eq.?] else blk: {
        const full = try std.fs.cwd().realpathAlloc(a, folder);
        const base = std.fs.path.basename(full);
        break :blk if (base.len > 0) base else if (full[0] == '/') "root" else full[0..1];
    };
    for (shares.items) |s| {
        if (std.ascii.eqlIgnoreCase(s.name, name)) fail("two folders are named {s}: NAME=FOLDER gives another", .{name});
    }
    try shares.append(a, .{ .name = name, .root = root, .write = false });
}

fn readKey(a: std.mem.Allocator, path: []const u8) []const u8 {
    const text = std.fs.cwd().readFileAlloc(a, path, 4096) catch |err| fail("{s}: {s}", .{ path, @errorName(err) });
    const key = std.mem.trim(u8, text, " \t\r\n");
    if (key.len < wire.least_key) fail("{s}: a key has at least 8 characters", .{path});
    return key;
}

fn parseAddress(text: []const u8) ?std.net.Address {
    if (std.net.Address.parseIp(text, default_port)) |x| return x else |_| {}
    const at = std.mem.lastIndexOfScalar(u8, text, ':') orelse return null;
    const port = std.fmt.parseInt(u16, text[at + 1 ..], 10) catch return null;
    return std.net.Address.parseIp(std.mem.trim(u8, text[0..at], "[]"), port) catch null;
}

fn isLocal(x: std.net.Address) bool {
    return switch (x.any.family) {
        std.posix.AF.INET => std.mem.asBytes(&x.in.sa.addr)[0] == 127,
        std.posix.AF.INET6 => std.mem.eql(u8, &x.in6.sa.addr, &([_]u8{0} ** 15 ++ .{1})),
        else => false,
    };
}

// As many open files as the system allows
fn moreFiles() void {
    if (builtin.os.tag == .windows) return;
    var x = std.posix.getrlimit(.NOFILE) catch return;
    x.cur = if (builtin.os.tag.isDarwin()) @min(x.max, 10240) else x.max;
    std.posix.setrlimit(.NOFILE, x) catch {};
}
