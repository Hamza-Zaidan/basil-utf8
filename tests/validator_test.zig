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
