// Drags of files to other programs on macOS: promises, kept when
// the files are there
const std = @import("std");
const zdos = @import("zdos.zig");
const events = @import("events.zig");
const cocoa = @import("cocoa.zig");
const Client = cocoa.Client;
const send = cocoa.send;
const string = cocoa.string;
const utf8 = cocoa.utf8;
const class = cocoa.class;
const P = cocoa.P;
const Point = cocoa.Point;
const Box = cocoa.Box;
const K = events.EventKind;

const copy: usize = 1;

pub var active = false;
pub var over_own = false;
var window: u32 = 0;
var number: u32 = 0;
var ended: ?usize = null;
var queue: P = null;
// The last drag whose files are there, or never will be:
var settled: std.atomic.Value(u32) = .init(0);
var failed: std.atomic.Value(u32) = .init(0);

pub const Method = struct { [*:0]const u8, *const anyopaque, [*:0]const u8 };
pub const of_view = [_]Method{
    .{ "draggingSession:sourceOperationMaskForDraggingContext:", &mask, "Q@:@q" },
    .{ "draggingSession:endedAtPoint:operation:", &end, "v@:@{CGPoint=dd}Q" },
};
pub const of_delegate = [_]Method{
    .{ "filePromiseProvider:fileNameForType:", &fileName, "@@:@@" },
    .{ "filePromiseProvider:writePromiseToURL:completionHandler:", &write, "v@:@@@?" },
    .{ "operationQueueForFilePromiseProvider:", &queueOf, "@@:@" },
};

pub fn types() P {
    const list = send(P, class("NSMutableArray"), "arrayWithObject:", .{string("NSFilenamesPboardType")});
    send(void, list, "addObjectsFromArray:", .{send(P, class("NSFilePromiseReceiver"), "readableDraggedTypes", .{})});
    return list;
}

pub fn start(c: *Client, id: u32, view: P, delegate: P, paths: []const u8) error{BadRequest}!void {
    if (active) return error.BadRequest;
    const event = send(P, c.app, "currentEvent", .{}) orelse return error.BadRequest;
    if (queue == null) queue = send(P, send(P, class("NSOperationQueue"), "alloc", .{}), "init", .{});
    number += 1;
    const items = send(P, class("NSMutableArray"), "array", .{});
    const at = send(Point, view, "convertPoint:fromView:", .{ send(Point, event, "locationInWindow", .{}), @as(P, null) });
    const icon = send(P, class("NSImage"), "imageNamed:", .{string("NSMultipleDocuments")});
    var it = std.mem.tokenizeScalar(u8, paths, '\n');
    while (it.next()) |path| {
        var buf: [1100]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d} {s}", .{ number, path }) catch continue;
        const promise = send(P, send(P, class("NSFilePromiseProvider"), "alloc", .{}), "initWithFileType:delegate:", .{ string("public.item"), delegate });
        send(void, promise, "setUserInfo:", .{string(text)});
        const item = send(P, send(P, class("NSDraggingItem"), "alloc", .{}), "initWithPasteboardWriter:", .{promise});
        send(void, item, "setDraggingFrame:contents:", .{ Box{ .x = at.x - 16, .y = at.y - 16, .w = 32, .h = 32 }, icon });
        send(void, items, "addObject:", .{item});
        send(void, item, "release", .{});
        send(void, promise, "release", .{});
    }
    if (send(usize, items, "count", .{}) == 0) return error.BadRequest;
    active = true;
    over_own = false;
    window = id;
    ended = null;
    c.timed(true);
    _ = send(P, view, "beginDraggingSessionWithItems:event:source:", .{ items, event, view });
}

pub fn ready(c: *Client, ok: bool) void {
    if (!ok) failed.store(number, .release);
    settled.store(number, .release);
    if (ended) |operation| over(c, if (ok) operation else 0);
}

fn over(c: *Client, operation: usize) void {
    ended = null;
    active = false;
    const effect: u32 = if (operation == 0) 0 else if (over_own) events.Drop.move else events.Drop.copy;
    c.tell(window, K.drag_end, 0, 0, effect);
}

fn mask(_: P, _: P, _: P, _: isize) callconv(.c) usize {
    return copy;
}

fn end(_: P, _: P, _: P, _: Point, operation: usize) callconv(.c) void {
    const c = cocoa.current();
    c.timed(false);
    c.release();
    const waits = operation != 0 and !over_own and settled.load(.acquire) != number;
    if (waits) ended = operation else over(c, operation);
}

// PROMISES

const Promise = struct { drag: u32, path: []const u8 };

fn promiseOf(provider: P) Promise {
    const text = utf8(send(P, provider, "userInfo", .{}));
    const space = std.mem.indexOfScalar(u8, text, ' ') orelse return .{ .drag = 0, .path = "" };
    return .{ .drag = std.fmt.parseInt(u32, text[0..space], 10) catch 0, .path = text[space + 1 ..] };
}

fn fileName(_: P, _: P, provider: P, _: P) callconv(.c) P {
    return string(std.fs.path.basename(promiseOf(provider).path));
}

fn queueOf(_: P, _: P, _: P) callconv(.c) P {
    return queue;
}

const Block = extern struct { isa: P, flags: i32, reserved: i32, call: *const fn (*Block, P) callconv(.c) void };

// On a thread of the queue
fn write(_: P, _: P, provider: P, url: P, done: *Block) callconv(.c) void {
    const p = promiseOf(provider);
    while (settled.load(.acquire) < p.drag) zdos.sleep(50);
    const to = utf8(send(P, url, "path", .{}));
    const ok = failed.load(.acquire) != p.drag and put(p.path, to);
    const canceled: isize = 3072;
    done.call(done, if (ok) null else send(P, class("NSError"), "errorWithDomain:code:userInfo:", .{ string("NSCocoaErrorDomain"), canceled, @as(P, null) }));
}

fn put(from: []const u8, to: []const u8) bool {
    if (std.fs.cwd().rename(from, to)) |_| return true else |_| {}
    var child = std.process.Child.init(&.{ "/bin/cp", "-Rp", from, to }, zdos.allocator);
    const end_ = child.spawnAndWait() catch return false;
    return end_ == .Exited and end_.Exited == 0;
}
