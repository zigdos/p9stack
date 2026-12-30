const events = @import("events.zig");
const impl = switch (@import("builtin").os.tag) {
    .windows => @import("win.zig"),
    .macos => @import("cocoa.zig"),
    else => @import("x11.zig"),
};

pub const Client = impl.Client;
pub const Error = events.Error;
pub const Flag = events.Flag;
pub const EventKind = events.EventKind;
pub const Event = events.Event;
pub const Window = events.Window;
pub const Drop = events.Drop;
pub const Reply = events.Info;
