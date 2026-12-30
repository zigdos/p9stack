const std = @import("std");
const builtin = @import("builtin");

pub const Drive = struct {
    letter: u8 = 0,
    hidden: bool = false,
    ready: bool = true,

    pub fn label(_: *const Drive) []const u8 {
        return "";
    }
};

extern "kernel32" fn GetLogicalDrives() callconv(.winapi) u32;

pub fn driveAt(i: u32) ?Drive {
    if (builtin.os.tag != .windows or i > 25) return null;
    const there = GetLogicalDrives() >> @intCast(i) & 1 != 0;
    return .{ .letter = if (there) 'A' + @as(u8, @intCast(i)) else 0 };
}

pub fn taskId() u32 {
    return if (builtin.os.tag == .windows) std.os.windows.GetCurrentProcessId() else @intCast(std.c.getpid());
}

// THREADS

pub const Mutex = struct {
    m: *std.Thread.Mutex,

    pub fn create() error{OutOfMemory}!Mutex {
        const m = try std.heap.c_allocator.create(std.Thread.Mutex);
        m.* = .{};
        return .{ .m = m };
    }
    pub fn lock(x: Mutex) error{Never}!void {
        x.m.lock();
    }
    pub fn unlock(x: Mutex) error{Never}!void {
        x.m.unlock();
    }
};

pub const Semaphore = struct {
    s: *std.Thread.Semaphore,

    pub fn create(count: u32) error{OutOfMemory}!Semaphore {
        const s = try std.heap.c_allocator.create(std.Thread.Semaphore);
        s.* = .{ .permits = count };
        return .{ .s = s };
    }
    pub fn post(x: Semaphore) error{Never}!void {
        x.s.post();
    }
    // null: any time
    pub fn wait(x: Semaphore, ms: ?u32) error{Timeout}!void {
        if (ms) |v| return x.s.timedWait(@as(u64, v) * std.time.ns_per_ms);
        x.s.wait();
    }
};

pub fn threadCreate(f: *const fn (?*anyopaque) callconv(.c) usize, arg: ?*anyopaque, stack: usize, name: ?[]const u8) std.Thread.SpawnError!u32 {
    _ = name;
    const t = try std.Thread.spawn(.{ .stack_size = @max(stack, 4 << 20) }, call, .{ f, arg });
    t.detach();
    return 0;
}

fn call(f: *const fn (?*anyopaque) callconv(.c) usize, arg: ?*anyopaque) void {
    _ = f(arg);
}
