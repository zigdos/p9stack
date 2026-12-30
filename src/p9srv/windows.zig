// Windows 10 and later. The native calls open names relative to
// the handle of their folder, take any length of path, and don't
// follow links (OBJ_DONT_REPARSE).
const std = @import("std");
const files = @import("files.zig");
const w = std.os.windows;
const nt = w.ntdll;

const Error = files.Error;
const Attr = files.Attr;
const HANDLE = w.HANDLE;
const Status = w.NTSTATUS;

pub fn become(_: files.Owner) Error!void {}

extern "ntdll" fn NtQueryInformationFile(h: HANDLE, io: *w.IO_STATUS_BLOCK, out: *anyopaque, len: u32, class: u32) callconv(.winapi) Status;
extern "ntdll" fn NtSetInformationFile(h: HANDLE, io: *w.IO_STATUS_BLOCK, in: *const anyopaque, len: u32, class: u32) callconv(.winapi) Status;
extern "ntdll" fn NtQueryDirectoryFile(h: HANDLE, event: ?HANDLE, apc: ?*anyopaque, ctx: ?*anyopaque, io: *w.IO_STATUS_BLOCK, out: *anyopaque, len: u32, class: u32, one: u8, name: ?*anyopaque, restart: u8) callconv(.winapi) Status;
extern "ntdll" fn NtQueryVolumeInformationFile(h: HANDLE, io: *w.IO_STATUS_BLOCK, out: *anyopaque, len: u32, class: u32) callconv(.winapi) Status;
extern "ntdll" fn NtReadFile(h: HANDLE, event: ?HANDLE, apc: ?*anyopaque, ctx: ?*anyopaque, io: *w.IO_STATUS_BLOCK, buf: [*]u8, len: u32, at: ?*const i64, key: ?*u32) callconv(.winapi) Status;
extern "ntdll" fn NtWriteFile(h: HANDLE, event: ?HANDLE, apc: ?*anyopaque, ctx: ?*anyopaque, io: *w.IO_STATUS_BLOCK, buf: [*]const u8, len: u32, at: ?*const i64, key: ?*u32) callconv(.winapi) Status;
extern "ntdll" fn NtFlushBuffersFile(h: HANDLE, io: *w.IO_STATUS_BLOCK) callconv(.winapi) Status;

fn failure(s: Status) Error {
    return switch (@intFromEnum(s)) {
        0xC0000034, 0xC000000F => error.NotFound, // OBJECT_NAME_NOT_FOUND, NO_SUCH_FILE
        0xC000003A => error.NoParent, // OBJECT_PATH_NOT_FOUND
        0xC0000035 => error.Exists, // OBJECT_NAME_COLLISION
        0xC0000022, 0xC0000061 => error.Denied, // ACCESS_DENIED, PRIVILEGE_NOT_HELD
        0xC0000121 => error.Denied, // CANNOT_DELETE
        0xC0000043, 0xC0000056 => error.Busy, // SHARING_VIOLATION, DELETE_PENDING
        0xC0000054 => error.Busy, // FILE_LOCK_CONFLICT
        0xC000007F, 0xC0000044 => error.Full, // DISK_FULL, QUOTA_EXCEEDED
        0xC00000A2 => error.ReadOnly, // MEDIA_WRITE_PROTECTED
        0xC0000103 => error.NotDir, // NOT_A_DIRECTORY
        0xC00000BA => error.IsDir, // FILE_IS_A_DIRECTORY
        0xC0000101 => error.NotEmpty, // DIRECTORY_NOT_EMPTY
        0xC0000033, 0xC000000D, 0xC0000039 => error.Invalid, // names, INVALID_PARAMETER
        0xC0000106 => error.NameTooLong,
        0xC00000D4 => error.OtherDisk, // NOT_SAME_DEVICE
        0xC000050B => error.IsLink, // REPARSE_POINT_ENCOUNTERED
        0xC00000BB, 0xC0000010, 0xC0000003 => error.NotSupported, // and INVALID_DEVICE_REQUEST, INVALID_INFO_CLASS
        0xC0000017, 0xC000009A => error.OutOfMemory,
        0xC000011F => error.TooManyOpen,
        else => error.Io,
    };
}

fn check(s: Status) Error!void {
    if (@intFromEnum(s) >= 0x8000_0000) return failure(s);
}

