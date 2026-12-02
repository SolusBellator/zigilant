const std = @import("std");

const manifest: struct {
    name: @EnumLiteral(),
    version: []const u8,
    fingerprint: u64,
    minimum_zig_version: []const u8,
    dependencies: struct {},
    paths: []const []const u8,
} = @import("build.zig.zon");

/// "1.2" for 1.2.0, "1.2.3" otherwise.
fn displayVersion(b: *std.Build) []const u8 {
    const v = std.SemanticVersion.parse(manifest.version) catch @panic("build.zig.zon: invalid .version");
    if (v.patch == 0 and v.pre == null) return b.fmt("{d}.{d}", .{ v.major, v.minor });
    return manifest.version;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Leave debug info out of the program");

    const options = b.addOptions();
    options.addOption([]const u8, "version", displayVersion(b));

    const mod = b.addModule("zigilant", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });
    mod.addOptions("build_options", options);
    // The Zig logo in the middle of the QR codes.
    mod.addAnonymousImport("icon.svg", .{ .root_source_file = b.path("web/icon.svg") });

    const exe = b.addExecutable(.{
        .name = "zigilant",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .imports = &.{
                .{ .name = "zigilant", .module = mod },
            },
        }),
    });
    b.installArtifact(exe);

    // `zig build run` serves the pages straight from web/, so edits show up
    // on reload.
    const run_step = b.step("run", "Run the server");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.setCwd(b.path("."));
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const test_filters = b.option([]const []const u8, "test-filter", "Only run tests whose name contains this text") orelse &.{};

    const mod_tests = b.addTest(.{
        .root_module = mod,
        .filters = test_filters,
    });
    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
        .filters = test_filters,
    });

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(mod_tests).step);
    test_step.dependOn(&b.addRunArtifact(exe_tests).step);
}
