// SPDX-License-Identifier: MIT

//! UTF-8 validation for complete inputs, streams and custom sources.
//!
//! SIMD validation uses the lookup algorithm described by
//! John Keiser and Daniel Lemire.
//!
//! No heap allocation is required.

const std = @import("std");
const builtin = @import("builtin");

const simd = @import("simd.zig");
const x86 = @import("x86.zig");

/// Returned for malformed or incomplete UTF-8.
pub const UTF8Error = error{InvalidUTF8};

const W = simd.width;
const self_hosted = builtin.zig_backend == .stage2_x86_64;

// Maximum number of bytes between accumulated error checks.
const check_bytes: usize = 4096;

comptime {
    if (W != 1 and
        (W < 4 or
            !std.math.isPowerOfTwo(W) or
            check_bytes % W != 0))
    {
        @compileError("Invalid SIMD width");
    }
}

// The intersection of these three lookup tables identifies
// invalid adjacent byte combinations and continuation pairs.

const previous_high = [16]u8{
    0x02, 0x02, 0x02, 0x02,
    0x02, 0x02, 0x02, 0x02,
    0x80, 0x80, 0x80, 0x80,
    0x21, 0x01, 0x15, 0x49,
};

const previous_low = [16]u8{
    0xE7, 0xA3, 0x83, 0x83,
    0x8B, 0xCB, 0xCB, 0xCB,
    0xCB, 0xCB, 0xCB, 0xCB,
    0xCB, 0xDB, 0xCB, 0xCB,
};

const current_high = [16]u8{
    0x01, 0x01, 0x01, 0x01,
    0x01, 0x01, 0x01, 0x01,
    0xE6, 0xAE, 0xBA, 0xBA,
    0x01, 0x01, 0x01, 0x01,
};

// These bytes cannot begin a valid UTF-8 sequence.
inline fn invalidLead(b: u8) bool {
    return b == 0xC0 or b == 0xC1 or b >= 0xF5;
}

// Determine whether the previous three bytes require
// at least one additional continuation byte.
inline fn incomplete(tail: [3]u8) bool {
    return tail[2] >= 0xC0 or
        tail[1] >= 0xE0 or
        tail[0] >= 0xF0;
}

// Return zero when every byte is ASCII.
//
// The self-hosted x86 backend can consume the movemask
// result directly without materializing a Boolean.
inline fn asciiTest(
    comptime w: usize,
    bytes: @Vector(w, u8),
) u32 {
    if (comptime self_hosted and w >= 16)
        return x86.highBits(w, bytes);

    return @intFromBool(
        @reduce(.Or, bytes >= @as(@Vector(w, u8), @splat(0x80))),
    );
}

// Construct the previous three byte vectors.
//
// AVX2 requires one cross-lane permutation. All three
// alignment operations share its result.
inline fn kernel(
    comptime w: usize,
    current: @Vector(w, u8),
    previous: @Vector(w, u8),
) @Vector(w, u8) {
    const fast = self_hosted and w >= 16;

    const left = if (fast)
        x86.adjacent(w, previous, current)
    else
        previous;

    const p1 = if (fast)
        x86.alignBytes(w, 1, left, current)
    else
        std.simd.mergeShift(previous, current, w - 1);

    const p2 = if (fast)
        x86.alignBytes(w, 2, left, current)
    else
        std.simd.mergeShift(previous, current, w - 2);

    const p3 = if (fast)
        x86.alignBytes(w, 3, left, current)
    else
        std.simd.mergeShift(previous, current, w - 3);

    return classify(w, current, p1, p2, p3);
}

// Validate each byte using its three preceding bytes.
//
// A nonzero result in any lane indicates malformed UTF-8.
inline fn classify(
    comptime w: usize,
    current: @Vector(w, u8),
    p1: @Vector(w, u8),
    p2: @Vector(w, u8),
    p3: @Vector(w, u8),
) @Vector(w, u8) {
    const V = @Vector(w, u8);
    const four: @Vector(w, u3) = @splat(4);

    const special = if (self_hosted and w >= 16)
        x86.lookup(w, previous_high, p1, true) &
            x86.lookup(w, previous_low, p1, false) &
            x86.lookup(w, current_high, current, true)
    else
        simd.lookup(w, previous_high, p1 >> four) &
            simd.lookup(w, previous_low, p1) &
            simd.lookup(w, current_high, current >> four);

    // Saturating subtraction sets the high bit exactly
    // when p2 >= 0xE0 or p3 >= 0xF0.
    const demand = (p2 -| @as(V, @splat(0x60))) |
        (p3 -| @as(V, @splat(0x70)));

    return special ^ (demand & @as(V, @splat(0x80)));
}

