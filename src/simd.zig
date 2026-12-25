// SPDX-License-Identifier: MIT

//! Select a byte lookup implementation at compile time.

const std = @import("std");
const builtin = @import("builtin");

const cpu = builtin.cpu;

/// Available byte lookup implementations.
pub const Backend = enum {
    scalar,
    x86,
    sve,
    neon32,
    neon,
    rvv,
    wasm,
    powerpc,
    s390x,
    loongarch,
    msa,
};

/// Return the implementation supported by the supplied CPU features.
/// `null` means Basil has no SIMD implementation for this architecture.
/// `.scalar` means the architecture is known but required features are absent.
pub fn forCpu(c: std.Target.Cpu) ?Backend {
    return switch (c.arch.family()) {
        .x86 => if (c.has(.x86, .ssse3)) .x86 else .scalar,
        .arm => if (c.has(.arm, .neon)) .neon32 else .scalar,
        .aarch64 => if (c.has(.aarch64, .sve))
            .sve
        else if (c.has(.aarch64, .neon))
            .neon
        else
            .scalar,
        .riscv => if (c.has(.riscv, .v)) .rvv else .scalar,
        .wasm => if (c.has(.wasm, .simd128)) .wasm else .scalar,
        .powerpc => if (c.has(.powerpc, .altivec)) .powerpc else .scalar,
        .s390x => if (c.has(.s390x, .vector) and !c.has(.s390x, .soft_float))
            .s390x
        else
            .scalar,
        .loongarch => if (c.has(.loongarch, .lsx)) .loongarch else .scalar,
        .mips => if (c.hasAll(.mips, &.{ .msa, .fp64 })) .msa else .scalar,
        else => null,
    };
}

/// Resolve an explicit target or use Zig's standard target options.
/// Warn only when Basil lacks an implementation for the architecture.
pub fn resolveTarget(
    b: *std.Build,
    wanted: ?std.Target.Query,
) std.Build.ResolvedTarget {
    const target = if (wanted) |query|
        b.resolveTargetQuery(query)
    else
        b.standardTargetOptions(.{});

    const c = target.result.cpu;

    if (forCpu(c) == null) {
        // Keep the warning visible when the build configuration is cached.
        if (b.graph.cache_poison == .pure) b.graph.poisonCache();

        std.log.warn(
            "Basil-utf8 has no SIMD implementation for {s}. Using scalar instead.",
            .{@tagName(c.arch)},
        );
    }

    return target;
}

/// Implementation compiled into this artifact.
pub const backend: Backend = switch (builtin.zig_backend) {
    .stage2_llvm, .stage2_x86_64 => forCpu(cpu) orelse .scalar,
    else => .scalar,
};

const limit: usize = switch (backend) {
    .scalar => 1,
    .neon32, .neon, .wasm, .powerpc, .s390x, .msa => 16,
    .loongarch => if (cpu.has(.loongarch, .lasx)) 32 else 16,
    .sve => 64,

    .rvv => if (cpu.has(.riscv, .zvl512b))
        64
    else if (cpu.has(.riscv, .zvl256b))
        32
    else
        16,

    // The self-hosted history and mask helpers use XMM or YMM registers.
    .x86 => if (builtin.zig_backend == .stage2_llvm and cpu.has(.x86, .avx512bw))
        64
    else if (cpu.has(.x86, .avx2))
        32
    else
        16,
};

/// Maximum processing width in bytes. A width of one selects scalar validation.
pub const width: usize = std.math.floorPowerOfTwo(
    usize,
    @min(limit, std.simd.suggestVectorLength(u8) orelse 1),
);

