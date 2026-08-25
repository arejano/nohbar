const std = @import("std");
const Scanner = @import("wayland").Scanner;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const scanner = Scanner.create(b, .{});

    const wayland = b.createModule(.{ .root_source_file = scanner.result });

    // Adicionar protocolos que vamos usar
    scanner.addSystemProtocol("stable/xdg-shell/xdg-shell.xml");

    // Protocolo layer shell (wlr-protocols — diretório separado do wayland-protocols)
    scanner.addCustomProtocol(.{ .cwd_relative = "/usr/share/wlr-protocols/unstable/wlr-layer-shell-unstable-v1.xml" });

    // Informar quais interfaces queremos gerar código
    // O número é a versão máxima suportada
    scanner.generate("wl_compositor", 6);
    scanner.generate("wl_shm", 2);
    scanner.generate("wl_output", 4);
    scanner.generate("wl_seat", 4);
    scanner.generate("zwlr_layer_shell_v1", 4);

    const mod = b.addModule("nohbar", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    const exe = b.addExecutable(.{
        .name = "nohbar",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "nohbar", .module = mod },
            },
        }),
    });

    exe.root_module.linkSystemLibrary("pixman-1", .{});

    // Adicionar módulo wayland para importação
    exe.root_module.addImport("wayland", wayland);

    // Linkar libwayland-client
    exe.root_module.linkSystemLibrary("wayland-client", .{});

    // Linkar fcft para renderização de texto
    exe.root_module.linkSystemLibrary("fcft", .{});

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");

    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    run_cmd.step.dependOn(b.getInstallStep());

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    const mod_tests = b.addTest(.{
        .root_module = mod,
    });

    const run_mod_tests = b.addRunArtifact(mod_tests);

    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });

    const run_exe_tests = b.addRunArtifact(exe_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);
}
