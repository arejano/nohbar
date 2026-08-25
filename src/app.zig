const std = @import("std");
const c = @import("c_imports.zig");
const c_time = c.c_time;

const wayland = @import("wayland");
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;

const Context = @import("context.zig");
const Bar = @import("bar.zig");

const App = @This();

display: *wl.Display,

bars: std.array_list.Managed(Bar),
running: bool = true,
ctx: *Context,

allocator: std.mem.Allocator,

pub fn init(ctx: *Context, allocator: std.mem.Allocator, display: *wl.Display) !App {
    var bars: std.array_list.Managed(Bar) = std.array_list.Managed(Bar).init(allocator);

    for (ctx.outputs.items) |output| {
        try bars.append(.{ .output = output });
        var bar = &bars.items[bars.items.len - 1];
        try bar.init(ctx, display);
    }

    return .{
        .bars = bars,
        .display = display,
        .ctx = ctx,
        .allocator = allocator,
    };
}

pub fn deinit(self: *App) void {
    for (self.bars.items) |*item| {
        item.deinit();
    }
    self.bars.clearAndFree();
    self.bars.deinit();
}

pub fn run(self: *App) void {
    var last_second: i64 = -1;

    while (self.running) {
        var raw_time: c_time.time_t = 0;
        _ = c_time.time(&raw_time);
        const current_second: i64 = @intCast(raw_time);
        if (current_second != last_second) {
            last_second = current_second;
            for (self.bars.items) |*bar| {
                bar.needs_render = true;
            }
        }

        for (self.bars.items) |*bar| {
            if (bar.needs_render) {
                bar.needs_render = false;
                bar.render();
            }
            if (!bar.running) self.running = false;
        }

        _ = self.display.flush();
        _ = self.display.dispatch();
    }
}
