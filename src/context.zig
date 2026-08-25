const std = @import("std");
const wayland = @import("wayland");
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;

const Context = @This();

compositor: ?*wl.Compositor = null,
shm: ?*wl.Shm = null,
layer_shell: ?*zwlr.LayerShellV1 = null,
wl_output: ?*wl.Output = null,
outputs: std.array_list.Managed(*wl.Output),

allocator: std.mem.Allocator,

pub fn init(allocator: std.mem.Allocator) Context {
    const outputs: std.array_list.Managed(*wl.Output) = std.array_list.Managed(*wl.Output).init(allocator);

    return .{ .allocator = allocator, .outputs = outputs };
}

pub fn registerOutput(self: *Context, output: *wl.Output) !void {
    try self.outputs.append(output);
    std.log.info("Registrando output: {any}\n", .{output});
}

pub fn deinit(self: *Context) void {
    self.outputs.clearAndFree();
    self.outputs.deinit();
}
