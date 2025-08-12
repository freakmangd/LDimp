const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const sdl_dep = b.dependency("sdl", .{
        .target = target,
        .optimize = optimize,
    });
    const sdl_lib = sdl_dep.artifact("SDL3");
    mod.linkLibrary(sdl_lib);

    const zgui = b.dependency("zgui", .{
        .shared = false,
        .backend = .sdl3_renderer,
    });
    mod.addImport("zgui", zgui.module("root"));
    mod.linkLibrary(zgui.artifact("imgui"));

    const exe = b.addExecutable(.{
        .name = "LDimp",
        .root_module = mod,
    });
    b.installArtifact(exe);

    const run_exe = b.addRunArtifact(exe);
    const run_step = b.step("run", "Run the damn thing");
    run_step.dependOn(&run_exe.step);

    const exe_tests = b.addTest(.{ .root_module = mod });
    const test_step = b.step("test", "Test the damn thing");
    test_step.dependOn(&exe_tests.step);
}
