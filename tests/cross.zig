// SPDX-License-Identifier: MIT

const std = @import("std");
const builtin = @import("builtin");

const simd = @import("basil-utf8").simd;

test "report selected implementation" {
    std.debug.print(
        "BASIL {s} {s} {d}\n",
        .{
            @tagName(builtin.zig_backend),
            @tagName(simd.backend),
            simd.width,
        },
    );
}

test {
    _ = @import("root.zig");
}
