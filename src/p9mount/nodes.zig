// The files the kernel knows, by the paths they have now
const std = @import("std");

pub const Node = struct {
    path: []u8 = &.{}, // under the mounted folder: "" or "/a/b"
    lookups: u64 = 0, // 0: free
    generation: u64 = 0,
    gone: bool = false, // deleted, or replaced by another
};

pub const Nodes = struct {
    a: std.mem.Allocator,
    list: std.ArrayListUnmanaged(Node) = .empty,
    free: std.ArrayListUnmanaged(u32) = .empty,
    by_path: std.StringHashMapUnmanaged(u32) = .empty,

    pub fn init(a: std.mem.Allocator) !Nodes {
        var n: Nodes = .{ .a = a };
        _ = try n.look("");
        return n;
    }

    // Ids begin at 1, the mounted folder's
    pub fn at(n: *Nodes, id: u64) ?*Node {
        if (id == 0 or id > n.list.items.len) return null;
        const x = &n.list.items[@intCast(id - 1)];
        return if (x.lookups == 0) null else x;
    }

    pub fn path(n: *Nodes, id: u64) error{Gone}![]const u8 {
        const x = n.at(id) orelse return error.Gone;
        return if (x.gone) error.Gone else x.path;
    }

    // One more look the kernel will forget
    pub fn look(n: *Nodes, p: []const u8) error{OutOfMemory}!u64 {
        if (n.by_path.get(p)) |i| {
            n.list.items[i].lookups += 1;
            return i + 1;
        }
        try n.by_path.ensureUnusedCapacity(n.a, 1);
        const own = try n.a.dupe(u8, p);
        errdefer n.a.free(own);
        const i = n.free.pop() orelse blk: {
            try n.list.append(n.a, .{});
            errdefer _ = n.list.pop();
            try n.free.ensureTotalCapacity(n.a, n.list.items.len);
            break :blk @as(u32, @intCast(n.list.items.len - 1));
        };
        const x = &n.list.items[i];
        x.* = .{ .path = own, .lookups = 1, .generation = x.generation + 1 };
        n.by_path.putAssumeCapacity(own, i);
        return i + 1;
    }

    pub fn forget(n: *Nodes, id: u64, count: u64) void {
        if (id == 1) return;
        const x = n.at(id) orelse return;
        x.lookups -|= count;
        if (x.lookups > 0) return;
        if (!x.gone) _ = n.by_path.remove(x.path);
        n.a.free(x.path);
        x.path = &.{};
        n.free.appendAssumeCapacity(@intCast(id - 1));
    }

    pub fn delete(n: *Nodes, p: []const u8) void {
        const x = n.by_path.fetchRemove(p) orelse return;
        n.list.items[x.value].gone = true;
    }

    // With everything in it
    pub fn rename(n: *Nodes, from: []const u8, to: []const u8) error{OutOfMemory}!void {
        if (std.mem.eql(u8, from, to)) return;
        n.delete(to);
        for (n.list.items, 0..) |*x, i| {
            if (x.lookups == 0 or x.gone or !std.mem.startsWith(u8, x.path, from)) continue;
            const rest = x.path[from.len..];
            if (rest.len > 0 and rest[0] != '/') continue;
            const new = try std.mem.concat(n.a, u8, &.{ to, rest });
            n.delete(new);
            _ = n.by_path.remove(x.path);
            n.a.free(x.path);
            x.path = new;
            try n.by_path.put(n.a, new, @intCast(i));
        }
    }
};

test Nodes {
    const t = std.testing;
    var n = try Nodes.init(t.allocator);
    defer {
        for (n.list.items) |x| t.allocator.free(x.path);
        n.list.deinit(n.a);
        n.free.deinit(n.a);
        n.by_path.deinit(n.a);
    }
    const d = try n.look("/d");
    const f = try n.look("/d/f");
    const other = try n.look("/dx");
    const old = try n.look("/e/f");
    try t.expectEqual(f, try n.look("/d/f"));
    try n.rename("/d", "/e");
    try t.expectEqualStrings("/e/f", try n.path(f));
    try t.expectEqualStrings("/dx", try n.path(other));
    try t.expectError(error.Gone, n.path(old));
    n.delete("/e/f");
    try t.expect(try n.look("/e/f") != f);
    n.forget(f, 2);
    try t.expect(n.at(f) == null);
    n.forget(d, 1);
    n.forget(old, 1);
    try t.expectEqual(1, n.at(try n.look("/new")).?.lookups);
}
