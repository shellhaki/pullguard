const std = @import("std");

const version = "0.1.0";

const release_targets = [_]struct { query: std.Target.Query, name: []const u8 }{
    .{ .query = .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .musl }, .name = "pullguard-linux-x86_64" },
    .{ .query = .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .musl }, .name = "pullguard-linux-aarch64" },
    .{ .query = .{ .cpu_arch = .x86_64, .os_tag = .macos }, .name = "pullguard-macos-x86_64" },
    .{ .query = .{ .cpu_arch = .aarch64, .os_tag = .macos }, .name = "pullguard-macos-aarch64" },
    .{ .query = .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu }, .name = "pullguard-windows-x86_64.exe" },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe_options = b.addOptions();
    exe_options.addOption([]const u8, "version", version);

    const exe = addPullguard(b, target, optimize, exe_options);
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run pullguard").dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{ .root_module = exe.root_module });
    const run_unit = b.addRunArtifact(unit_tests);
    const unit_step = b.step("test-unit", "Run unit tests");
    unit_step.dependOn(&run_unit.step);

    const it_options = b.addOptions();
    it_options.addOptionPath("exe_path", exe.getEmittedBin());
    const it_mod = b.createModule(.{
        .root_source_file = b.path("test/integration.zig"),
        .target = target,
        .optimize = optimize,
    });
    it_mod.addOptions("build_options", it_options);
    const it_tests = b.addTest(.{ .root_module = it_mod });
    const run_it = b.addRunArtifact(it_tests);
    run_it.has_side_effects = true;
    const it_step = b.step("test-integration", "Run integration tests");
    it_step.dependOn(&run_it.step);

    const test_step = b.step("test", "Run unit and integration tests");
    test_step.dependOn(&run_unit.step);
    test_step.dependOn(&run_it.step);

    const release_step = b.step("release", "Cross-compile release binaries for all targets");
    for (release_targets) |rt| {
        const rel_exe = addPullguard(b, b.resolveTargetQuery(rt.query), .ReleaseSmall, exe_options);
        rel_exe.root_module.strip = true;
        const install = b.addInstallArtifact(rel_exe, .{
            .dest_dir = .{ .override = .{ .custom = "release" } },
            .dest_sub_path = rt.name,
        });
        release_step.dependOn(&install.step);
    }
}

fn addPullguard(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    options: *std.Build.Step.Options,
) *std.Build.Step.Compile {
    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    mod.addOptions("build_options", options);
    return b.addExecutable(.{ .name = "pullguard", .root_module = mod });
}