const read_attributes = 0x80;
const write_attributes = 0x100;
const synchronize = 0x0010_0000;
const delete_access = 0x0001_0000;
const list_folder = 0x1;
const traverse = 0x20;

// Dispositions and options of NtCreateFile
const open_existing = 1;
const create_new = 2;
const open_or_create = 3;
const overwrite = 4;
const overwrite_or_create = 5;
const only_folder = 0x1;
const not_folder = 0x40;
const waits = 0x20; // FILE_SYNCHRONOUS_IO_NONALERT
const link_itself = 0x0020_0000;
const for_backup = 0x4000;

const most_path = 32000; // UTF-16 units

fn openPath(root: HANDLE, path: []const u8, access: u32, disposition: u32, options: u32, attributes: u32) Error!HANDLE {
    var wide: [1024]u16 = undefined;
    var heap: ?[]u16 = null;
    defer if (heap) |h| std.heap.page_allocator.free(h);
    const buf: []u16 = if (path.len <= wide.len) &wide else blk: {
        if (path.len > most_path) return error.NameTooLong;
        heap = try std.heap.page_allocator.alloc(u16, path.len);
        break :blk heap.?;
    };
    const n = std.unicode.wtf8ToWtf16Le(buf, path) catch return error.Invalid;
    for (buf[0..n]) |*c| {
        if (c.* == '/') c.* = '\\';
    }
    var name: w.UNICODE_STRING = .{ .Length = @intCast(n * 2), .MaximumLength = @intCast(n * 2), .Buffer = buf.ptr };
    var about: w.OBJECT_ATTRIBUTES = .{
        .Length = @sizeOf(w.OBJECT_ATTRIBUTES),
        .RootDirectory = root,
        .ObjectName = &name,
        .Attributes = 0x40 | 0x1000, // case ignored, OBJ_DONT_REPARSE
        .SecurityDescriptor = null,
        .SecurityQualityOfService = null,
    };
    var h: HANDLE = undefined;
    var io: w.IO_STATUS_BLOCK = undefined;
    try check(nt.NtCreateFile(&h, access | synchronize | read_attributes, &about, &io, null, attributes, 7, disposition, options | waits | link_itself | for_backup, null, 0));
    return h;
}

fn folderOf(root: HANDLE, path: []const u8) Error!HANDLE {
    const h = openPath(root, path, traverse, open_existing, only_folder, 0) catch |err| return switch (err) {
        error.NotFound, error.NotDir, error.IsLink => error.NoParent,
        else => err,
    };
    errdefer w.CloseHandle(h);
    // The link itself was opened, not its target:
    return if ((try attrOfHandle(h)).kind == .dir) h else error.NoParent;
}

fn query(h: HANDLE, comptime T: type, class: u32) Error!T {
    var out: T = undefined;
    var io: w.IO_STATUS_BLOCK = undefined;
    try check(NtQueryInformationFile(h, &io, &out, @sizeOf(T), class));
    return out;
}

fn set(h: HANDLE, comptime T: type, value: T, class: u32) Error!void {
    var io: w.IO_STATUS_BLOCK = undefined;
    return check(NtSetInformationFile(h, &io, &value, @sizeOf(T), class));
}

// 100 ns units since 1601
const epoch = 11_644_473_600;

fn timeOf(t: i64) files.Time {
    const s = @divFloor(t, 10_000_000);
    return .{ .sec = s - epoch, .nsec = @intCast((t - s * 10_000_000) * 100) };
}

fn ticks(c: ?files.Change.When) i64 {
    const v = c orelse return 0; // unchanged
    const t: i128 = switch (v) {
        .now => std.time.nanoTimestamp(),
        .at => |x| @as(i128, x.sec) * 1_000_000_000 + x.nsec,
    };
    return std.math.lossyCast(i64, @max(1, @divFloor(t, 100) + epoch * 10_000_000));
}

const Times = struct { created: i64, accessed: i64, written: i64, changed: i64 };

const is_read_only = 0x1;
const is_folder = 0x10;
const is_reparse = 0x400;

