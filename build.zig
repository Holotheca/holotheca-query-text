const std = @import("std");

// holotheca-query-text: text filter operator (docs/ops-v1.md `filter`).
//
// The plugin's contract types come from the `holo_sdk` module (translate-c of
// the pinned spec header plus the SDK primitives); this build only wires that
// dependency and proves the plugin two ways: in-source unit tests, and a real
// dynamic load of the built DLL through the SDK's `plugin-host`.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const spec_dir = b.option([]const u8, "spec", "path to holotheca-spec") orelse "../holotheca-spec";
    const sdk_dir = b.option([]const u8, "sdk", "path to holotheca-sdk") orelse "../holotheca-sdk";
    const platform_dir = b.option([]const u8, "platform", "path to holotheca-platform") orelse "../holotheca-platform";

    const spec_inc = b.path(b.pathJoin(&.{ spec_dir, "include" }));
    const sdk_inc = b.path(b.pathJoin(&.{ sdk_dir, "include" }));
    const c_flags = &.{ "-fno-sanitize=all", "-std=c11" };

    const translate = b.addTranslateC(.{
        .root_source_file = b.path(b.pathJoin(&.{ sdk_dir, "include/holotheca/sdk.h" })),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    translate.addIncludePath(sdk_inc);
    translate.addIncludePath(spec_inc);
    const holo_c = translate.createModule();

    const sdk_module = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .root_source_file = b.path(b.pathJoin(&.{ sdk_dir, "src/holo_sdk.zig" })),
    });
    sdk_module.addImport("holo_c", holo_c);

    const module = b.createModule(.{
        .root_source_file = b.path("src/text.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.addImport("holo_sdk", sdk_module);

    const lib = b.addLibrary(.{ .name = "text", .linkage = .dynamic, .root_module = module });
    b.installArtifact(lib);

    const unit_tests = b.addTest(.{ .name = "text-tests", .root_module = module });
    const run_unit_tests = b.addRunArtifact(unit_tests);

    const host_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    host_module.addIncludePath(sdk_inc);
    host_module.addIncludePath(spec_inc);
    host_module.addIncludePath(b.path(b.pathJoin(&.{ platform_dir, "include" })));
    host_module.addCSourceFiles(.{
        .root = b.path(b.pathJoin(&.{ sdk_dir, "tests" })),
        .files = &.{"plugin_host.c"},
        .flags = c_flags,
    });
    host_module.addCSourceFiles(.{
        .root = b.path(b.pathJoin(&.{ platform_dir, "src" })),
        .files = &.{"platform.c"},
        .flags = c_flags,
    });
    const host = b.addExecutable(.{ .name = "plugin-host", .root_module = host_module });

    const dll = lib.getEmittedBin();
    const unit_dir = b.path("tests/fixtures/unit-text");

    const describe = [_][]const u8{
        "--expect-abi", "4", "--expect-id", "\"query-text\"", "--expect-live", "0",
    };
    const probe = [_][]const u8{
        "--op", "probe", "--expect-rc", "0", "--expect-frame-count", "1",
        "--expect-frame-names", "text_search.v1", "--expect-balanced",
    };
    const absent = [_][]const u8{
        "--op", "absent", "--expect-rc", "0", "--expect-frame-count", "0", "--expect-balanced",
    };
    const filter = [_][]const u8{
        "--op", "filter", "--args", "0300000061626306000000616263616263", "--expect-rc", "0",
        "--expect-len", "4", "--expect-out", "02000000", "--expect-balanced",
    };
    const empty_needle = [_][]const u8{
        "--op", "filter", "--args", "0000000003000000616263", "--expect-rc", "0",
        "--expect-out", "00000000", "--expect-balanced",
    };
    const short_args = [_][]const u8{
        "--op", "filter", "--args", "0102", "--expect-rc", "1",
        "--expect-msg", "filter expects needle and text", "--expect-balanced",
    };
    const unknown_op = [_][]const u8{
        "--op", "get_page", "--expect-rc", "3", "--expect-balanced",
    };
    const repeated = [_][]const u8{
        "--op", "filter", "--args", "010000006103000000616161", "--repeat", "3",
        "--expect-rc", "0", "--expect-out", "03000000", "--expect-balanced",
    };
    const test_step = b.step("test", "In-source unit tests plus a real dynamic-load test");
    test_step.dependOn(&run_unit_tests.step);
    const host_cases = [_][]const []const u8{
        &describe, &probe, &absent, &filter, &empty_needle, &short_args, &unknown_op,
        &repeated,
    };
    for (host_cases) |case_args| {
        const run = b.addRunArtifact(host);
        run.addFileArg(dll);
        run.addDirectoryArg(unit_dir);
        run.addArgs(case_args);
        test_step.dependOn(&run.step);
    }
}
