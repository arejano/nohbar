const std = @import("std");
const LayerSurfaceListener = @import("bar_listeners.zig").LayerSurfaceListener;
const Context = @import("context.zig");
const Font = @import("text.zig").Font;
const c = @import("c_imports.zig");
const pixman = c.pixman;
const c_time = c.c_time;

const wayland = @import("wayland");
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;

const Bar = @This();

output: *wl.Output,
surface: ?*wl.Surface = null,
layer_surface: ?*zwlr.LayerSurfaceV1 = null,
buffer: ?*wl.Buffer = null,
buffer_data: ?[]u8 = null,
running: bool = true,
needs_render: bool = false,
width: u32 = 0,
height: u32 = 20,
font: ?Font = null,
configured: bool = false,

pub fn init(self: *Bar, ctx: *Context, display: *wl.Display) !void {
    const surface = try ctx.compositor.?.createSurface();

    const layer_surface = try ctx.layer_shell.?.getLayerSurface(
        surface,
        self.output,
        .top,
        "nobar",
    );
    layer_surface.setSize(0, self.height);
    layer_surface.setAnchor(.{
        .top = true,
        .left = true,
        .right = true,
        .bottom = false,
    });

    layer_surface.setExclusiveZone(@intCast(self.height));
    layer_surface.setKeyboardInteractivity(.none);

    self.surface = surface;
    self.layer_surface = layer_surface;

    _ = layer_surface.setListener(?*anyopaque, LayerSurfaceListener.callback, self);

    surface.commit();
    _ = display.roundtrip();

    if (self.width == 0 or self.height == 0) return error.InvalidConfigure;

    const result = try createBuffer(@intCast(self.width), @intCast(self.height), ctx.shm.?);
    self.buffer = result.buffer;
    self.buffer_data = result.data;

    self.font = Font.init() catch |err| {
        std.log.err("Failed to init font: {}", .{err});
        return err;
    };
}

pub fn deinit(self: *Bar) void {
    _ = self;
}

pub fn render(self: *Bar) void {
    const data = self.buffer_data orelse return;
    if (self.width == 0 or self.height == 0) return;
    const font = self.font orelse return;

    const stride = self.width * 4;
    const dest_image = pixman.pixman_image_create_bits_no_clear(
        @as(c_uint, 0x20020888), // PIXMAN_x8r8g8b8
        @intCast(self.width),
        @intCast(self.height),
        @ptrCast(@alignCast(data.ptr)),
        @intCast(stride),
    ) orelse {
        std.log.err("Failed to create pixman image", .{});
        return;
    };
    defer _ = pixman.pixman_image_unref(dest_image);

    const bg_color = pixman.pixman_color_t{
        .red = 0x2222,
        .green = 0x2222,
        .blue = 0x2222,
        .alpha = 0xffff,
    };
    _ = pixman.pixman_image_fill_rectangles(@as(c_uint, 1), dest_image, &bg_color, 1, &pixman.pixman_rectangle16_t{
        .x = 0,
        .y = 0,
        .width = @intCast(self.width),
        .height = @intCast(self.height),
    });

    const fg_color = pixman.pixman_color_t{
        .red = 0xeeee,
        .green = 0xeeee,
        .blue = 0xeeee,
        .alpha = 0xffff,
    };

    var text_buf: [64]u8 = undefined;
    var raw_time: c_time.time_t = 0;
    _ = c_time.time(&raw_time);
    var tm: c_time.struct_tm = undefined;
    _ = c_time.localtime_r(&raw_time, &tm);

    const hour: u32 = @intCast(tm.tm_hour);
    const minute: u32 = @intCast(tm.tm_min);

    const clock_text = std.fmt.bufPrint(&text_buf, "{d:0>2}:{d:0>2}", .{ hour, minute }) catch return;

    const text_w = font.textWidth(clock_text);
    var x: i32 = @as(i32, @intCast(self.width)) - text_w - 10;
    const y: i32 = @as(i32, @intCast(self.height)) - font.ascent() - 4;
    font.renderText(clock_text, dest_image, &x, y, fg_color);

    if (self.surface) |surface| {
        if (self.buffer) |buffer| {
            surface.attach(buffer, 0, 0);
            surface.damageBuffer(0, 0, @intCast(self.width), @intCast(self.height));
            surface.commit();
        }
    }
}

const linux = std.os.linux;

fn createBuffer(width: u31, height: u31, shm: *wl.Shm) !struct {
    buffer: *wl.Buffer,
    data: []u8,
} {
    const stride = width * 4;
    const size = stride * height;

    const fd: linux.fd_t = @intCast(linux.memfd_create("nohbar-buffer", 0));
    if (fd < 0) return error.MemfdCreateFailed;

    _ = linux.ftruncate(fd, size);

    const data = linux.mmap(
        null,
        size,
        linux.PROT{ .READ = true, .WRITE = true },
        @as(linux.MAP, @bitCast(@as(u32, 1))),
        fd,
        0,
    );
    if (data == ~@as(usize, 0)) return error.MmapFailed;

    const pool = try shm.createPool(fd, @intCast(size));

    const buffer = try pool.createBuffer(
        0,
        @intCast(width),
        @intCast(height),
        @intCast(stride),
        .argb8888,
    );

    return .{
        .buffer = buffer,
        .data = @as([*]u8, @ptrFromInt(data))[0..size],
    };
}
