// p9client [9p://HOST[:PORT]/SHARE/FOLDER]: the folders of 9P
// servers in a window
const std = @import("std");
const remote = @import("remote/app.zig");
const version = @import("build_options").version;

pub const link = @import("p9client/link.zig");

const usage =
    \\p9client [9p://HOST[:PORT]/SHARE/FOLDER]
    \\The folders of 9P servers in a window.
    \\
    \\  -h, --help
    \\      --version
    \\
;

pub fn main() u8 {
    const args = std.process.argsAlloc(std.heap.c_allocator) catch return 1;
    const address = if (args.len > 1) args[1] else "";
    if (is(address, "-h", "--help")) return say(usage);
    if (is(address, "--version", "--version")) return say("p9client " ++ version ++ "\n");
    if (args.len > 2 or std.mem.startsWith(u8, address, "-")) {
        std.debug.print(usage, .{});
        return 2;
    }
    remote.run(address) catch |err| {
        std.debug.print("p9client: {s}\n", .{if (err == error.NoServer) "no display" else @errorName(err)});
        return 1;
    };
    return 0;
}

fn is(text: []const u8, short: []const u8, long: []const u8) bool {
    return std.mem.eql(u8, text, short) or std.mem.eql(u8, text, long);
}

fn say(text: []const u8) u8 {
    std.io.getStdOut().writeAll(text) catch return 1;
    return 0;
}
