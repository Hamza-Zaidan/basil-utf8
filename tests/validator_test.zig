// SPDX-License-Identifier: MIT

const std = @import("std");
const utf8 = @import("basil-utf8");

const expectError = std.testing.expectError;

test "complete input" {
    try utf8.validate("Hello مرحبا 🌍");

    try expectError(
        error.InvalidUTF8,
        utf8.validate("\xC0\x80"),
    );

    try expectError(
        error.InvalidUTF8,
        utf8.validate("\xED\xA0\x80"),
    );

    try expectError(
        error.InvalidUTF8,
        utf8.validate("\xF4\x90\x80\x80"),
    );
}

test "split sequence, truncation, and reset" {
    var v: utf8.Validator = .{};

    try v.update("\xF0\x9F");

    try expectError(error.InvalidUTF8, v.finish());
    try expectError(error.InvalidUTF8, v.update("\x98\x80"));

    v.reset();

    try v.update("\xF0\x9F");
    try v.update("\x98\x80");

    try v.finish();
}

test "ASCII cannot complete a pending sequence" {
    var v: utf8.Validator = .{};

    try v.update("\xE2");

    const ascii: [256]u8 = @splat('a');

    try expectError(
        error.InvalidUTF8,
        v.update(&ascii),
    );
}
test "short slices match Zig at every byte and vector boundary" {
    const pattern = "Aé€🌍";

    const probes = [_]u8{
        0x00, 0x7f, 0x80, 0x8f,
        0x90, 0x9f, 0xa0, 0xbf,
        0xc0, 0xc2, 0xe0, 0xed,
        0xf0, 0xf4, 0xf5, 0xff,
    };

    var buf: [260]u8 = undefined;

    for (0..buf.len + 1) |n| {
        const s = buf[0..n];
        const end = n - n % pattern.len;

        for (s[0..end], 0..) |*b, i|
            b.* = pattern[i % pattern.len];

        @memset(s[end..], 'a');
        try utf8.validate(s);

        for (s) |*b| {
            const original = b.*;

            for (probes) |probe| {
                b.* = probe;

                const ok = if (utf8.validate(s)) true else |_| false;

                try std.testing.expectEqual(
                    std.unicode.utf8ValidateSlice(s),
                    ok,
                );
            }

            b.* = original;
        }
    }
}
