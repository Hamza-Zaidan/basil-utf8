# basil-utf8

[![CI](https://github.com/Hamza-Zaidan/basil-utf8/actions/workflows/verify.yml/badge.svg)](https://github.com/Hamza-Zaidan/basil-utf8/actions/workflows/verify.yml)
[![Zig](https://img.shields.io/badge/Zig-0.17.1-F7A41D?logo=zig&logoColor=white)](https://ziglang.org/)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

SIMD-accelerated UTF-8 validation for Zig.

I originally wrote this library while working on a WebSocket
implementation in Zig. I needed to validate UTF-8 across fragmented
messages while avoiding an additional traversal of the payload
after unmasking it.

Basil supports complete inputs, incremental validation and custom
data sources that allow validation to be combined with other
operations.

- No heap allocation.
- No external runtime dependencies.
- Compile-time SIMD selection.
- Scalar fallback.
- Arbitrary chunk boundaries.

## Installation

Requires Zig 0.17.1.

```sh
zig fetch --save https://github.com/Hamza-Zaidan/basil-utf8/archive/refs/tags/v0.1.0.tar.gz
```

Add the dependency to your `build.zig`:

```zig
const basil = b.dependency("basil_utf8", .{
    .target = target,
    .optimize = optimize,
});

exe.root_module.addImport(
    "basil-utf8",
    basil.module("basil-utf8"),
);
```

SIMD acceleration currently requires the LLVM backend.
(Support for Zig's self hosted backends is planned)

Builds without LLVM fall back to scalar validation.

To enable SIMD acceleration, set `.use_llvm = true`
when creating the consuming artifact.

## Usage

### Complete input

```zig
const utf8 = @import("basil-utf8");

pub fn main() !void {
    try utf8.validate("Hello مرحبا 🌍");
}
```

Malformed or incomplete input returns `error.InvalidUTF8`.

Empty input and embedded null bytes are accepted.

### Incremental validation

```zig
const utf8 = @import("basil-utf8");

pub fn main() !void {
    var validator: utf8.Validator = .{};

    try validator.update("Hello ");
    try validator.update("\xF0\x9F");
    try validator.update("\x8C\x8D");

    try validator.finish();
}
```

The four-byte character `🌍` is split across two updates.

Call `finish()` once the complete message has arrived.
An incomplete sequence at the end of an update is preserved
for the next update.

A validation failure persists until `reset()` is called.

### Custom sources

`validateSource` and `Validator.updateSource` allow applications
to transform input while validating it.

For example, a WebSocket server can unmask and validate a text
payload during the same traversal.

```zig
const utf8 = @import("basil-utf8");

const MaskedSource = struct {
    bytes: []u8,
    key: [4]u8,

    pub inline fn load(
        self: MaskedSource,
        comptime w: usize,
        offset: usize,
    ) @Vector(w, u8) {
        const V = @Vector(w, u8);

        const input: V =
            self.bytes[offset..][0..w].*;

        var mask: [w]u8 = undefined;

        inline for (0..w) |i| {
            mask[i] = self.key[(offset + i) & 3];
        }

        const decoded = input ^ @as(V, mask);

        self.bytes[offset..][0..w].* = decoded;

        return decoded;
    }
};

pub fn main() !void {
    var payload = [_]u8{
        0x7F, 0x9F, 0x4D, 0x51, 0x58,
    };

    try utf8.validateSource(MaskedSource{
        .bytes = &payload,
        .key = .{ 0x37, 0xFA, 0x21, 0x3D },
    });

    // payload now contains "Hello".
}
```

A custom source must expose `bytes.len` and a public `load`
method accepting a compile-time width and byte offset.

During successful validation, each byte is loaded exactly once
in increasing offset order.

If validation fails, transformations may have partially completed.

See [bench/source.zig](bench/source.zig) for a vectorized
implementation.

## API

| Function                 | Description                           |
| ------------------------ | ------------------------------------- |
| `validate`               | Validate a complete byte sequence     |
| `validateSource`         | Validate a custom source              |
| `Validator.update`       | Process the next chunk                |
| `Validator.updateSource` | Process a custom source incrementally |
| `Validator.finish`       | Check for incomplete sequences        |
| `Validator.reset`        | Clear the validation state            |
| `forCpu`                 | Query CPU backend support             |
| `resolveTarget`          | Resolve a compilation target          |

## SIMD backends

The backend is selected at compile time according to the target
CPU's enabled instruction set extensions.

There is no runtime CPU dispatch.

| Architecture | Instruction set        |
| ------------ | ---------------------- |
| x86 / x86-64 | SSSE3, AVX2, AVX-512BW |
| ARM32        | NEON                   |
| AArch64      | NEON, SVE              |
| RISC-V       | RVV                    |
| WebAssembly  | SIMD128                |
| PowerPC      | AltiVec                |
| s390x        | Vector Facility        |
| LoongArch    | LSX, LASX              |
| MIPS         | MSA with FP64          |

Hardware testing coverage varies between architectures.

A scalar implementation is used when SIMD acceleration
is unavailable.

The selected backend and processing width can be inspected
through:

```zig
const backend = utf8.simd.backend;
const width = utf8.simd.width;
```

## Correctness

Basil validates UTF-8 according to
[RFC 3629](https://www.rfc-editor.org/rfc/rfc3629).

It rejects:

- Unexpected continuation bytes.
- Missing continuation bytes.
- Overlong encodings.
- Encoded UTF-16 surrogates.
- Code points above U+10FFFF.
- Truncated sequences.

The library does not perform Unicode normalization,
character filtering or grapheme segmentation.

## Testing

Run the unit tests:

```sh
zig build test
```

Run all test configurations:

```sh
./scripts/test_all.sh
```

Run the extended conformance suite:

```sh
./scripts/conformance.sh
```

The extended suite covers:

- All 4,311,810,305 byte strings of length zero through four.
- Streaming transitions and chunk partitions.
- Differential validation against an independent state machine
  and Zig's standard library.
- SIMD boundaries and unaligned input.
- Randomized mutations.
- Guard-page tests on Linux.
- Custom source access patterns.

## Benchmarks

The fused validation benchmark uses Google Benchmark
to compare separate unmasking and validation against
`Validator.updateSource()`.

```sh
CPU=2 ./scripts/bench_source.sh
```

A custom UTF-8 document can also be supplied:

```sh
CPU=2 CORPUS=example.json ./scripts/bench_source.sh
```

Replace `2` with an available logical CPU.

Raw measurements and environment information are written
to `bench-results/`.

## Implementation

The SIMD validator uses lookup tables to detect invalid
adjacent byte combinations and verify continuation requirements.

ASCII input is handled through a dedicated fast path.

The incremental validator retains the previous three bytes
between updates, allowing UTF-8 sequences to span arbitrary
chunk boundaries.

The lookup algorithm is based on the work of John Keiser
and Daniel Lemire.

## References

- [RFC 3629](https://www.rfc-editor.org/rfc/rfc3629)
- [The Unicode Standard](https://www.unicode.org/versions/latest/)
- [Validating UTF-8 In Less Than One Instruction Per Byte](https://arxiv.org/abs/2010.03090)
- [simdutf](https://github.com/simdutf/simdutf)

## License

[MIT](LICENSE)
