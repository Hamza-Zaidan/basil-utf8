# Basil UTF-8

[![CI](https://github.com/Hamza-Zaidan/basil-utf8/actions/workflows/verify.yml/badge.svg)](https://github.com/Hamza-Zaidan/basil-utf8/actions/workflows/verify.yml)
[![Zig](https://img.shields.io/badge/Zig-0.17.1-F7A41D?logo=zig&logoColor=white)](https://ziglang.org/)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Release](https://img.shields.io/github/v/release/Hamza-Zaidan/basil-utf8)](https://github.com/Hamza-Zaidan/basil-utf8/releases)

SIMD accelerated UTF-8 validation for Zig.

Built out of a WebSocket implementation where fragmented frames
need UTF-8 validation after unmasking without traversing the payload
twice.

Basil supports complete inputs, incremental validation and custom
data sources that fuse validation with other operations in a single
pass.

```zig
const utf8 = @import("basil-utf8");

pub fn main() !void {
    try utf8.validate("Hello مرحبا 🌍");
}
```

## Features

- Zero heap allocations
- No external runtime dependencies
- SIMD backend selection at compile time
- SIMD acceleration without LLVM on x86_64
- Scalar fallback
- Incremental validation across arbitrary chunk boundaries
- Four bytes of persistent state per validator
- Custom data sources with support for in place transformations
- No input padding or alignment requirements for ordinary slices

## Installation

Requires Zig 0.17.1.

Run this from your project directory.

```sh
zig fetch --save=basil_utf8 https://github.com/Hamza-Zaidan/basil-utf8/archive/refs/tags/v1.0.0.tar.gz
```

Add the dependency to your `build.zig`.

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

Import the library.

```zig
const utf8 = @import("basil-utf8");
```

Basil selects the implementation automatically according to the
compilation target, enabled CPU features and compiler backend.

On x86_64, both LLVM and Zig's native compiler backend support
SIMD acceleration.

## Usage

### Complete input

Use `validate` when the entire input is available.

```zig
const utf8 = @import("basil-utf8");

pub fn main() !void {
    try utf8.validate("Hello World");
    try utf8.validate("مرحبا بالعالم");
    try utf8.validate("Hello مرحبا 🌍");

    try utf8.validate("");
    try utf8.validate("a\x00b");
}
```

Malformed or incomplete input returns `error.InvalidUTF8`.

Empty input and embedded null bytes are accepted.

### Handling invalid input

```zig
const std = @import("std");
const utf8 = @import("basil-utf8");

pub fn main() void {
    const bytes = [_]u8{ 0xC0, 0x80 };

    utf8.validate(&bytes) catch {
        std.debug.print("Invalid UTF-8\n", .{});
        return;
    };

    std.debug.print("Valid UTF-8\n", .{});
}
```

### Incremental validation

Use `Validator` when receiving input in chunks.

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

The four byte character `🌍` is split across two updates.

A chunk may end in the middle of a UTF-8 sequence. The validator
retains enough information to continue validation when the next
chunk arrives.

Call `finish()` once the complete message has been received.

An unfinished sequence at that point returns `error.InvalidUTF8`.

Empty updates are allowed.

### Reusing a validator

A validation failure persists until `reset()` is called.

```zig
const utf8 = @import("basil-utf8");

pub fn main() !void {
    var validator: utf8.Validator = .{};

    try validator.update("First message");
    try validator.finish();

    validator.reset();

    try validator.update("Second message");
    try validator.finish();
}
```

The validator does not retain references to previous input buffers.
A buffer may be reused or released after its update returns.

Use a separate validator for each independent stream.

## Custom sources

`validateSource` and `Validator.updateSource` read bytes through a
custom load function.

WebSocket payloads are masked with a 4 byte rolling key. Normally
you unmask into a buffer and then validate the decoded bytes, which
reads the payload twice. A custom source lets the validator pull
bytes through the mask operation directly.

### WebSocket example

The following example receives the text `Hello 🌍` across two
frames with different masking keys.

The first frame ends halfway through the final character.

```zig
const std = @import("std");
const utf8 = @import("basil-utf8");

const Masked = struct {
    bytes: []u8,
    key: [4]u8,
    frame_offset: usize = 0,

    pub inline fn load(
        self: Masked,
        comptime w: usize,
        offset: usize,
    ) @Vector(w, u8) {
        const block = self.bytes[offset..][0..w];
        const phase = (self.frame_offset + offset) & 3;

        for (block, 0..) |*byte, i| {
            byte.* ^= self.key[(phase + i) & 3];
        }

        return block.*;
    }
};

pub fn main() !void {
    var first = [_]u8{
        0x7F, 0x9F, 0x4D, 0x51,
        0x58, 0xDA, 0xD1, 0xA2,
    };

    var last = [_]u8{
        0x9E, 0xB9,
    };

    var v: utf8.Validator = .{};

    try v.updateSource(Masked{
        .bytes = &first,
        .key = .{ 0x37, 0xFA, 0x21, 0x3D },
    });

    try v.updateSource(Masked{
        .bytes = &last,
        .key = .{ 0x12, 0x34, 0x56, 0x78 },
    });

    try v.finish();

    std.debug.assert(
        std.mem.eql(u8, &first, "Hello \xF0\x9F"),
    );

    std.debug.assert(
        std.mem.eql(u8, &last, "\x8C\x8D"),
    );
}
```

Both payloads are unmasked in place and validated during the
same traversal.

When processing multiple reads from a single frame, advance
`frame_offset` by the number of payload bytes already processed
within that frame.

For each new frame, reset the masking offset and use the
corresponding masking key.

Preserve the validator across all fragments belonging to the
same text message.

For compressed WebSocket messages, validate the decompressed
text.

See [bench/source.zig](bench/source.zig) for an implementation
using vectorized masking.

### Source requirements

A custom source must expose a `bytes.len` field and a public
`load` method with the following signature.

```zig
pub inline fn load(
    self: Source,
    comptime w: usize,
    offset: usize,
) @Vector(w, u8)
```

The validator supplies the requested width and byte offset.

| Parameter    | Description                                    |
| ------------ | ---------------------------------------------- |
| `w`          | Number of bytes requested at compile time      |
| `offset`     | Starting byte offset within the current source |
| Return value | The bytes to validate                          |

The requested width may change while processing the remaining
bytes at the end of the input.

A source must support scalar loads with `w == 1`.

During successful validation, each byte is requested exactly
once in increasing offset order.

This allows a source to perform transformations with side effects
without applying the same transformation twice.

If validation fails, transformations may have partially completed.
Applications should discard the failed message.

## API

### validate

```zig
pub fn validate(bytes: []const u8) UTF8Error!void
```

Validates a complete UTF-8 byte sequence.

Returns `error.InvalidUTF8` for malformed or incomplete input.

### validateSource

```zig
pub fn validateSource(source: anytype) UTF8Error!void
```

Validates a complete byte sequence supplied by a custom source.

### Validator

```zig
var validator: utf8.Validator = .{};
```

Maintains validation state across multiple updates.

The validator retains the previous three bytes and a failure flag.

It requires no allocator, initialization function or cleanup.

### Validator.update

```zig
pub fn update(
    self: *Validator,
    bytes: []const u8,
) UTF8Error!void
```

Processes the next chunk of an input sequence.

Incomplete sequences are preserved between calls.

### Validator.updateSource

```zig
pub fn updateSource(
    self: *Validator,
    source: anytype,
) UTF8Error!void
```

Processes the next chunk through a custom source.

The same validator can process ordinary slices and custom
sources within a single message.

### Validator.finish

```zig
pub fn finish(self: *Validator) UTF8Error!void
```

Checks whether the accumulated input forms a complete UTF-8
sequence.

Returns `error.InvalidUTF8` if a previous update failed or
the input ends with an unfinished sequence.

Calling `finish()` does not reset the validator.

### Validator.reset

```zig
pub fn reset(self: *Validator) void
```

Clears all validation state, including previous failures and
unfinished sequences.

### UTF8Error

```zig
pub const UTF8Error = error{InvalidUTF8};
```

Basil reports a single error for invalid UTF-8.

The validator does not report the position of the invalid byte.

## Compiler support

Basil supports SIMD acceleration through LLVM and Zig's native
x86_64 compiler backend.

| Compiler backend   | SIMD support                  |
| ------------------ | ----------------------------- |
| LLVM               | All implemented SIMD backends |
| Zig x86_64         | SSSE3 and AVX2                |
| Other Zig backends | Scalar fallback               |

The native x86_64 implementation supports processing widths of
up to 32 bytes.

AVX512 acceleration currently requires LLVM.

The compiler backend is selected by the consuming artifact.

```zig
const exe = b.addExecutable(.{
    .name = "example",
    .use_llvm = true,
    .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    }),
});
```

Set `.use_llvm = false` to use Zig's native compiler backend
where supported.

## SIMD backends

The SIMD implementation is selected at compile time according
to the target CPU's enabled instruction set extensions.

There is no runtime CPU dispatch.

| Architecture | Instruction set          | Maximum processing width |
| ------------ | ------------------------ | -----------------------: |
| x86 / x86_64 | SSSE3                    |                 16 bytes |
| x86 / x86_64 | AVX2                     |                 32 bytes |
| x86 / x86_64 | AVX512BW                 |                 64 bytes |
| x86 / x86_64 | AVX512VBMI with AVX512BW |                 64 bytes |
| ARM32        | NEON                     |                 16 bytes |
| AArch64      | NEON                     |                 16 bytes |
| AArch64      | SVE                      |                 64 bytes |
| RISC-V       | RVV                      |                 64 bytes |
| WebAssembly  | SIMD128                  |                 16 bytes |
| PowerPC      | AltiVec                  |                 16 bytes |
| s390x        | Vector Facility          |                 16 bytes |
| LoongArch    | LSX                      |                 16 bytes |
| LoongArch    | LASX                     |                 32 bytes |
| MIPS         | MSA with FP64            |                 16 bytes |

These widths describe the maximum processing width supported
by each implementation.

The selected width may be smaller depending on the target CPU,
compiler backend and Zig's suggested vector length.

Hardware testing coverage varies between architectures.

A scalar implementation is used when SIMD acceleration is
unavailable.

### Inspecting the selected backend

```zig
const std = @import("std");
const utf8 = @import("basil-utf8");

pub fn main() void {
    std.debug.print(
        "backend={s} width={d}\n",
        .{
            @tagName(utf8.simd.backend),
            utf8.simd.width,
        },
    );
}
```

Example output on an AVX2 target.

```text
backend=x86 width=32
```

### Target selection

The library exposes `forCpu` for inspecting CPU support.

```zig
pub fn forCpu(c: std.Target.Cpu) ?Backend
```

The return value distinguishes three cases.

| Return value | Meaning                                                   |
| ------------ | --------------------------------------------------------- |
| SIMD backend | Required CPU features are enabled                         |
| `.scalar`    | Architecture recognized but required features unavailable |
| `null`       | Architecture has no SIMD implementation in Basil          |

`forCpu` considers CPU features independently of the compiler
backend.

Use `utf8.simd.backend` to inspect the implementation actually
selected for the current compilation.

The `resolveTarget` helper can be used from `build.zig` to resolve
a compilation target and warn about unsupported architectures.

```zig
pub fn resolveTarget(
    b: *std.Build,
    wanted: ?std.Target.Query,
) std.Build.ResolvedTarget
```

Passing `null` uses Zig's standard target options.

When distributing precompiled binaries, select a CPU target
compatible with the machines that will execute them.

Compiling for the native CPU may produce binaries that require
instruction set extensions unavailable on other machines.

## Correctness

Basil validates UTF-8 according to
[RFC 3629](https://www.rfc-editor.org/rfc/rfc3629).

It rejects the following malformed sequences.

- Unexpected continuation bytes
- Missing continuation bytes
- Invalid leading bytes
- Overlong encodings
- Encoded surrogate code points
- Code points above U+10FFFF
- Truncated sequences

Basil accepts all Unicode scalar values, including Unicode
noncharacters and embedded null bytes.

The library validates encoding only.

It does not perform Unicode normalization, character filtering,
grapheme segmentation or application specific text processing.

## Testing

### Unit tests

Run the default test suite.

```sh
zig build test
```

Run individual test suites.

```sh
zig build test -Dsuite=simd
zig build test -Dsuite=validator
```

Run the native optimization configurations and scalar fallback.

```sh
./scripts/test_all.sh
```

The script covers Debug, ReleaseSafe and ReleaseFast builds,
the x86_64 baseline configuration and the unsupported
architecture warning.

### Native x86_64 compiler backend

Run the tests without LLVM.

```sh
zig build test -Dllvm=false
```

Run the complete native compiler test matrix on an x86_64
machine with AVX2.

```sh
./scripts/self_hosted.sh
```

The matrix covers baseline, SSSE3, AVX, AVX2 and native CPU
configurations across Debug, ReleaseSafe and ReleaseFast.

### Conformance

Run the extended conformance suite.

```sh
./scripts/conformance.sh
```

The suite includes the following checks.

- Every possible byte string of length zero through four
- Streaming transitions and chunk partitions
- Every byte pair crossing a vector boundary from each valid or incomplete UTF-8 state
- Differential validation against an independent reference implementation and Zig's standard library
- SIMD boundaries and memory alignment
- ASCII transitions
- Randomized mutations and fragmentation
- Guard page tests on Linux
- Custom source access patterns

The exhaustive short input test covers **4,311,810,305 distinct
byte strings**.

| Input length | Possible inputs | Valid inputs |
| -----------: | --------------: | -----------: |
|            0 |               1 |            1 |
|            1 |             256 |          128 |
|            2 |          65,536 |       18,304 |
|            3 |      16,777,216 |    2,650,112 |
|            4 |   4,294,967,296 |  383,270,912 |

The streaming transition test covers **34,825,984 combinations**
of character prefixes, subsequent bytes and chunk partitions.

Longer inputs are covered through boundary tests, randomized
differential testing and fuzzing.

The independent reference implementation is available in
[tests/oracle.zig](tests/oracle.zig).

Run scalar conformance on x86_64.

```sh
CPU_MODEL=baseline ./scripts/conformance.sh
```

Run conformance without LLVM.

```sh
LLVM=false ./scripts/conformance.sh
```

The exhaustive suite may take several minutes depending on
the CPU and compiler backend.

### Fuzzing

Basil uses Zig's built in coverage guided fuzzer.

```sh
zig build test \
    -Dsuite=fuzz \
    -Doptimize=ReleaseSafe \
    --fuzz=100K
```

The fuzzer varies input bytes, masking keys, masking offsets
and chunk boundaries.

Each generated input is checked against the independent
reference validator and Zig's standard library.

### Differential testing

```sh
./scripts/differential.sh src/utf8.zig
```

Run the same suite without LLVM.

```sh
LLVM=false ./scripts/differential.sh src/utf8.zig
```

The differential suite compares validation results against
the following implementations.

- Python's strict UTF-8 decoder
- Zig's standard library
- simdutf 9.6.0

It also checks incremental validation, fused unmasking,
transformed output and memory writes surrounding the input
buffer.

Each execution includes 100,000 deterministic generated inputs,
additional regression cases and any supplied files.

### Cross architecture testing

```sh
./scripts/cross.sh
```

Individual architecture groups can be executed separately.

```sh
./scripts/cross.sh arm
./scripts/cross.sh riscv
./scripts/cross.sh power
./scripts/cross.sh other
./scripts/cross.sh x86
```

AVX512 tests require compatible hardware and are run separately.

```sh
./scripts/cross.sh avx512
```

The default matrix requires an x86_64 Linux host with AVX2,
QEMU user mode emulation and Node.js with WASI support.

Each configuration verifies the selected SIMD implementation
and processing width before accepting the result.

Emulated execution is used for functional verification.
Performance measurements require native hardware.

## Benchmarks

The benchmark suite uses
[Google Benchmark](https://github.com/google/benchmark)
to measure complete input validation and combined WebSocket
unmasking and validation.

### Running the benchmarks

Select an available logical CPU. The benchmark build uses Zig's
LLVM backend.

```sh
CPU=2 ./scripts/bench_source.sh
```

A custom UTF-8 document can also be supplied.

```sh
CPU=2 CORPUS=example.json ./scripts/bench_source.sh
```

Replace `2` with a logical CPU available on your system.

Raw measurements and environment information are written
to `bench-results/`.

### Reading the results

Generate a summary from the most recent benchmark run.

```sh
results=$(ls -dt bench-results/source-*/ | head -n 1)

python3 bench/summary.py "$results" > "${results}summary.csv"

column -s, -t "${results}summary.csv"
```

The summary reports median execution times, relative speedup
and the coefficient of variation for each implementation.

| Column             | Description                             |
| ------------------ | --------------------------------------- |
| `suite`            | Operation being measured                |
| `input`            | Input distribution                      |
| `bytes`            | Total payload size                      |
| `frame`            | Number of bytes per frame               |
| `baseline`         | Reference implementation                |
| `candidate`        | Implementation being evaluated          |
| `baseline_ns`      | Median baseline execution time          |
| `candidate_ns`     | Median candidate execution time         |
| `speedup`          | Baseline time divided by candidate time |
| `baseline_cv_pct`  | Baseline coefficient of variation       |
| `candidate_cv_pct` | Candidate coefficient of variation      |

A speedup greater than `1.0` means the candidate completed
the operation faster.

### Complete input validation

The validation benchmark compares `utf8.validate()` against
[simdutf](https://github.com/simdutf/simdutf) using identical
input contents.

The generated inputs include ASCII and mixed multilingual text
across several payload sizes.

### Fused validation

The unmasking benchmark compares two approaches to processing
masked UTF-8 payloads.

**Separate**

1. Load and unmask the payload
2. Store the decoded bytes
3. Validate the decoded payload using `Validator.update()`

**Fused**

1. Load and unmask the payload through `Validator.updateSource()`
2. Store and validate the decoded bytes during the same traversal

Both implementations perform the same transformation, preserve
validation state across frames and call `finish()` at the end
of the message.

The decoded output is checked for correctness before timing.

Fusing these operations removes an additional traversal of the
decoded payload. The performance benefit depends on the message
size, frame size and input distribution.

Small frames may benefit from separate processing.

### Measurement methodology

- Optimized release builds
- Execution pinned to a logical CPU
- Identical input contents across implementations
- Deterministic input generation
- Fifteen repetitions per configuration
- Randomized execution order
- Input preparation outside the measured region
- Output verification before measurement
- Median execution times and coefficients of variation

Performance depends on the CPU, compiler backend, memory
hierarchy, input distribution, message size and chunk boundaries.

The benchmark implementations are available in
[bench](bench).

### Results

These are single machine measurements from one x86_64 run and
should be taken with a grain of salt. They are not a claim that
Basil is generally faster than simdutf. The harness and raw
output are included so anyone can reproduce and critique them.

Environment. Zig 0.17.1, LLVM backend, `-OReleaseFast`,
`basil_backend = x86`, `basil_width = 32`, simdutf 9.5.1
`haswell` AVX2 baseline, one pinned logical CPU, 15 repetitions
with random interleaving, median reported. ASLR was enabled
during this run, so results may contain additional noise.

Validation of Basil vs simdutf. Speedup greater than `1.0`
means Basil is faster.

| input |  32 B | 125 B | 4 KiB | 64 KiB | 1 MiB |
| ----- | ----: | ----: | ----: | -----: | ----: |
| ASCII | 3.59x | 2.79x | 1.13x |  0.85x | 0.78x |
| mixed | 2.41x | 1.55x | 1.18x |  1.18x | 1.17x |

Fused unmask and validate vs separate passes, same library.
Speedup greater than `1.0` means fused is faster.

| input |  32 B |   4 KiB frames | whole payload frames | 63 byte frames |
| ----- | ----: | -------------: | -------------------: | -------------: |
| mixed | 1.56x | 1.38x to 1.39x |       1.42x to 1.47x | 0.78x to 0.82x |
| ASCII | 1.54x |  1.0x to 1.09x |       1.25x to 1.29x |     about 1.0x |

Notes.

- Rows near `1.0` are within noise. CV is under about 2% for
  most rows and up to about 3.8% for a few.
- Fused is slower on mixed 63 byte frames because custom sources
  must load each byte once and cannot use the slice overlapping
  end optimization.
- Only the LLVM backend was measured. The native x86_64 compiler
  backend is not benchmarked here.
- simdutf is used as a benchmark comparison only and is not a
  dependency.

## Implementation

The SIMD validator uses three lookup tables to classify
adjacent byte combinations and detect invalid UTF-8 sequences.

Each lookup operates on the high or low four bits of a byte,
allowing a sixteen byte table to classify multiple input bytes
in parallel.

Continuation requirements are calculated using saturating
subtraction and bitwise operations.

ASCII prefixes are processed through a dedicated fast path.

For ordinary slices, the validator can use overlapping vector
loads near the end of the input while staying within the
original buffer.

Custom sources use nonoverlapping loads to preserve the
semantics of transformations with side effects.

The incremental validator retains the previous three bytes
between updates, allowing UTF-8 sequences to span arbitrary
chunk boundaries without retaining the original input.

Architecture specific byte permutations are implemented using
inline assembly.

The native x86_64 implementation additionally specializes
ASCII detection, nibble extraction and previous byte alignment.

The lookup algorithm is based on the work of John Keiser
and Daniel Lemire.

## Project structure

| File                         | Purpose                                   |
| ---------------------------- | ----------------------------------------- |
| [src/root.zig](src/root.zig) | Public API                                |
| [src/utf8.zig](src/utf8.zig) | UTF-8 validation and streaming            |
| [src/simd.zig](src/simd.zig) | SIMD selection and lookup implementations |
| [src/x86.zig](src/x86.zig)   | Specialized x86 SIMD operations           |
| [tests](tests)               | Unit tests, conformance tests and fuzzing |
| [bench](bench)               | Benchmark implementations and analysis    |
| [scripts](scripts)           | Testing and benchmarking scripts          |

## Contributing

Bug reports, performance measurements and contributions
are welcome.

When reporting an issue, please include the following
information where applicable.

- Zig version
- Operating system
- CPU architecture and model
- Compiler backend
- Optimization mode
- Selected SIMD backend and width
- A minimal reproducible example

For validation errors, include the original input bytes
in hexadecimal when possible.

For performance results, include the benchmark configuration,
input distribution and raw measurements.

## References

- [RFC 3629](https://www.rfc-editor.org/rfc/rfc3629)
- [The Unicode Standard](https://www.unicode.org/versions/latest/)
- [Validating UTF-8 In Less Than One Instruction Per Byte](https://arxiv.org/abs/2010.03090)
- [simdutf](https://github.com/simdutf/simdutf)
- [Google Benchmark](https://github.com/google/benchmark)

## License

[MIT](LICENSE)
