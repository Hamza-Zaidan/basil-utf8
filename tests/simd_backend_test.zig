// SPDX-License-Identifier: MIT

const std = @import("std");
const builtin = @import("builtin");

const utf8 = @import("basil-utf8");
const simd = utf8.simd;

const T = std.Target;

const expect = std.testing.expect;
const equal = std.testing.expectEqual;

fn check(
    arch: T.Cpu.Arch,
    features: T.Cpu.Feature.Set,
    expected: ?simd.Backend,
) !void {
    const cpu: T.Cpu = .{
        .arch = arch,
        .model = T.Cpu.Model.generic(arch),
        .features = features,
    };

    try equal(expected, utf8.forCpu(cpu));
}

test "missing CPU features select scalar, unknown architectures return null" {
    for ([_]T.Cpu.Arch{
        .x86,
        .x86_64,

        .arm,
        .armeb,
        .thumb,
        .thumbeb,

        .aarch64,
        .aarch64_be,

        .riscv32,
        .riscv64,
        .riscv32be,
        .riscv64be,

        .wasm32,
        .wasm64,

        .powerpc,
        .powerpcle,
        .powerpc64,
        .powerpc64le,

        .s390x,

        .loongarch32,
        .loongarch64,

        .mips,
        .mipsel,
        .mips64,
        .mips64el,
    }) |arch| {
        try check(arch, .empty, .scalar);
    }

    // Architecture unsupported by basil-utf8.
    try check(.sparc64, .empty, null);
}

test "minimum SIMD features and SVE priority" {
    // x86
    try check(
        .x86_64,
        T.x86.featureSet(&.{.sse2}),
        .scalar,
    );

    try check(
        .x86,
        T.x86.featureSet(&.{.ssse3}),
        .x86,
    );

    // ARM32
    try check(
        .thumb,
        T.arm.featureSet(&.{.neon}),
        .neon32,
    );

    // ARM64
    try check(
        .aarch64,
        T.aarch64.featureSet(&.{.neon}),
        .neon,
    );

    // SVE takes priority over NEON.
    try check(
        .aarch64,
        T.aarch64.featureSet(&.{ .neon, .sve }),
        .sve,
    );

    // RISC-V
    try check(
        .riscv32,
        T.riscv.featureSet(&.{.v}),
        .rvv,
    );

    try check(
        .riscv64,
        T.riscv.featureSet(&.{.v}),
        .rvv,
    );

    // WebAssembly
    try check(
        .wasm32,
        T.wasm.featureSet(&.{.simd128}),
        .wasm,
    );

    try check(
        .wasm64,
        T.wasm.featureSet(&.{.simd128}),
        .wasm,
    );

    // PowerPC
    try check(
        .powerpc,
        T.powerpc.featureSet(&.{.altivec}),
        .powerpc,
    );

    // IBM Z
    try check(
        .s390x,
        T.s390x.featureSet(&.{.vector}),
        .s390x,
    );

    // LoongArch
    try check(
        .loongarch64,
        T.loongarch.featureSet(&.{.lsx}),
        .loongarch,
    );

    // MIPS
    try check(
        .mipsel,
        T.mips.featureSet(&.{ .msa, .fp64 }),
        .msa,
    );
}

test "unusable vector register configurations" {
    // IBM Z soft-float configuration.
    try check(
        .s390x,
        T.s390x.featureSet(&.{ .vector, .soft_float }),
        .scalar,
    );

    // MSA requires FP64 registers.
    try check(
        .mips,
        T.mips.featureSet(&.{.msa}),
        .scalar,
    );

    try check(
        .mips,
        T.mips.featureSet(&.{.fp64}),
        .scalar,
    );
}

test "CPU models include implied features" {
    try expect(
        utf8.forCpu(T.x86.cpu.haswell.toCpu(.x86_64)) == .x86,
    );

    try expect(
        utf8.forCpu(T.arm.cpu.cortex_a7.toCpu(.arm)) == .neon32,
    );

    try expect(
        utf8.forCpu(T.powerpc.cpu.pwr8.toCpu(.powerpc64)) == .powerpc,
    );

    try expect(
        utf8.forCpu(T.powerpc.cpu.pwr9.toCpu(.powerpc64le)) == .powerpc,
    );

    try expect(
        utf8.forCpu(T.s390x.cpu.z10.toCpu(.s390x)) == .scalar,
    );

    try expect(
        utf8.forCpu(T.s390x.cpu.z13.toCpu(.s390x)) == .s390x,
    );

    try expect(
        utf8.forCpu(T.loongarch.cpu.la464.toCpu(.loongarch64)) == .loongarch,
    );

    try expect(
        utf8.forCpu(T.mips.cpu.i6400.toCpu(.mips64el)) == .msa,
    );
}

test "compiled backend and vector width match this target" {
    const cpu = builtin.cpu;

    const expected: simd.Backend =
        switch (builtin.zig_backend) {
            .stage2_llvm => utf8.forCpu(cpu) orelse .scalar,

            .stage2_x86_64 => if (cpu.has(.x86, .ssse3))
                .x86
            else
                .scalar,

            else => .scalar,
        };

    try equal(expected, simd.backend);

    const w = simd.width;

    if (builtin.zig_backend == .stage2_x86_64 and
        expected == .x86)
    {
        const can_use_avx2 =
            cpu.has(.x86, .avx2) and
            !cpu.has(.x86, .prefer_128_bit);

        try equal(
            @as(
                usize,
                if (can_use_avx2) 32 else 16,
            ),
            w,
        );
    }

    try expect(@popCount(w) == 1);

    try expect(
        w <= (std.simd.suggestVectorLength(u8) orelse 1),
    );

    switch (expected) {
        .scalar => try equal(@as(usize, 1), w),

        .neon32,
        .neon,
        .wasm,
        .powerpc,
        .s390x,
        .msa,
        => try equal(@as(usize, 16), w),

        .loongarch => try equal(
            @as(
                usize,
                if (cpu.has(.loongarch, .lasx))
                    32
                else
                    16,
            ),
            w,
        ),

        .x86,
        .rvv,
        .sve,
        => try expect(
            w == 16 or w == 32 or w == 64,
        ),
    }
}

fn verify(
    comptime w: usize,
    table: [16]u8,
    input: [w]u8,
) !void {
    var expected: [w]u8 = undefined;

    for (&expected, input) |*out, byte| {
        out.* = table[byte & 15];
    }

    const result: [w]u8 = simd.lookup(
        w,
        table,
        input,
    );

    try std.testing.expectEqualSlices(
        u8,
        &expected,
        &result,
    );
}

test "every byte in every lane at every supported width" {
    // Distinct values make incorrect permutations visible.
    const table = [16]u8{
        251, 9,  7,   64,
        51,  42, 128, 99,
        35,  8,  187, 239,
        123, 1,  85,  0,
    };

    comptime var w: usize = 1;

    inline while (w <= simd.width) : (w *= 2) {
        var input: [w]u8 = undefined;

        for (0..256) |offset| {
            for (&input, 0..) |*x, i| {
                // Exercise every possible byte in every lane.
                //
                // Give adjacent 128-bit lanes different patterns
                // to detect incorrect lane replication.
                x.* = @truncate(offset + 13 * i + i / 16);
            }

            try verify(w, table, input);
        }
    }
}

test "runtime table changes and repeated indices" {
    const w = simd.width;

    var table: [16]u8 = undefined;

    for (0..256) |round| {
        for (&table, 0..) |*x, i| {
            x.* = @truncate(round * 31 + i * 17);
        }

        try verify(
            w,
            table,
            @splat(@as(u8, @intCast(round))),
        );
    }
}
