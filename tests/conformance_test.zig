// SPDX-License-Identifier: MIT

const std = @import("std");
const utf8 = @import("basil-utf8");

const V = utf8.Validator;

const expect = std.testing.expect;
const equal = std.testing.expectEqual;

fn ok(result: utf8.UTF8Error!void) bool {
    result catch return false;
    return true;
}

const State = enum {
    ready,

    one,
    two,
    three,

    e0,
    ed,
    f0,
    f4,

    bad,

    fn next(s: State, b: u8) State {
        if (s == .ready) {
            return switch (b) {
                0x00...0x7F => .ready,

                0xC2...0xDF => .one,

                0xE0 => .e0,
                0xED => .ed,

                0xE1...0xEC,
                0xEE...0xEF,
                => .two,

                0xF0 => .f0,
                0xF4 => .f4,

                0xF1...0xF3 => .three,

                else => .bad,
            };
        }

        if (b < 0x80 or b > 0xBF)
            return .bad;

        return switch (s) {
            .one => .ready,
            .two => .one,
            .three => .two,

            // Prevent overlong three byte encodings.
            .e0 => if (b >= 0xA0) .one else .bad,

            // Reject UTF-16 surrogate code points.
            .ed => if (b <= 0x9F) .one else .bad,

            // Prevent overlong four byte encodings.
            .f0 => if (b >= 0x90) .two else .bad,

            // Reject values above U+10FFFF.
            .f4 => if (b <= 0x8F) .two else .bad,

            else => .bad,
        };
    }
};

fn reference(bytes: []const u8) State {
    var state: State = .ready;

    for (bytes) |b| {
        state = state.next(b);

        if (state == .bad)
            break;
    }

    return state;
}

test "exhaustive one-shot UTF-8, lengths 0 to 4" {
    const counts = [_]u64{
        1,
        128,
        18_304,
        2_650_112,
        383_270_912,
    };

    std.debug.print(
        "backend={s} width={d}\n",
        .{
            @tagName(utf8.simd.backend),
            utf8.simd.width,
        },
    );

    inline for (counts, 0..) |count, n| {
        var buf: [4]u8 = undefined;

        var good: u64 = 0;
        var i: u64 = 0;

        const limit = @as(u64, 1) << (8 * n);

        while (i < limit) : (i += 1) {
            std.mem.writeInt(
                u32,
                &buf,
                @intCast(i),
                .little,
            );

            const s = buf[0..n];

            const want = reference(s) == .ready;

            if (ok(utf8.validate(s)) != want or
                std.unicode.utf8ValidateSlice(s) != want)
            {
                std.debug.print(
                    "mismatch {x} expected {}\n",
                    .{ s, want },
                );

                return error.Mismatch;
            }

            good += @intFromBool(want);
        }

        try equal(count, good);

        std.debug.print(
            "len={d} passed={d} valid={d}\n",
            .{ n, i, good },
        );
    }
}

fn transitions(
    buf: *[4]u8,
    n: usize,
    state: State,
) !u64 {
    var cases: u64 = 0;

    for (0..256) |b| {
        buf[n] = @intCast(b);

        const next = state.next(buf[n]);
        const s = buf[0 .. n + 1];

        const plans = @as(usize, 1) << @intCast(n);

        for (0..plans) |mask| {
            var v: V = .{};
            var start: usize = 0;

            for (0..n) |j| {
                if (mask & (@as(usize, 1) << @intCast(j)) == 0)
                    continue;

                try v.update(s[start .. j + 1]);

                try v.update("");

                start = j + 1;
            }

            const prefix = ok(v.update(s[start..]));
            const complete = ok(v.finish());

            if (prefix != (next != .bad) or
                complete != (next == .ready))
            {
                std.debug.print(
                    "prefix={x} split_mask={d} state={s}\n",
                    .{
                        s,
                        mask,
                        @tagName(next),
                    },
                );

                return error.Mismatch;
            }

            cases += 1;
        }

        if (next != .ready and next != .bad)
            cases += try transitions(buf, n + 1, next);
    }

    return cases;
}

test "streaming every legal unfinished character plus every next byte" {
    var buf: [4]u8 = undefined;

    try equal(
        @as(u64, 34_825_984),
        try transitions(&buf, 0, .ready),
    );
}

fn compare(s: []const u8, cut: usize) !void {
    const want = reference(s);
    const complete = want == .ready;

    var v: V = .{};

    const a = ok(v.update(s[0..cut]));
    const b = ok(v.update(s[cut..]));

    if (a != (reference(s[0..cut]) != .bad) or
        b != (want != .bad) or
        ok(v.finish()) != complete or
        ok(utf8.validate(s)) != complete or
        std.unicode.utf8ValidateSlice(s) != complete)
    {
        std.debug.print(
            "len={d} cut={d} bytes={x}\n",
            .{ s.len, cut, s },
        );

        return error.Mismatch;
    }
}

