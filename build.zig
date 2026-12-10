const std = @import("std");

// holotheca-query-text: ABI v1 查询算子插件（Zig 动态库）。
// 自测：zig build（产物 zig-out/bin/text.dll）。
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const module = b.createModule(.{
        .root_source_file = b.path("src/text.zig"),
        .target = target,
        .optimize = optimize,
    });

    const lib = b.addLibrary(.{
        .name = "text",
        .linkage = .dynamic,
        .root_module = module,
    });
    b.installArtifact(lib);
}