/// Each result byte is `table[indices[i] & 15]`.
/// Both inputs may be supplied at runtime.
/// `w` must be a power of two from 1 through `width`.
pub inline fn lookup(
    comptime w: usize,
    table: [16]u8,
    indices: @Vector(w, u8),
) @Vector(w, u8) {
    if (comptime @popCount(w) != 1 or w > width)
        @compileError("lookup width must be a power of two between 1 and simd.width");

    if (comptime w == 1)
        return .{table[indices[0] & 15]};

    // Narrow tails use a full register. Only the requested lanes are returned.
    const n = @max(16, w);
    const V = @Vector(n, u8);

    const bytes: V = if (w == n)
        indices
    else
        @as([w]u8, indices) ++ @as([n - w]u8, @splat(0));

    const idx = bytes & @as(V, @splat(15));
    const lut: V = std.simd.repeat(n, @as(@Vector(16, u8), table));

    const out: V = switch (backend) {
        .scalar => unreachable,
        .x86 => @import("x86.zig").shuffle(n, lut, idx),

        .neon32 => if (comptime builtin.abi.float() == .soft)
            neonSoft(table, bytes)
        else
            asm (
                \\vtbl.8 %[out:e], {%[lut:e], %[lut:f]}, %[idx:e]
                \\vtbl.8 %[out:f], {%[lut:e], %[lut:f]}, %[idx:f]
                : [out] "=&w" (-> V),
                : [lut] "w" (lut),
                  [idx] "w" (idx),
            ),

        .neon, .sve => if (comptime n == 16 and cpu.has(.aarch64, .neon))
            asm ("tbl %[out].16b, {%[lut].16b}, %[idx].16b"
                : [out] "=&w" (-> V),
                : [lut] "w" (lut),
                  [idx] "w" (idx),
            )
        else
            sveLookup(n, table, idx),

        .rvv => asm (
            \\vsetvli zero, %[count], e8, m1, ta, ma
            \\vrgather.vv %[out], %[lut], %[idx]
            : [out] "=&^vr" (-> V),
            : [lut] "^vr" (lut),
              [idx] "^vr" (idx),
              [count] "r" (@as(usize, n)),
            : .{ .vl = true, .vtype = true }),

        .powerpc, .s390x => blk: {
            // PowerPC numbers bytes in big endian order. On little endian
            // targets, reverse the selectors or use POWER9's reversed permute.
            const le = comptime cpu.arch.endian() == .little;
            const right = comptime le and cpu.has(.powerpc, .power9_altivec);
            const sel = if (le and !right) ~bytes else bytes;

            break :blk asm (if (right)
                    "vpermr %[out], %[lut], %[lut], %[sel]"
                else
                    "vperm %[out], %[lut], %[lut], %[sel]"
                : [out] "=v" (-> V),
                : [lut] "v" (lut),
                  [sel] "v" (sel),
            );
        },

        .loongarch => asm (if (n == 32)
                "xvshuf.b %[out:u], %[lut:u], %[lut:u], %[idx:u]"
            else
                "vshuf.b %[out:w], %[lut:w], %[lut:w], %[idx:w]"
            : [out] "=f" (-> V),
            : [lut] "f" (lut),
              [idx] "f" (idx),
        ),

        .msa => asm (
            \\vshf.b %[out:w], %[lut:w], %[lut:w]
            : [out] "=f" (-> V),
            : [lut] "f" (lut),
              [idx] "0" (idx),
        ),

        .wasm => asm (
            \\local.get %[lut]
            \\local.get %[idx]
            \\i8x16.swizzle
            \\local.set %[out]
            : [out] "=r" (-> V),
            : [lut] "r" (lut),
              [idx] "r" (idx),
        ),
    };

    return if (w == n) out else std.simd.extract(out, 0, w);
}

// SVE hardware vector length can differ from our processing width.
// Load exactly 16 table bytes and predicate each input and output access.
inline fn sveLookup(
    comptime n: usize,
    table: [16]u8,
    idx: @Vector(n, u8),
) @Vector(n, u8) {
    const input: [n]u8 = idx;
    var output: [n]u8 = undefined;

    asm volatile (
        \\ptrue p0.b, vl16
        \\ld1b {z0.b}, p0/z, [%[lut]]
        \\mov x9, xzr
        \\1:
        \\whilelo p0.b, x9, %[count]
        \\ld1b {z1.b}, p0/z, [%[idx], x9]
        \\tbl z1.b, {z0.b}, z1.b
        \\st1b {z1.b}, p0, [%[out], x9]
        \\incb x9
        \\cmp x9, %[count]
        \\b.lo 1b
        :
        : [out] "r" (&output),
          [idx] "r" (&input),
          [lut] "r" (&table),
          [count] "r" (@as(u64, n)),
        : .{
          .x9 = true,
          .p0 = true,
          .z0 = true,
          .z1 = true,
          .nzcv = true,
          .memory = true,
        });

    return output;
}

// Pass pointers through general registers on the ARM soft float ABI.
inline fn neonSoft(table: [16]u8, idx: @Vector(16, u8)) @Vector(16, u8) {
    const input: [16]u8 = idx;
    var output: [16]u8 = undefined;

    asm volatile (
        \\.fpu neon
        \\vld1.8 {d0, d1}, [%[lut]]
        \\vld1.8 {d2, d3}, [%[idx]]
        \\vmov.i8 q2, #15
        \\vand q1, q1, q2
        \\vtbl.8 d2, {d0, d1}, d2
        \\vtbl.8 d3, {d0, d1}, d3
        \\vst1.8 {d2, d3}, [%[out]]
        :
        : [out] "r" (&output),
          [idx] "r" (&input),
          [lut] "r" (&table),
        : .{
          .d0 = true,
          .d1 = true,
          .d2 = true,
          .d3 = true,
          .d4 = true,
          .d5 = true,
          .memory = true,
        });

    return output;
}