test "vectors, ASCII fast paths, checkpoints, alignment and truncation" {
    var buf: [9000]u8 align(64) = undefined;

    const w = utf8.simd.width;

    const probes = [_][]const u8{
        "\x00",
        "\x7F",

        "\xC2\x80",
        "\xDF\xBF",

        "\xE0\xA0\x80",
        "\xED\x9F\xBF",
        "\xEF\xBB\xBF",
        "\xEF\xBF\xBF",

        "\xF0\x90\x80\x80",
        "\xF4\x8F\xBF\xBF",

        "\x80",
        "\xC0\xAF",
        "\xE0\x9F\xBF",
        "\xED\xA0\x80",
        "\xF0\x8F\xBF\xBF",
        "\xF4\x90\x80\x80",
        "\xF5\x80\x80\x80",
        "\xFF",

        "\xE2",
        "\xF0\x90\x80",
    };

    for (0..64) |off| {
        for ([_]usize{
            4,
            8,
            16,
            32,
            64,
            128,
            256,
            4096,
            4096 + 4 * w,
            8192 + 4 * w,
        }) |edge| {
            const s = buf[off..][0 .. edge + 4 * w + 7];

            @memset(s, 'a');

            for (probes) |p| {
                for (0..p.len + 1) |k| {
                    const window = s[edge - k ..][0..p.len];

                    @memcpy(window, p);

                    try compare(s, edge);

                    try compare(
                        s[0..edge],
                        edge - k,
                    );

                    @memset(window, 'a');
                }
            }
        }
    }
}

test "100000 differential mutations and random splits" {
    var prng = std.Random.DefaultPrng.init(0xBA511);

    const r = prng.random();

    var buf: [8500]u8 = undefined;

    const pat = "مرحبا💡hello中文\x00é";

    for (0..100_000) |i| {
        const n = r.uintLessThan(
            usize,
            if (i % 31 == 0) buf.len else 521,
        );

        const s = buf[0..n];

        for (s, 0..) |*b, j| {
            b.* = pat[j % pat.len];
        }

        if (n != 0 and i % 3 != 0) {
            const pos = r.uintLessThan(usize, n);

            r.bytes(
                s[pos..][0..@min(
                    n - pos,
                    1 + r.uintLessThan(usize, 6),
                )],
            );
        }

        try compare(
            s,
            r.uintAtMost(usize, n),
        );
    }
}

test "guard pages around input on Linux" {
    if (@import("builtin").os.tag != .linux)
        return error.SkipZigTest;

    const page = std.heap.pageSize();

    const mem = try std.posix.mmap(
        null,
        5 * page,
        .{},
        .{
            .TYPE = .PRIVATE,
            .ANONYMOUS = true,
        },
        -1,
        0,
    );

    defer std.posix.munmap(mem);

    const buf = mem[page .. 4 * page];

    try expect(std.os.linux.mprotect(
        buf.ptr,
        buf.len,
        .{
            .READ = true,
            .WRITE = true,
        },
    ) == 0);

    const pat = "a💡€é";

    for (buf, 0..) |*b, i| {
        b.* = pat[i % pat.len];
    }

    try expect(std.os.linux.mprotect(
        buf.ptr,
        buf.len,
        .{ .READ = true },
    ) == 0);

    for (0..@min(buf.len, 8449) + 1) |n| {
        try compare(buf[0..n], n / 2);

        try compare(buf[buf.len - n ..], n / 2);
    }
}

test "custom source reads each byte once across masked updates" {
    const key = [4]u8{ 11, 79, 143, 230 };

    const Source = struct {
        bytes: []const u8,
        base: usize,
        pos: usize = 0,

        pub fn load(
            self: *@This(),
            comptime w: usize,
            i: usize,
        ) @Vector(w, u8) {
            if (i != self.pos or i + w > self.bytes.len)
                @panic("bad load");

            self.pos += w;

            var block = self.bytes[i..][0..w].*;

            for (&block, 0..) |*b, j| {
                b.* ^= key[(self.base + i + j) % 4];
            }

            return block;
        }
    };

    const text = "A🌍€é";

    var data: [text.len * 900]u8 = undefined;

    for (&data, 0..) |*b, i| {
        b.* = text[i % text.len] ^ key[i % 4];
    }

    for ([_]usize{
        1,
        3,
        4,
        15,
        31,
        63,
        125,
        4097,
        data.len,
    }) |size| {
        var v: V = .{};
        var i: usize = 0;

        while (i < data.len) : (i += size) {
            var src = Source{
                .bytes = data[i..@min(i + size, data.len)],
                .base = i,
            };

            try v.updateSource(&src);

            try equal(src.bytes.len, src.pos);
        }

        try v.finish();
    }
}