fn attrOf(attributes: u32, tag: u32, id: u64, links: u64, size: i64, stored: i64, t: Times) Attr {
    // Symbolic links and junctions; other reparse points (OneDrive,
    // compression) are plain files:
    const kind: files.Kind = if (attributes & is_reparse != 0 and (tag == 0xA000000C or tag == 0xA0000003)) .link else if (attributes & is_folder != 0) .dir else .file;
    const bits: u32 = if (attributes & is_read_only != 0 and kind == .file) 0o444 else 0o644;
    return .{
        .kind = kind,
        .id = id,
        .mode = switch (kind) {
            .dir => 0o040755,
            .link => 0o120777,
            else => 0o100000 | bits,
        },
        .links = links,
        .size = if (kind == .file) @intCast(@max(size, 0)) else 0,
        .blocks = @as(u64, @intCast(@max(stored, 0))) / 512,
        .created = timeOf(t.created),
        .accessed = timeOf(t.accessed),
        .modified = timeOf(t.written),
        .changed = timeOf(t.changed),
    };
}

fn attrOfHandle(h: HANDLE) Error!Attr {
    const n = try query(h, extern struct { created: i64, accessed: i64, written: i64, changed: i64, stored: i64, size: i64, attributes: u32 }, 34);
    const id = try query(h, i64, 6);
    const s = try query(h, extern struct { stored: i64, size: i64, links: u32, deleted: u8, folder: u8 }, 5);
    const tag: u32 = if (n.attributes & is_reparse != 0) (try query(h, [2]u32, 35))[1] else 0;
    return attrOf(n.attributes, tag, @bitCast(id), s.links, n.size, n.stored, .{ .created = n.created, .accessed = n.accessed, .written = n.written, .changed = n.changed });
}

fn changeHandle(h: HANDLE, c: files.Change) Error!void {
    if (c.size) |s| try set(h, i64, std.math.cast(i64, s) orelse return error.TooBig, 20);
    if (c.mode == null and c.accessed == null and c.modified == null) return;
    const Basic = extern struct { created: i64 = 0, accessed: i64 = 0, written: i64 = 0, changed: i64 = 0, attributes: u32 = 0 };
    var b: Basic = .{ .accessed = ticks(c.accessed), .written = ticks(c.modified) };
    if (c.mode) |m| {
        const now = (try query(h, Basic, 4)).attributes;
        if (now & is_folder == 0) {
            const to = if (m & 0o222 == 0) now | is_read_only else now & ~@as(u32, is_read_only);
            b.attributes = if (to & ~@as(u32, 0x80) == 0) 0x80 else to; // NORMAL: none
        }
    }
    try set(h, Basic, b, 4);
}

// What Windows programs can open too: no streams, wildcards,
// devices, or names they would shorten
pub fn validName(name: []const u8) bool {
    for (name) |c| {
        if (c < 32 or std.mem.indexOfScalar(u8, "<>:\"\\|?*", c) != null) return false;
    }
    if (name[name.len - 1] == '.' or name[name.len - 1] == ' ') return false;
    const base = std.mem.trimRight(u8, name[0 .. std.mem.indexOfScalar(u8, name, '.') orelse name.len], " ");
    for ([_][]const u8{ "CON", "PRN", "AUX", "NUL" }) |d| {
        if (std.ascii.eqlIgnoreCase(base, d)) return false;
    }
    const port = base.len == 4 and (std.ascii.eqlIgnoreCase(base[0..3], "COM") or std.ascii.eqlIgnoreCase(base[0..3], "LPT"));
    return !(port and base[3] >= '1' and base[3] <= '9');
}

pub const File = struct {
    h: HANDLE,
    append: bool = false,

    pub fn close(f: File) void {
        w.CloseHandle(f.h);
    }

    pub fn read(f: File, buf: []u8, at: u64) Error!usize {
        var got: usize = 0;
        while (got < buf.len) {
            var io: w.IO_STATUS_BLOCK = undefined;
            const pos: i64 = @intCast(at + got);
            const s = NtReadFile(f.h, null, null, null, &io, buf[got..].ptr, @intCast(buf.len - got), &pos, null);
            if (@intFromEnum(s) == 0xC0000011) break; // END_OF_FILE
            check(s) catch |err| return if (got > 0) got else err;
            if (io.Information == 0) break;
            got += io.Information;
        }
        return got;
    }

    pub fn write(f: File, data: []const u8, at: u64) Error!usize {
        var done: usize = 0;
        while (done < data.len) {
            var io: w.IO_STATUS_BLOCK = undefined;
            // FILE_WRITE_TO_END_OF_FILE:
            const pos: i64 = if (f.append) @bitCast(@as(u64, 0xFFFFFFFF_FFFFFFFF)) else @intCast(at + done);
            check(NtWriteFile(f.h, null, null, null, &io, data[done..].ptr, @intCast(data.len - done), &pos, null)) catch |err| return if (done > 0) done else err;
            if (io.Information == 0) break;
            done += io.Information;
        }
        return done;
    }

    pub fn sync(f: File) Error!void {
        var io: w.IO_STATUS_BLOCK = undefined;
        check(NtFlushBuffersFile(f.h, &io)) catch |err| {
            if (err != error.Denied) return err;
        };
    }

    pub fn attr(f: File) Error!Attr {
        return attrOfHandle(f.h);
    }

    pub fn change(f: File, c: files.Change) Error!void {
        return changeHandle(f.h, c);
    }
};

