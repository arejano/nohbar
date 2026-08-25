const std = @import("std");

const wayland = @import("wayland");
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;

const App = @import("app.zig");
const Bar = @import("bar.zig");

const RegistryListener = @import("bar_listeners.zig").RegistryListener;
const Context = @import("context.zig");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    std.log.info("nohbar starting", .{});

    var display = try wl.Display.connect(null);
    defer display.disconnect();

    const registry = try display.getRegistry();
    defer registry.destroy();

    var ctx: Context = Context.init(gpa);
    defer {
        ctx.deinit();
    }

    _ = registry.setListener(?*anyopaque, RegistryListener.callback, &ctx);
    _ = display.roundtrip();

    std.log.info("Conectado ao Wayland", .{});

    var app: App = try App.init(&ctx, gpa, display);
    defer app.deinit();

    app.run();
}
