const std = @import("std");

pub fn build(b: *std.Build) void {
    if (b.graph.environ_map.get("PKG_CONFIG")) |value| {
        if (value.len == 0) _ = b.graph.environ_map.swapRemove("PKG_CONFIG");
    }
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const app = appModule(b, "src/file_manager.zig", target, optimize, false);
    const exe = b.addExecutable(.{ .name = "file-manager", .root_module = app, .use_llvm = true });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run file-manager").dependOn(&run.step);

    const test_step = b.step("test", "Run file manager model, fs, and headless UI tests");
    const test_mod = appModule(b, "src/file_manager_test.zig", target, optimize, true);
    const tests = b.addTest(.{ .root_module = test_mod, .use_llvm = true });
    test_step.dependOn(&b.addRunArtifact(tests).step);
}

fn appModule(
    b: *std.Build,
    root: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    comptime testing: bool,
) *std.Build.Module {
    const options = .{
        .target = target,
        .optimize = optimize,
        .backend = if (testing) .testing else .wayland,
        .@"native-types" = false,
    };
    const module = b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    inline for (.{ "dvui", "nalume_ui", "system_icons" }) |name| {
        module.addImport(name, b.dependency(name, options).module(name));
    }
    if (!testing) {
        module.addImport("views", b.dependency("views", options).module("views"));
        module.addImport("appearance_bus", b.dependency("nalume_ui", options).module("appearance_bus"));
    }
    inline for (.{ "file_operations", "desktop_entry", "desktop_launch" }) |name| {
        module.addImport(name, b.dependency(name, .{ .target = target, .optimize = optimize }).module(name));
    }
    return module;
}