// The names of a folder when it was opened, with attributes
pub const List = struct {
    names: std.ArrayListUnmanaged(u8) = .{},
    items: std.ArrayListUnmanaged(Item) = .{},

    const Item = struct { start: u32, len: u32, attr: Attr };

    pub fn close(l: *List, a: std.mem.Allocator) void {
        l.names.deinit(a);
        l.items.deinit(a);
    }

    pub fn count(l: *const List) usize {
        return l.items.items.len;
    }

    pub fn name(l: *const List, i: usize) []const u8 {
        const x = l.items.items[i];
        return l.names.items[x.start..][0..x.len];
    }

    pub fn attr(l: *const List, i: usize) Error!Attr {
        return l.items.items[i].attr;
    }

    // An entry of FileIdBothDirectoryInformation, up to its name
    fn add(l: *List, a: std.mem.Allocator, wide: []align(1) const u16, e: []const u8) Error!void {
        if (wide.len > 260) return;
        var units: [260]u16 = undefined;
        @memcpy(units[0..wide.len], wide);
        var buf: [260 * 3]u8 = undefined;
        const n = std.unicode.wtf16LeToWtf8(&buf, units[0..wide.len]);
        const text = buf[0..n];
        if (n > 255 or std.mem.eql(u8, text, ".") or std.mem.eql(u8, text, "..")) return;
        if (l.names.items.len + n > most_names) return error.OutOfMemory;
        const get = struct {
            fn of(comptime T: type, x: []const u8, at: usize) T {
                return std.mem.readInt(T, x[at..][0..@sizeOf(T)], .little);
            }
        }.of;
        const t: Times = .{ .created = get(i64, e, 8), .accessed = get(i64, e, 16), .written = get(i64, e, 24), .changed = get(i64, e, 32) };
        // The tag of a reparse point is in the place of EaSize:
        const x = attrOf(get(u32, e, 56), get(u32, e, 64), get(u64, e, 96), 1, get(i64, e, 40), get(i64, e, 48), t);
        try l.items.append(a, .{ .start = @intCast(l.names.items.len), .len = @intCast(n), .attr = x });
        try l.names.appendSlice(a, text);
    }
};

const most_names = 256 << 20; // bytes of a list

