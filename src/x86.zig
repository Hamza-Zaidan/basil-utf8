// SPDX-License-Identifier: MIT

//! x86 byte operations for the UTF-8 validator.

const cpu = @import("builtin").cpu;

/// Return one high bit per input byte. Test the mask directly at the call site.
/// The self-hosted backend calls this with 16 or 32 bytes.
pub inline fn highBits(comptime w: usize, bytes: @Vector(w, u8)) u32 {
    return asm (if (cpu.has(.x86, .avx))
            "vpmovmskb %[bytes], %[r]"
        else
            "pmovmskb %[bytes], %[r]"
        : [r] "=r" (-> u32),
        : [bytes] "x" (bytes),
    );
}

/// Prepare the preceding 128-bit lane for each lane of `cur`.
/// All three history offsets share this permutation.
pub inline fn adjacent(
    comptime w: usize,
    prev: @Vector(w, u8),
    cur: @Vector(w, u8),
) @Vector(w, u8) {
    const V = @Vector(w, u8);

    return if (w == 32)
        asm ("vperm2i128 $0x21, %[cur], %[prev], %[r]"
            : [r] "=x" (-> V),
            : [cur] "x" (cur),
              [prev] "x" (prev),
        )
    else
        prev;
}

/// Return the byte `count` positions before each byte of `cur`.
/// `left` is the result of adjacent(w, prev, cur).
pub inline fn alignBytes(
    comptime w: usize,
    comptime count: usize,
    left: @Vector(w, u8),
    cur: @Vector(w, u8),
) @Vector(w, u8) {
    const V = @Vector(w, u8);

    const imm = switch (count) {
        1 => "15",
        2 => "14",
        3 => "13",
        else => unreachable,
    };

    if (comptime cpu.has(.x86, .avx))
        return asm ("vpalignr $" ++ imm ++ ", %[left], %[cur], %[r]"
            : [r] "=x" (-> V),
            : [left] "x" (left),
              [cur] "x" (cur),
        );

    return asm ("palignr $" ++ imm ++ ", %[left], %[r]"
        : [r] "=x" (-> V),
        : [left] "x" (left),
          [cur] "0" (cur),
    );
}

/// Look up the high or low nibble of each byte on the self-hosted backend.
pub inline fn lookup(
    comptime w: usize,
    comptime table: [16]u8,
    bytes: @Vector(w, u8),
    comptime high: bool,
) @Vector(w, u8) {
    const V = @Vector(w, u8);
    const lut: V = if (w == 32) table ++ table else table;

    // Word shifts can bring in bits from the next byte.
    // The nibble mask below discards those bits.
    const shifted: V = if (comptime !high)
        bytes
    else if (comptime cpu.has(.x86, .avx))
        asm ("vpsrlw $4, %[bytes], %[r]"
            : [r] "=x" (-> V),
            : [bytes] "x" (bytes),
        )
    else
        asm ("psrlw $4, %[r]"
            : [r] "=x" (-> V),
            : [bytes] "0" (bytes),
        );

    const idx = shifted & @as(V, @splat(15));
    return shuffle(w, lut, idx);
}

/// Permute bytes using indices in 0..15.
/// Each 128-bit lane of `lut` contains the same table.
pub inline fn shuffle(
    comptime w: usize,
    lut: @Vector(w, u8),
    idx: @Vector(w, u8),
) @Vector(w, u8) {
    const V = @Vector(w, u8);

    if (comptime cpu.has(.x86, .avx))
        return asm (if (w == 64 and cpu.has(.x86, .avx512vbmi))
                "vpermb %[lut], %[idx], %[r]"
            else
                "vpshufb %[idx], %[lut], %[r]"
            : [r] "=x" (-> V),
            : [idx] "x" (idx),
              [lut] "x" (lut),
        );

    return asm ("pshufb %[idx], %[r]"
        : [r] "=x" (-> V),
        : [idx] "x" (idx),
          [lut] "0" (lut),
    );
}
