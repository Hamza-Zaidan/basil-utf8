// SPDX-License-Identifier: MIT

const std = @import("std");
const utf8 = @import("basil-utf8");
const oracle = @import("oracle.zig");

const ok = oracle.ok;
const eq = std.testing.expectEqual;
const V = utf8.Validator;

pub const capacity = 8449;

// Re-reading a byte would mask it again.
const Masked = struct {
    bytes: []u8,
    key: [4]u8,
    phase: usize,

    pos: usize = 0,

    pub fn load(
        self: *@This(),
        comptime w: usize,
        offset: usize,
    ) @Vector(w, u8) {
        if (offset != self.pos or
            w > self.bytes.len - self.pos)
        {
            @panic("overlapping, skipped or out-of-range load");
        }

        const block = self.bytes[offset..][0..w];

        for (block, 0..) |*b, i| {
            b.* ^= self.key[(self.phase + offset + i) % 4];
        }

        self.pos += w;

        return block.*;
    }
};

fn encode(
    out: []u8,
    plain: []const u8,
    key: [4]u8,
    phase: usize,
) void {
    for (out, plain, 0..) |*b, x, i| {
        b.* = x ^ key[(phase + i) & 3];
    }
}

fn checkFailure(v: *V) !void {
    var data = [_]u8{'a'};

    var src = Masked{
        .bytes = &data,
        .key = @splat(0),
        .phase = 0,
    };

    try std.testing.expectError(
        error.InvalidUTF8,
        v.updateSource(&src),
    );

    // A failed validator must not consume further input.
    try eq(@as(usize, 0), src.pos);

    try std.testing.expectError(
        error.InvalidUTF8,
        v.update(""),
    );

    try std.testing.expectError(
        error.InvalidUTF8,
        v.finish(),
    );

    v.reset();

    try v.update("👍");
    try v.finish();
}

pub fn check(
    plain: []const u8,
    key: [4]u8,
    phase: u2,
    sizes: []const u8,
) !void {
    const want = oracle.reference(plain);
    const complete = want == .ready;

    try eq(
        complete,
        std.unicode.utf8ValidateSlice(plain),
    );

    try eq(
        complete,
        ok(utf8.validate(plain)),
    );

    var buf: [capacity]u8 = undefined;

    const masked = buf[0..plain.len];

    encode(masked, plain, key, phase);

    var source = Masked{
        .bytes = masked,
        .key = key,
        .phase = phase,
    };

    try eq(
        complete,
        ok(utf8.validateSource(&source)),
    );

    try std.testing.expectEqualSlices(
        u8,
        plain[0..source.pos],
        masked[0..source.pos],
    );

    if (want != .bad)
        try eq(plain.len, source.pos);

    encode(masked, plain, key, phase);

    var a: V = .{};
    var b: V = .{};

    var i: usize = 0;
    var part: usize = 0;

    var state: oracle.State = .ready;

    while (i < plain.len) : (part += 1) {
        try a.update("");

        var empty = Masked{
            .bytes = masked[0..0],
            .key = key,
            .phase = phase,
        };

        try b.updateSource(&empty);

        const stride: usize = if (sizes.len == 0)
            plain.len
        else
            @as(usize, sizes[part % sizes.len]) + 1;

        const end = @min(plain.len, i + stride);

        for (plain[i..end]) |x| {
            state = state.next(x);
        }

        var src = Masked{
            .bytes = masked[i..end],
            .key = key,
            .phase = i + phase,
        };

        try eq(
            state != .bad,
            ok(a.update(plain[i..end])),
        );

        try eq(
            state != .bad,
            ok(b.updateSource(&src)),
        );

        try std.testing.expectEqualSlices(
            u8,
            plain[i..][0..src.pos],
            src.bytes[0..src.pos],
        );

        if (state == .bad)
            break;

        try eq(src.bytes.len, src.pos);

        i = end;
    }

    try eq(complete, ok(a.finish()));
    try eq(complete, ok(b.finish()));

    if (!complete) {
        try checkFailure(&a);
        try checkFailure(&b);
    } else {
        try std.testing.expectEqualSlices(
            u8,
            plain,
            masked,
        );
    }
}