// Ordinary slices are immutable and may safely be read again.
// Custom sources can have side effects and must be consumed once.
const Slice = struct {
    bytes: []const u8,

    inline fn load(
        self: Slice,
        comptime w: usize,
        offset: usize,
    ) @Vector(w, u8) {
        const p = self.bytes[offset..][0..w];

        if (comptime self_hosted and w >= 16)
            return @as(
                *align(1) const @Vector(w, u8),
                @ptrCast(p),
            ).*;

        return p.*;
    }
};

/// Validate a complete UTF-8 slice. Empty input is valid.
pub fn validate(bytes: []const u8) UTF8Error!void {
    const s = Slice{ .bytes = bytes };

    if (comptime simd.backend == .x86 and !self_hosted) {
        const n = bytes.len;

        if (n >= W and n <= 4 * W) {
            // The final vector needs three preceding bytes unless
            // the first vector already covers the entire input.
            if (n == W or n >= W + 3)
                return shortSlice(W, s);

            // At W + 1 and W + 2, a narrower vector leaves room
            // for the history loads without reading before the slice.
            if (W > 16)
                return shortSlice(W / 2, s);
        }

        if (W > 16 and n < W and (n == 16 or n >= 19))
            return shortSlice(16, s);
    }

    return validateSource(s);
}

// Covers one to four vectors. The last vector ends exactly at EOF.
// Overlap is safe here because Slice has no load side effects.
inline fn shortSlice(comptime w: usize, s: Slice) UTF8Error!void {
    const V = @Vector(w, u8);
    const n = s.bytes.len;
    const last = n - w;

    const a = s.load(w, 0);
    const d = s.load(w, last);
    const b: V = if (n > 2 * w) s.load(w, w) else @splat(0);
    const c: V = if (n > 3 * w) s.load(w, 2 * w) else @splat(0);

    // One high bit test covers the entire slice.
    if (asciiTest(w, (a | d) | (b | c)) == 0)
        return;

    var bad = kernel(w, a, @splat(0));

    if (n > 2 * w) bad |= kernel(w, b, a);
    if (n > 3 * w) bad |= kernel(w, c, b);

    // The final vector may overlap an earlier one. Obtain its
    // actual preceding bytes directly from the original slice.
    if (n > w) {
        bad |= classify(
            w,
            d,
            s.load(w, last - 1),
            s.load(w, last - 2),
            s.load(w, last - 3),
        );
    }

    if (@reduce(.Or, bad) != 0 or incomplete(s.bytes[n - 3 ..][0..3].*))
        return error.InvalidUTF8;
}

/// Validates a complete UTF-8 sequence supplied by a custom source.
///
/// The source must expose `bytes.len` and a public `load` method.
///
/// See `Validator.updateSource` for the source contract.
pub fn validateSource(source: anytype) UTF8Error!void {
    if (incomplete(try scan(source, @splat(0))))
        return error.InvalidUTF8;
}

/// Incremental UTF-8 validator.
///
/// Preserves up to three preceding bytes between updates,
/// allowing sequences to span arbitrary chunk boundaries.
///
/// Call `finish` after processing the complete message.
pub const Validator = struct {
    tail: [3]u8 = @splat(0),
    failed: bool = false,

    /// Discards all validation state, including previous errors.
    pub fn reset(self: *Validator) void {
        self.* = .{};
    }

    /// Processes the next chunk of UTF-8 input.
    ///
    /// A chunk may end partway through a valid sequence.
    pub fn update(
        self: *Validator,
        bytes: []const u8,
    ) UTF8Error!void {
        return self.updateSource(Slice{
            .bytes = bytes,
        });
    }

    /// Processes the next chunk supplied by a custom source.
    ///
    /// The source must provide `bytes.len` and a public method
    /// with the following signature:
    ///
    ///     load(self, comptime w: usize, offset: usize) @Vector(w, u8)
    ///
    /// Successful validation consumes each byte exactly once
    /// in increasing offset order.
    ///
    /// On failure, transformations may have partially completed.
    /// Further updates fail until `reset` is called.
    pub fn updateSource(
        self: *Validator,
        source: anytype,
    ) UTF8Error!void {
        if (self.failed)
            return error.InvalidUTF8;

        const tail = scan(source, self.tail) catch
            return self.fail();

        // An invalid lead byte at the end of an update
        // cannot be repaired by subsequent input.
        if (invalidLead(tail[2]))
            return self.fail();

        self.tail = tail;
    }

    /// Completes validation and rejects unfinished sequences.
    ///
    /// Validation failures persist until `reset` is called.
    pub fn finish(self: *Validator) UTF8Error!void {
        if (self.failed or incomplete(self.tail))
            return self.fail();
    }

    inline fn fail(self: *Validator) UTF8Error {
        self.failed = true;
        return error.InvalidUTF8;
    }
};

