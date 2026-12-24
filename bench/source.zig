// SPDX-License-Identifier: MIT

const std = @import("std");
const utf8 = @import("basil-utf8");

const W = utf8.simd.width;

export fn source_backend() [*:0]const u8 {
    return @tagName(utf8.simd.backend);
}

export fn source_width() usize {
    return W;
}

const Frame = struct {
    bytes: []const u8,
    out: []u8,
    key: [4]u8,

    pub inline fn load(
        self: Frame,
        comptime w: usize,
        i: usize,
    ) @Vector(w, u8) {
        const V = @Vector(w, u8);

        const x: V = self.bytes[i..][0..w].*;

        const k = self.key ++ self.key;
        const phase = i & 3;

        const mask: V = if (w < 4)
            k[phase..][0..w].*
        else
            std.simd.repeat(
                w,
                @as(
                    @Vector(4, u8),
                    k[phase..][0..4].*,
                ),
            );

        const result = x ^ mask;

        self.out[i..][0..w].* = result;

        return result;
    }

    fn unmask(self: Frame) void {
        var i: usize = 0;

        while (self.bytes.len - i >= W) : (i += W)
            _ = self.load(W, i);

        comptime var w = W / 2;

        inline while (w >= 4) : (w /= 2) {
            if (self.bytes.len - i >= w) {
                _ = self.load(w, i);
                i += w;
            }
        }

        while (i < self.bytes.len) : (i += 1)
            _ = self.load(1, i);
    }
};

fn run(
    comptime fuse: bool,
    src: [*]const u8,
    dst: [*]u8,
    n: usize,
    size: usize,
    keys: [*]const u8,
) bool {
    if (size == 0)
        return false;

    var v: utf8.Validator = .{};

    var i: usize = 0;
    var k: usize = 0;

    while (i < n) : (k += 4) {
        const end = i + @min(n - i, size);

        const f = Frame{
            .bytes = src[i..end],
            .out = dst[i..end],
            .key = keys[k..][0..4].*,
        };

        if (fuse) {
            v.updateSource(f) catch return false;
        } else {
            f.unmask();
            v.update(f.out) catch return false;
        }

        i = end;
    }

    v.finish() catch return false;

    return true;
}

export fn fused(
    p: [*]const u8,
    q: [*]u8,
    n: usize,
    size: usize,
    keys: [*]const u8,
) bool {
    return run(true, p, q, n, size, keys);
}

export fn separate(
    p: [*]const u8,
    q: [*]u8,
    n: usize,
    size: usize,
    keys: [*]const u8,
) bool {
    return run(false, p, q, n, size, keys);
}

export fn pure_validate(
    p: [*]const u8,
    n: usize,
) bool {
    var v: utf8.Validator = .{};
    v.update(p[0..n]) catch return false;
    v.finish() catch return false;
    return true;
}
