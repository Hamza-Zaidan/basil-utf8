// SPDX-License-Identifier: MIT

//! UTF-8 validation for complete and fragmented input.
//!
//! Supports compile-time SIMD selection, incremental validation
//! and custom sources that transform bytes during validation.
//!
//! The validator performs no heap allocations.

const std = @import("std");
const simd = @import("simd.zig");

/// Returned when the input contains malformed UTF-8 or ends
/// with an incomplete UTF-8 sequence.
pub const UTF8Error = error{InvalidUTF8};

const W = simd.width;

const check_bytes: usize = 4096;

comptime {
    if (W != 1 and (W < 4 or //
        !std.math.isPowerOfTwo(W) or
        check_bytes % W != 0 //
    )) {
        @compileError("Invalid SIMD width");
    }
}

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

inline fn invalidLead(b: u8) bool {
    return b == 0xC0 or
        b == 0xC1 or
        b >= 0xF5;
}

inline fn incomplete(tail: [3]u8) bool {
    return tail[2] >= 0xC0 or
        tail[1] >= 0xE0 or
        tail[0] >= 0xF0;
}

inline fn kernel(
    comptime w: usize,
    current: @Vector(w, u8),
    previous: @Vector(w, u8),
) @Vector(w, u8) {
    const V = @Vector(w, u8);
    const four: @Vector(w, u3) = @splat(4);

    const p1 = std.simd.mergeShift(previous, current, w - 1);
    const p2 = std.simd.mergeShift(previous, current, w - 2);
    const p3 = std.simd.mergeShift(previous, current, w - 3);

    //Detect Illegal adjacent byte combinations
    const special = simd.lookup(w, previous_high, p1 >> four) &
        simd.lookup(w, previous_low, p1) &
        simd.lookup(w, current_high, current >> four);

    // Saturating subtraction places continuation
    // requirements directly into the high bit
    const demand = (p2 -| @as(V, @splat(0x60))) |
        (p3 -| @as(V, @splat(0x70)));

    return special ^ (demand & @as(V, @splat(0x80)));
}

const Slice = struct {
    bytes: []const u8,

    inline fn load(
        self: Slice,
        comptime w: usize,
        offset: usize,
    ) @Vector(w, u8) {
        return self.bytes[offset..][0..w].*;
    }
};

/// Validates a complete UTF-8 byte sequence.
///
/// Accepts empty input and embedded null bytes.
///
/// Returns `error.InvalidUTF8` if the input is malformed
/// or ends with an incomplete sequence.
pub fn validate(bytes: []const u8) UTF8Error!void {
    return validateSource(Slice{
        .bytes = bytes,
    });
}

/// Validates a complete UTF-8 sequence from a custom source.
///
/// The source must expose `bytes.len` and a public method
/// with the following signature:
///
///     fn load(self: Self, comptime w: usize, offset: usize)
///         @Vector(w, u8)
///
/// `load` must return the bytes to validate starting at
/// the requested offset.
///
/// Source transformations may have partially completed
/// when validation fails.
pub fn validateSource(source: anytype) UTF8Error!void {
    if (incomplete(try scan(source, @splat(0))))
        return error.InvalidUTF8;
}

/// Incrementally validates a UTF-8 byte sequence.
///
/// Multibyte characters may span consecutive updates.
///
/// Call `finish` after the final update to detect
/// incomplete sequences.
///
/// A validation failure persists until `reset` is called.
///
/// Initialize with `.{}`.
pub const Validator = struct {
    tail: [3]u8 = @splat(0),
    failed: bool = false,

    /// Clears the validation state, including any previous
    /// failure or incomplete sequence.
    pub fn reset(self: *Validator) void {
        self.* = .{};
    }

    /// Validates the next chunk of a UTF-8 sequence.
    ///
    /// An incomplete sequence at the end of the chunk is
    /// preserved for the next update.
    ///
    /// Empty chunks are accepted.
    ///
    /// Returns `error.InvalidUTF8` if malformed input is
    /// detected or a previous update failed.
    pub fn update(
        self: *Validator,
        bytes: []const u8,
    ) UTF8Error!void {
        return self.updateSource(Slice{
            .bytes = bytes,
        });
    }

    /// Validates the next chunk from a custom source.
    ///
    /// Uses the same source interface as `validateSource`.
    ///
    /// Each byte is loaded exactly once, in increasing offset
    /// order, during a successful update.
    ///
    /// This allows transformations such as WebSocket unmasking
    /// to share a single traversal with UTF-8 validation.
    ///
    /// A failed update may leave partially transformed output.
    pub fn updateSource(
        self: *Validator,
        source: anytype,
    ) UTF8Error!void {
        if (self.failed)
            return error.InvalidUTF8;

        const tail = scan(source, self.tail) catch
            return self.fail();

        if (invalidLead(tail[2]))
            return self.fail();

        self.tail = tail;
    }

    /// Checks whether the accumulated input forms a complete
    /// UTF-8 sequence.
    ///
    /// Returns `error.InvalidUTF8` if an incomplete sequence
    /// remains or validation previously failed.
    ///
    /// Does not reset the validator.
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
    const len = source.bytes.len;

    var tail = initial;
    var i: usize = 0;

    if (comptime W != 1) {
        const V = @Vector(W, u8);

        const high: V = @splat(0x80);

        // Detect unfinished sequences immediately before
        // an ASCII block using one saturating subtraction
        const limits: V =
            @as([W - 3]u8, @splat(0xFF)) ++
            [_]u8{ 0xEF, 0xDF, 0xBF };

        var prev: V =
            @as([W - 3]u8, @splat(0)) ++ initial;

        const end = len - len % W;

        // Consume the initial ASCII run
        while (end - i >= 4 * W) {
            const a: V = source.load(W, i);
            const b: V = source.load(W, i + W);
            const c: V = source.load(W, i + 2 * W);
            const d: V = source.load(W, i + 3 * W);

            const history = prev;

            prev = d;
            i += 4 * W;

            if (@reduce(.Or, (a | b | c | d) >= high)) {
                const first =
                    kernel(W, a, history) |
                    kernel(W, b, a) |
                    kernel(W, c, b) |
                    kernel(W, d, c);

                if (@reduce(.Or, first) != 0)
                    return error.InvalidUTF8;

                break;
            }

            // Only the incoming stream state can contain
            // an unfinished sequence during the ASCII run
            if (i == 4 * W and incomplete(initial))
                return error.InvalidUTF8;
        }
        while (i < end) {
            const stop = i + @min(end - i, check_bytes);

            var bad: V = @splat(0);

            while (stop - i >= 4 * W) : (i += 4 * W) {
                const a: V = source.load(W, i);
                const b: V = source.load(W, i + W);
                const c: V = source.load(W, i + 2 * W);
                const d: V = source.load(W, i + 3 * W);

                if (@reduce(.Or, (a | b | c | d) >= high)) {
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

            while (i < stop) : (i += W) {
                const v: V = source.load(W, i);

                bad |= if (@reduce(.Or, v >= high))
                    kernel(W, v, prev)
                else
                    prev -| limits;

                prev = v;
            }

            if (@reduce(.Or, bad) != 0)
                return error.InvalidUTF8;
        }

        tail = std.simd.extract(prev, W - 3, 3);

        comptime var w: usize = W / 2;

        inline while (w >= 4) : (w /= 2) {
            if (len & w != 0) {
                const T = @Vector(w, u8);

                const chunk: T = source.load(w, i);

                if (@reduce(
                    .Or,
                    chunk >= @as(T, @splat(0x80)),
                )) {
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