inline fn scan(
    source: anytype,
    initial: [3]u8,
) UTF8Error![3]u8 {
    @setEvalBranchQuota(10_000);

    const len = source.bytes.len;

    var tail = initial;
    var i: usize = 0;

    if (comptime W != 1) {
        const V = @Vector(W, u8);

        // Detect unfinished sequences immediately before an
        // ASCII block with one saturating subtraction.
        const limits: V =
            @as([W - 3]u8, @splat(0xFF)) ++
            [_]u8{ 0xEF, 0xDF, 0xBF };

        var prev: V =
            @as([W - 3]u8, @splat(0)) ++ initial;

        const end = len - len % W;

        // Consume the initial ASCII run four vectors at a time.
        //
        // Only the incoming stream state can contain an
        // unfinished sequence during this run.
        while (end - i >= 4 * W) {
            const a: V = source.load(W, i);
            const b: V = source.load(W, i + W);
            const c: V = source.load(W, i + 2 * W);
            const d: V = source.load(W, i + 3 * W);

            const history = prev;

            prev = d;
            i += 4 * W;

            if (asciiTest(W, a | b | c | d) != 0) {
                // Reuse the vectors already loaded.
                // Custom sources must never be loaded twice.
                const first =
                    kernel(W, a, history) |
                    kernel(W, b, a) |
                    kernel(W, c, b) |
                    kernel(W, d, c);

                if (@reduce(.Or, first) != 0)
                    return error.InvalidUTF8;

                break;
            }

            if (i == 4 * W and incomplete(initial))
                return error.InvalidUTF8;
        }

        // Accumulate errors across consecutive vectors.
        // Periodic reductions bound work on malformed input.
        while (i < end) {
            const stop = i + @min(end - i, check_bytes);

            var bad: V = @splat(0);

            while (stop - i >= 4 * W) : (i += 4 * W) {
                const a: V = source.load(W, i);
                const b: V = source.load(W, i + W);
                const c: V = source.load(W, i + 2 * W);
                const d: V = source.load(W, i + 3 * W);

                if (asciiTest(W, a | b | c | d) != 0) {
                    bad |=
                        kernel(W, a, prev) |
                        kernel(W, b, a) |
                        kernel(W, c, b) |
                        kernel(W, d, c);
                } else {
                    bad |= prev -| limits;
                }

                prev = d;
            }

            // Process the remaining complete vectors.
            while (i < stop) : (i += W) {
                const v: V = source.load(W, i);

                bad |= if (asciiTest(W, v) != 0)
                    kernel(W, v, prev)
                else
                    prev -| limits;

                prev = v;
            }

            if (@reduce(.Or, bad) != 0)
                return error.InvalidUTF8;
        }

        // Ordinary slices allow overlapping reads.
        //
        // Position one full vector at the end of the input
        // instead of repeatedly reducing smaller vectors.
        //
        // At least one complete vector has already been
        // validated, and at least four bytes remain.
        // These conditions keep all history loads in bounds.
        if (comptime @TypeOf(source) == Slice) {
            if (i != 0 and len - i >= 4) {
                const at = len - W;

                const last = source.load(W, at);

                if (asciiTest(W, last) != 0) {
                    const bad = classify(
                        W,
                        last,
                        source.load(W, at - 1),
                        source.load(W, at - 2),
                        source.load(W, at - 3),
                    );

                    if (@reduce(.Or, bad) != 0)
                        return error.InvalidUTF8;
                }

                // An entirely ASCII final vector overlaps
                // at least one previously validated byte.
                // No pending sequence can cross that overlap.
                return source.bytes[len - 3 ..][0..3].*;
            }
        }

        tail = std.simd.extract(prev, W - 3, 3);

        // Process short inputs and custom sources using
        // non-overlapping power-of-two loads.
        comptime var w: usize = W / 2;

        inline while (w >= 4) : (w /= 2) {
            if (len & w != 0) {
                const T = @Vector(w, u8);

                const chunk: T = source.load(w, i);

                if (asciiTest(w, chunk) != 0) {
                    const history: T =
                        @as([w - 3]u8, @splat(0)) ++ tail;

                    if (@reduce(
                        .Or,
                        kernel(w, chunk, history),
                    ) != 0)
                        return error.InvalidUTF8;
                } else if (incomplete(tail)) {
                    return error.InvalidUTF8;
                }

                tail = std.simd.extract(chunk, w - 3, 3);
                i += w;
            }
        }
    }

    // Scalar fallback and the final zero to three bytes.
    for (i..len) |j| {
        const block: @Vector(1, u8) = source.load(1, j);

        const b = block[0];
        const p1 = tail[2];

        const pair =
            previous_high[p1 >> 4] &
            previous_low[p1 & 15] &
            current_high[b >> 4];

        const expected: u8 =
            if (tail[1] >= 0xE0 or tail[0] >= 0xF0)
                0x80
            else
                0;

        if (pair != expected)
            return error.InvalidUTF8;

        tail = .{
            tail[1],
            p1,
            b,
        };
    }

    return tail;
}