test "in-place masked input, all four phases and sticky failures" {
    const patterns = [_][]const u8{
        "",
        "\x00",
        "مرحبا🌍a€é",

        "\xF4\x8F\xBF\xBF",
        "\xC2",
        "\xE0\xA0",
        "\xF0\x90\x80",

        "\xED\xA0\x80",
        "\xF4\x90\x80\x80",

        "\x80",
        "\xC0\x80",
        "\xF5",
        "\xE0\x9F\xBF",
        "\xF0\x8F\xBF\xBF",
    };

    for (patterns) |s| {
        for (0..4) |phase| {
            for (0..s.len + 1) |k| {
                try check(
                    s,
                    .{ 0, 128, 3, 255 },
                    @intCast(phase),
                    &.{ @intCast(k), 0, 1 },
                );
            }
        }
    }
}

test "every SIMD lane and tail length after ASCII and multibyte prefixes" {
    const w: usize = @max(16, utf8.simd.width);

    var buf: [12 * w + 8]u8 = @splat('A');

    const probes = [_][]const u8{
        "🌍",
        "\xE2\x82\xAC",
        "\x80",
        "\xC1\xBF",
        "\xED\xA0\x80",
        "\xF4\x90\x80\x80",
        "\xF0\x9F\x92",
    };

    for (0..w) |lane| {
        for (probes) |s| {
            const at = 8 * w + lane;

            @memcpy(buf[at..][0..s.len], s);

            try check(
                buf[0 .. at + s.len],
                @splat(0),
                @truncate(lane),
                &.{},
            );

            buf[0] = 0xC2;
            buf[1] = 0x80;

            try check(
                &buf,
                .{ 12, 56, 210, 83 },
                @truncate(lane),
                &.{ 62, 31, 0, 124 },
            );

            @memset(buf[0..2], 'A');
            @memset(buf[at..][0..s.len], 'A');
        }
    }
}

test "split a code point between independently masked frames" {
    const text = "A🌍€éZ";

    for (0..text.len + 1) |cut| {
        var v: V = .{};

        var buf: [text.len]u8 = undefined;

        const chunks = [_][]const u8{
            text[0..cut],
            text[cut..],
        };

        const keys = [_][4]u8{
            .{ 1, 2, 3, 4 },
            .{ 8, 7, 6, 5 },
        };

        for (chunks, keys) |s, key| {
            encode(buf[0..s.len], s, key, 0);

            var src = Masked{
                .bytes = buf[0..s.len],
                .key = key,
                .phase = 0,
            };

            try v.updateSource(&src);

            try eq(s.len, src.pos);

            try std.testing.expectEqualSlices(
                u8,
                s,
                src.bytes,
            );
        }

        try v.finish();
    }
}

test "random mask keys and multi-chunk schedules, including malformed input" {
    var rng = std.Random.DefaultPrng.init(0xBA511);

    const r = rng.random();

    var buf: [capacity]u8 = undefined;

    const pat = "a🌍中文مرحبا";

    for (0..512) |round| {
        var key: [4]u8 = undefined;
        var sizes: [13]u8 = undefined;

        r.bytes(&key);
        r.bytes(&sizes);

        const n = r.uintAtMost(
            usize,
            if (round % 32 == 0) capacity else 512,
        );

        const s = buf[0..n];

        for (s, 0..) |*b, j| {
            b.* = pat[j % pat.len];
        }

        if (s.len != 0 and round % 2 == 0)
            s[r.uintLessThan(usize, n)] = r.int(u8);

        try check(
            s,
            key,
            @truncate(round),
            &sizes,
        );
    }
}
