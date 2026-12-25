// SPDX-License-Identifier: MIT

const utf8 = @import("basil-utf8");

pub fn ok(result: utf8.UTF8Error!void) bool {
    result catch return false;
    return true;
}

// Unicode Standard Table 3-7.
// RFC 3629, Section 4.
pub const State = enum {
    ready,

    one,
    two,
    three,

    e0,
    ed,
    f0,
    f4,

    bad,

    pub fn next(s: State, b: u8) State {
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

            .e0 => if (b >= 0xA0) .one else .bad,
            .ed => if (b <= 0x9F) .one else .bad,
            .f0 => if (b >= 0x90) .two else .bad,
            .f4 => if (b <= 0x8F) .two else .bad,

            else => .bad,
        };
    }
};

pub fn reference(bytes: []const u8) State {
    var state: State = .ready;

    for (bytes) |b| {
        state = state.next(b);

        if (state == .bad)
            break;
    }

    return state;
}
