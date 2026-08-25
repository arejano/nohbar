const std = @import("std");

const wayland = @import("wayland");
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;

const Context = @import("context.zig");

const Bar = @import("bar.zig");

pub const RegistryListener = struct {
    pub fn callback(reg: *wl.Registry, event: wl.Registry.Event, data: ?*anyopaque) void {
        var c: *Context = @ptrCast(@alignCast(data));
        switch (event) {
            .global => |global| {
                if (std.mem.orderZ(u8, global.interface, wl.Compositor.interface.name) == .eq) {
                    c.compositor = reg.bind(global.name, wl.Compositor, 4) catch return;
                }

                if (std.mem.orderZ(u8, global.interface, wl.Shm.interface.name) == .eq) {
                    c.shm = reg.bind(global.name, wl.Shm, 1) catch return;
                }

                if (std.mem.orderZ(u8, global.interface, zwlr.LayerShellV1.interface.name) == .eq) {
                    c.layer_shell = reg.bind(global.name, zwlr.LayerShellV1, 1) catch return;
                }

                if (std.mem.orderZ(u8, global.interface, wl.Output.interface.name) == .eq) {
                    const output = reg.bind(global.name, wl.Output, 2) catch return;
                    c.registerOutput(output) catch return;
                }
            },
            .global_remove => {},
        }
    }
};

pub const LayerSurfaceListener = struct {
    pub fn callback(layer_surface: *zwlr.LayerSurfaceV1, event: zwlr.LayerSurfaceV1.Event, data: ?*anyopaque) void {
        _ = layer_surface;
        const bar: *Bar = @ptrCast(@alignCast(data));
        switch (event) {
            .configure => |ev| {
                std.log.info("Configure: {any}", .{ev});
                bar.layer_surface.?.ackConfigure(ev.serial);
                bar.width = ev.width;
                bar.height = ev.height;
                bar.needs_render = true;
            },
            .closed => {
                bar.running = false;
            },
        }
    }
};
