// SPDX-License-Identifier: MIT

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = @import("src/root.zig").resolveTarget(b, null);
    const optimize = b.standardOptimizeOption(.{});

    const utf8 = b.addModule("basil-utf8", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const Suite = enum {
        all,
        simd,
        validator,
        fuzz,
        conformance,
    };

    const suite = b.option(
        Suite,
        "suite",
        "Test suite to run",
    ) orelse .all;

    const test_root = switch (suite) {
        .all => "tests/root.zig",
        .simd => "tests/simd_backend_test.zig",
        .validator => "tests/validator_test.zig",
        .fuzz => "tests/fuzz.zig",
        .conformance => "tests/conformance.zig",
    };

    const tests = b.addTest(.{
        .name = "tests",

        .use_llvm = b.option(
            bool,
            "llvm",
            "Use LLVM for the test executable",
        ) orelse true,

        .root_module = b.createModule(.{
            .root_source_file = b.path(test_root),
            .target = target,
            .optimize = optimize,
        }),
    });

    tests.root_module.addImport("basil-utf8", utf8);

    const run = b.addRunArtifact(tests);

    b.step("test", "Run UTF-8 validation tests")
        .dependOn(&run.step);

    b.step("Check", "Compile tests without running them")
        .dependOn(&tests.step);

    const benchmark_dep = b.dependency("benchmark", .{
        .target = target,
        .optimize = optimize,
    });

    const benchmarks_exe = b.addExecutable(.{
        .name = "benchmarks",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
        }),
    });

    benchmarks_exe.root_module.addCSourceFiles(.{
        .files = &.{"bench/source.cpp"},
    });
    benchmarks_exe.root_module.linkLibrary(benchmark_dep.artifact("benchmark"));
    benchmarks_exe.root_module.linkLibrary(benchmark_dep.artifact("benchmark_main"));
}
