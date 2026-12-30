const std = @import("std");
const gdi = @import("gdi/gdi.zig");

pub const Error = error{ NoServer, NoSlot, BadWindow, OutOfMemory, BadRequest, ServerGone, NotFound };

pub const Flag = struct {
    pub const popup: u32 = 1;
    pub const fixed: u32 = 2;
    pub const bottom: u32 = 4;
    pub const top: u32 = 8;
    pub const hidden: u32 = 16;
    pub const no_minimize: u32 = 32;
    pub const no_maximize: u32 = 64;
};

pub const EventKind = struct {
    pub const mouse_move: u32 = 1;
    pub const button_down: u32 = 2;
    pub const button_up: u32 = 3;
    pub const wheel: u32 = 4;
    pub const key_down: u32 = 5;
    pub const key_up: u32 = 6;
    pub const char: u32 = 7;
    pub const size: u32 = 8;
    pub const close: u32 = 9;
    pub const activate: u32 = 10;
    pub const mouse_leave: u32 = 11;
    pub const settings: u32 = 13;
    pub const moved: u32 = 14;
    pub const drag_enter: u32 = 48;
    pub const drag_over: u32 = 49;
    pub const drag_leave: u32 = 50;
    pub const drag_drop: u32 = 51;
    pub const drag_end: u32 = 52;
    pub const drag_effect: u32 = 53;
    pub const expose: u32 = 100;
};

pub const Event = extern struct { kind: u32 = 0, window: u32 = 0, x: i32 = 0, y: i32 = 0, a: u32 = 0, b: u32 = 0 };
pub const Window = struct { id: u32, surface: gdi.Surface, x: i32, y: i32, dpi: u32 };
pub const Info = struct { width: i32 = 0, height: i32 = 0, dpi: u32 = 96, work: gdi.Rect = .{} };
pub const Look = struct { light: bool, dpi: u32 };
pub const Pointer = enum(u32) { none = 0, arrow = 1, horizontal = 2, vertical = 3, diagonal = 4, antidiagonal = 5, hand = 6, text = 7, picture = 8, reverse = 9 };
pub const Drop = struct {
    pub const copy: u32 = 1;
    pub const move: u32 = 2;
    pub const files: u32 = 1;
    pub const text: u32 = 2;
};
pub const Dragged = struct { data: []u8, format: u32 };
