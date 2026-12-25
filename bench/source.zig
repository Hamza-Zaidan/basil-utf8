// SPDX-License-Identifier: MIT

const std = @import("std");
const utf8 = @import("basil-utf8");

export fn backend() [*:0]const u8 {
    return @tagName(utf8.simd.backend);
}

export fn width() usize {
    return utf8.simd.width;
}

export fn basil(p: [*]const u8, n: usize) bool {
    utf8.validate(p[0..n]) catch return false;
    return true;
}

export fn zig_std(p: [*]const u8, n: usize) bool {
    return std.unicode.utf8ValidateSlice(p[0..n]);
}

fn stream(p: [*]const u8, n: usize, comptime chunk: usize) bool {
    var v: utf8.Validator = .{};
    var rest = p[0..n];

    while (rest.len != 0) {
        const k = @min(chunk, rest.len);
        v.update(rest[0..k]) catch return false;
        rest = rest[k..];
    }

    v.finish() catch return false;
    return true;
}

export fn stream63(p: [*]const u8, n: usize) bool {
    return stream(p, n, 63);
}

export fn stream4096(p: [*]const u8, n: usize) bool {
    return stream(p, n, 4096);
}

/// Decode a WebSocket payload into a destination that may be
/// the same buffer as the input. Partial overlap is unsupported.
const Masked = struct {
    input: []const u8,
    bytes: []u8,
    key: [4]u8,
    start: usize,

    pub inline fn load(
        self: Masked,
        comptime w: usize,
        i: usize,
    ) @Vector(w, u8) {
        const phase = (self.start + i) & 3;
        const dst = self.bytes[i..][0..w];
        const src = self.input[i..][0..w];

        if (comptime w == 1) {
            const value = src[0] ^ self.key[phase];
            dst[0] = value;
            return .{value};
        }

        // Rotate the key to the first byte of this load.
        const twice = self.key ++ self.key;
        const word: u32 = @bitCast(twice[phase..][0..4].*);

        // Use exact width integer stores for short tails.
        if (comptime w == 4 or w == 8) {
            const U = if (w == 4) u32 else u64;

            const key: U = if (w == 4)
                word
            else
                @as(u64, word) * 0x100000001;

            const result = @as(U, @bitCast(src.*)) ^ key;

            dst.* = @bitCast(result);
            return @bitCast(result);
        }

        const mask: @Vector(w, u8) =
            @bitCast(@as(@Vector(w / 4, u32), @splat(word)));

        const decoded = @as(@Vector(w, u8), src.*) ^ mask;

        dst.* = decoded;
        return decoded;
    }
};

fn unmaskAndValidate(
    input: [*]const u8,
    out: [*]u8,
    n: usize,
    stride: usize,
    keys: ?[*]const u8,
    comptime use_fused: bool,
) bool {
    if (stride == 0) return false;

    var v: utf8.Validator = .{};
    var base: usize = 0;
    var frame: usize = 0;

    while (base < n) : (frame += 1) {
        const end = base + @min(n - base, stride);

        // Independent frames restart the key at offset zero.
        // Chunks within a single frame retain their running offset.
        const src = Masked{
            .input = input[base..end],
            .bytes = out[base..end],
            .key = if (keys) |k|
                k[frame * 4 ..][0..4].*
            else
                .{ 0x16, 0xd2, 0x38, 0x97 },
            .start = if (keys == null) base else 0,
        };

        if (use_fused) {
            v.updateSource(src) catch return false;
        } else {
            const w = utf8.simd.width;
            var offset: usize = 0;

            while (src.bytes.len - offset >= w) : (offset += w)
                _ = src.load(w, offset);

            comptime var tail = w / 2;

            inline while (tail >= 4) : (tail /= 2) {
                if (src.bytes.len - offset >= tail) {
                    _ = src.load(tail, offset);
                    offset += tail;
                }
            }

            while (offset < src.bytes.len) : (offset += 1)
                _ = src.load(1, offset);

            v.update(src.bytes) catch return false;
        }

        base = end;
    }

    v.finish() catch return false;
    return true;
}

// In place entry points for the differential tests.

export fn fused(p: [*]u8, n: usize, stride: usize) bool {
    return unmaskAndValidate(p, p, n, stride, null, true);
}

export fn separate(p: [*]u8, n: usize, stride: usize) bool {
    return unmaskAndValidate(p, p, n, stride, null, false);
}

// Google Benchmark supplies a separate destination and one key per frame.

export fn source_fused(
    input: [*]const u8,
    out: [*]u8,
    n: usize,
    frame: usize,
    keys: [*]const u8,
) bool {
    return unmaskAndValidate(input, out, n, frame, keys, true);
}

export fn source_separate(
    input: [*]const u8,
    out: [*]u8,
    n: usize,
    frame: usize,
    keys: [*]const u8,
) bool {
    return unmaskAndValidate(input, out, n, frame, keys, false);
}