pub const Root = struct {
    h: HANDLE,

    pub fn open(path: []const u8) !Root {
        const d = try std.fs.cwd().openDir(path, .{ .iterate = true });
        return .{ .h = d.fd };
    }

    pub fn attr(r: Root, path: []const u8) Error!Attr {
        if (path.len == 0) return attrOfHandle(r.h);
        const h = openPath(r.h, path, 0, open_existing, 0, 0) catch |err| return if (err == error.IsLink) error.NoParent else err;
        defer w.CloseHandle(h);
        return attrOfHandle(h);
    }

    pub fn openFile(r: Root, path: []const u8, how: files.How) Error!File {
        if (path.len == 0) return error.IsDir;
        const access: u32 = (if (how.read) @as(u32, 0x1) else 0) | if (how.write) @as(u32, 0x2 | 0x4 | write_attributes) else 0;
        // Not emptied yet, as it may be a link:
        const disposition: u32 = if (!how.create) open_existing else if (how.exclusive) create_new else open_or_create;
        const h = try openPath(r.h, path, access, disposition, not_folder, if (how.mode & 0o222 == 0) is_read_only else 0x80);
        errdefer w.CloseHandle(h);
        if ((try attrOfHandle(h)).kind != .file) return error.IsLink;
        if (how.truncate) try set(h, i64, 0, 20);
        return .{ .h = h, .append = how.append };
    }

    pub fn list(r: Root, a: std.mem.Allocator, path: []const u8) Error!List {
        const h = try openPath(r.h, path, list_folder, open_existing, only_folder, 0);
        defer w.CloseHandle(h);
        if (path.len > 0 and (try attrOfHandle(h)).kind != .dir) return error.NotDir;
        const buf = try a.alignedAlloc(u8, 8, 64 << 10);
        defer a.free(buf);
        var l: List = .{};
        errdefer l.close(a);
        while (true) {
            var io: w.IO_STATUS_BLOCK = undefined;
            // FileIdBothDirectoryInformation:
            const s = NtQueryDirectoryFile(h, null, null, null, &io, buf.ptr, @intCast(buf.len), 37, 0, null, 0);
            if (@intFromEnum(s) == 0x80000006 or @intFromEnum(s) == 0xC000000F) return l; // NO_MORE_FILES
            try check(s);
            if (io.Information == 0) return l;
            var at: usize = 0;
            while (true) {
                const e = buf[at..];
                const wide = std.mem.bytesAsSlice(u16, e[104..][0..std.mem.readInt(u32, e[60..64], .little)]);
                try l.add(a, wide, e[0..104]);
                const next = std.mem.readInt(u32, e[0..4], .little);
                if (next == 0) break;
                at += next;
            }
        }
    }

    pub fn makeDir(r: Root, path: []const u8, _: u32) Error!void {
        if (path.len == 0) return error.Exists;
        w.CloseHandle(try openPath(r.h, path, list_folder, create_new, only_folder, 0x80));
    }

    pub fn remove(r: Root, path: []const u8, dir: bool) Error!void {
        if (path.len == 0) return error.Busy;
        const h = try openPath(r.h, path, delete_access | write_attributes, open_existing, 0, 0);
        defer w.CloseHandle(h);
        const kind = (try attrOfHandle(h)).kind;
        if (dir and kind != .dir) return error.NotDir;
        if (!dir and kind == .dir) return error.IsDir;
        // The name goes at once, even if the file is open:
        set(h, u32, 0x1 | 0x2 | 0x10, 64) catch |err| switch (err) {
            // Not on this file system (FAT):
            error.NotSupported, error.Invalid => {
                changeHandle(h, .{ .mode = 0o644 }) catch {};
                try set(h, u8, 1, 13);
            },
            else => return err,
        };
    }

    pub fn rename(r: Root, from: []const u8, to: []const u8) Error!void {
        if (from.len == 0 or to.len == 0) return error.Busy;
        const h = try openPath(r.h, from, delete_access, open_existing, 0, 0);
        defer w.CloseHandle(h);
        const p = files.split(to);
        const folder = if (p[0].len == 0) r.h else try folderOf(r.h, p[0]);
        defer if (p[0].len > 0) w.CloseHandle(folder);
        const Rename = extern struct { flags: u32, folder: HANDLE, bytes: u32, name: [256]u16 };
        var x: Rename = .{ .flags = 0x1 | 0x2 | 0x40, .folder = folder, .bytes = 0, .name = undefined };
        const n = std.unicode.wtf8ToWtf16Le(&x.name, p[1]) catch return error.Invalid;
        x.bytes = @intCast(n * 2);
        set(h, Rename, x, 65) catch |err| switch (err) {
            error.NotSupported, error.Invalid => {
                x.flags = 1;
                try set(h, Rename, x, 10);
            },
            else => return err,
        };
    }

    pub fn change(r: Root, path: []const u8, c: files.Change) Error!void {
        const access: u32 = write_attributes | if (c.size != null) @as(u32, 0x2) else 0;
        const h = try openPath(r.h, path, access, open_existing, 0, 0);
        defer w.CloseHandle(h);
        return changeHandle(h, c);
    }

    pub fn readLink(_: Root, _: []const u8, _: []u8) Error!usize {
        return error.NotSupported;
    }

    pub fn space(r: Root) Error!files.Space {
        var s: extern struct { total: i64, available: i64, free: i64, sectors: u32, bytes: u32 } = undefined;
        var io: w.IO_STATUS_BLOCK = undefined;
        try check(NtQueryVolumeInformationFile(r.h, &io, &s, @sizeOf(@TypeOf(s)), 7));
        return .{ .block = s.sectors * s.bytes, .blocks = @intCast(s.total), .free = @intCast(s.free), .available = @intCast(s.available) };
    }
};
