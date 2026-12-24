// SPDX-License-Identifier: MIT

//! Architecture-specific SIMD primitives for UTF-8 validation.
//!
//! Backend selection is performed at compile time using the
//! target CPU's enabled instruction set extensions.
//!
//! A scalar implementation is used when SIMD acceleration
//! is unavailable.

const std = @import("std");
const builtin = @import("builtin");

const cpu = builtin.cpu;

/// Available byte lookup implementations.
pub const Backend = enum {
    /// Scalar byte lookup.
    scalar,

    /// x86 and x86-64 with SSSE3 or later.
    x86,

    /// ARM Scalable Vector Extension.
    sve,

    /// 32-bit ARM NEON.
    neon32,

    /// AArch64 Advanced SIMD.
    neon,

    /// RISC-V Vector Extension.
    rvv,

    /// WebAssembly SIMD128.
    wasm,

    /// PowerPC AltiVec.
    powerpc,

    /// IBM Z Vector Facility.
    s390x,

    /// LoongArch LSX and LASX.
    loongarch,

    /// MIPS SIMD Architecture.
    msa,
};

/// Determines the SIMD backend supported by the supplied CPU.
///
/// Returns `null` when the architecture has no SIMD
/// implementation in this library.
///
/// Returns `.scalar` when the architecture is recognized
/// but lacks the required instruction set extensions.
///
/// This function examines CPU features independently
/// of the selected Zig compiler backend.
pub fn forCpu(c: std.Target.Cpu) ?Backend {
    return switch (c.arch.family()) {
        .x86 => if (c.has(.x86, .ssse3))
            .x86
        else
            .scalar,

        .arm => if (c.has(.arm, .neon))
            .neon32
        else
            .scalar,

        .aarch64 => if (c.has(.aarch64, .sve))
            .sve
        else if (c.has(.aarch64, .neon))
            .neon
        else
            .scalar,

        .riscv => if (c.has(.riscv, .v))
            .rvv
        else
            .scalar,

        .wasm => if (c.has(.wasm, .simd128))
            .wasm
        else
            .scalar,

        .powerpc => if (c.has(.powerpc, .altivec))
            .powerpc
        else
            .scalar,

        .s390x => if (c.has(.s390x, .vector) and
            !c.has(.s390x, .soft_float))
            .s390x
        else
            .scalar,

        .loongarch => if (c.has(.loongarch, .lsx))
            .loongarch
        else
            .scalar,

        .mips => if (c.hasAll(.mips, &.{ .msa, .fp64 }))
            .msa
        else
            .scalar,

        else => null,
    };
}

/// Resolves a compilation target for use in build.zig.
///
/// Passing `null` uses Zig's standard target options,
/// including `-Dtarget` and `-Dcpu`.
///
/// Emits a build time warning when the selected architecture
/// has no SIMD implementation in this library.
///
/// The returned target must be assigned to the module
/// or artifact being compiled.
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
        // Prevent configuration caching from suppressing the warning.
        if (b.graph.cache_poison == .pure)
            b.graph.poisonCache();

        std.log.warn(
            "Basil-utf8 has no SIMD implementation for {s}. Using scalar instead.",
            .{@tagName(c.arch)},
        );
    }

    return target;
}

/// Backend selected for the current compilation target.
///
/// Architecture specific implementations require LLVM.
/// Other Zig compiler backends use the scalar implementation.
pub const backend: Backend =
    if (builtin.zig_backend == .stage2_llvm)
        forCpu(cpu) orelse .scalar
    else
        .scalar;

const limit: usize = switch (backend) {
    .scalar => 1,

    .neon32,
    .neon,
    .wasm,
    .powerpc,
    .s390x,
    .msa,
    => 16,

    .sve => 64,

    .loongarch => if (cpu.has(.loongarch, .lasx))
        32
    else
        16,

    .rvv => if (cpu.has(.riscv, .zvl512b))
        64
    else if (cpu.has(.riscv, .zvl256b))
        32
    else
        16,

    .x86 => if (cpu.has(.x86, .avx512bw))
        64
    else if (cpu.has(.x86, .avx2))
        32
    else
        16,
};

/// Maximum lookup width in bytes for the current target.
///
/// Always a power of two. A width of one selects scalar
/// processing.
///
/// Smaller widths may be used to process trailing input.
pub const width: usize = std.math.floorPowerOfTwo(
    usize,
    @min(
        limit,
        std.simd.suggestVectorLength(u8) orelse 1,
    ),
);

/// Performs parallel byte lookups into a 16-byte table.
///
/// Each output byte is determined by the low four bits
/// of the corresponding input byte.
///
/// Equivalent to:
///
///     result[i] = table[indices[i] & 0x0F];
///
/// `w` must be a power of two between 1 and `width`,
/// inclusive.
///
/// Both the table and indices may be supplied at runtime.
pub inline fn lookup(
    comptime w: usize,
    table: [16]u8,
    indices: @Vector(w, u8),
) @Vector(w, u8) {
    if (comptime @popCount(w) != 1 or w > width)
        @compileError(
            "lookup width must be a power of two between 1 and simd.width",
        );

    if (comptime w == 1)
        return .{table[indices[0] & 15]};

    // Narrow lookups use a full hardware register.
    // Unused lanes are discarded after the lookup.
    const n = @max(16, w);
    const V = @Vector(n, u8);

    const bytes: V = if (w == n)
        indices
    else
        @as([w]u8, indices) ++ @as([n - w]u8, @splat(0));

    // Normalize indices to the table's 16 entries.
    const idx = bytes & @as(V, @splat(15));

    const lut: V = std.simd.repeat(n, @as(@Vector(16, u8), table));

    const out: V = switch (backend) {
        .scalar => unreachable,

        .x86 => if (comptime cpu.has(.x86, .avx))
            asm (if (n == 64 and cpu.has(.x86, .avx512vbmi))
                    "vpermb %[lut], %[idx], %[out]"
                else
                    "vpshufb %[idx], %[lut], %[out]"
                : [out] "=x" (-> V),
                : [lut] "x" (lut),
                  [idx] "x" (idx),
            )
        else
            asm (
                \\pshufb %[idx], %[out]
                : [out] "=x" (-> V),
                : [lut] "0" (lut),
                  [idx] "x" (idx),
            ),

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
            asm (
                \\tbl %[out].16b, {%[lut].16b}, %[idx].16b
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
            : .{
              .vl = true,
              .vtype = true,
            }),

        // PowerPC vector permutation uses big-endian byte numbering.
        // Little-endian targets compensate with inverted selectors
        // or the reversed permutation instruction when available.
        .powerpc, .s390x => blk: {
            const le = comptime cpu.arch.endian() == .little;

            const right = comptime le and
                cpu.has(.powerpc, .power9_altivec);

            const sel = if (le and !right)
                ~bytes
            else
                bytes;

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

// The hardware vector length may differ from the logical
// processing width. Use predicated loads and stores to
// process the input without reading beyond either buffer.
inline fn sveLookup(
    n: usize,
    comptime table: [16]u8,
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

// Use explicit NEON registers and memory operands when
// compiling for the ARM32 soft float ABI.
inline fn neonSoft(
    table: [16]u8,
    idx: @Vector(16, u8),
) @Vector(16, u8) {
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
