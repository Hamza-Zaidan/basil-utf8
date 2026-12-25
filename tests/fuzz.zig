// SPDX-License-Identifier: MIT

const std = @import("std");
const stream = @import("stream.zig");

test "fuzz masked streaming against RFC 3629 and Zig std" {
    try std.testing.fuzz({}, exercise, .{});
}

fn exercise(
    _: void,
    smith: *std.testing.Smith,
) !void {
    var key: [4]u8 = undefined;
    var sizes: [8]u8 = undefined;

    smith.bytes(&key);
    smith.bytes(&sizes);

    const phase = smith.value(u2);

    var buf: [stream.capacity]u8 = undefined;

    const n = smith.slice(&buf);

    try stream.check(
        buf[0..n],
        key,
        phase,
        &sizes,
    );

    // Random binary input frequently fails immediately.
    // Force the fuzzer into later SIMD blocks by replacing
    // a prefix with valid ASCII.
    if (n > 0) {
        const cut = smith.valueRangeAtMost(
            u32,
            0,
            n - 1,
        );

        @memset(buf[0..cut], 'a');

        try stream.check(
            buf[0..n],
            key,
            phase,
            &sizes,
        );
    }
}
