import ctypes as C
import random
import sys
from pathlib import Path

lib = C.CDLL(".zig-cache/bench/libbench.so")

lib.backend.restype = C.c_char_p
lib.simd_name.restype = C.c_char_p
lib.width.restype = C.c_size_t

plain = [
    lib.basil,
    lib.zig_std,
    lib.simdutf_valid,
    lib.stream63,
    lib.stream4096,
]

masked = [
    lib.fused,
    lib.separate,
]

for fn in plain + masked:
    fn.restype = C.c_bool

    fn.argtypes = [
        C.c_void_p,
        C.c_size_t,
    ] + ([C.c_size_t] if fn in masked else [])


seed = 0xBA511

rng = random.Random(seed)

key = bytes(
    [
        0x16,
        0xD2,
        0x38,
        0x97,
    ]
)

tables = [bytes(x ^ k for x in range(256)) for k in key]


def check(data, iteration, stride=None):
    n = len(data)

    try:
        data.decode("utf-8", "strict")
        expected = True
    except UnicodeDecodeError:
        expected = False

    for fn in plain:
        if fn(data, n) != expected:
            raise ValueError(
                (
                    fn.__name__,
                    seed,
                    iteration,
                    data.hex(),
                )
            )

    encrypted = bytearray(n)

    for j, table in enumerate(tables):
        encrypted[j::4] = data[j::4].translate(table)

    stride = stride or rng.choice(
        [
            1,
            3,
            15,
            16,
            31,
            32,
            63,
            64,
            125,
            4096,
            4097,
            max(1, n),
        ]
    )

    for fn in masked:
        guard = b"\xa5" * 65

        buf = C.create_string_buffer(guard + encrypted + guard)

        result = fn(
            C.byref(buf, len(guard)),
            n,
            stride,
        )

        start = len(guard)
        end = start + n

        if buf.raw[:start] != guard or buf.raw[end : end + len(guard)] != guard:
            raise ValueError(
                (
                    "out-of-range store",
                    fn.__name__,
                    iteration,
                    n,
                    stride,
                )
            )

        if result != expected or (expected and buf.raw[start:end] != data):
            raise ValueError(
                (
                    fn.__name__,
                    seed,
                    iteration,
                    stride,
                    data.hex(),
                )
            )


def generate(i):
    n = rng.choice(
        [
            0,
            1,
            4,
            7,
            15,
            16,
            17,
            31,
            32,
            33,
            63,
            64,
            65,
            125,
            128,
            256,
            4095,
            4096,
            4097,
            4352,
            8449,
            rng.randrange(8500),
        ]
    )

    if i % 5 == 0:
        return rng.randbytes(n)

    pat = rng.choice(
        [
            "A",
            "💡中文éمرحبا",
            "\0€ABC𐀀",
            "\U0010ffff",
        ]
    ).encode()

    data = (pat * (n // len(pat) + 1))[:n]

    if i % 5 == 1:
        return data

    if i % 5 == 2:
        return data.decode(
            "utf8",
            "ignore",
        ).encode()

    offset = rng.randint(0, n)
    width = rng.randint(1, 5)

    return data[:offset] + rng.randbytes(width) + data[offset + width :]


# Regression test for narrow vector stores.
for stride in (
    1,
    2,
    3,
    4,
    5,
    7,
    8,
    15,
    16,
    31,
    32,
    33,
    63,
    64,
    125,
):
    for length in range(130):
        check(
            b"a" * length,
            "short tail",
            stride,
        )


count = 100_000

for i in range(count):
    check(generate(i), i)

for path in sys.argv[1:]:
    check(
        Path(path).read_bytes(),
        path,
    )


print(
    f"Passed {count} generated inputs",
    f"and {len(sys.argv) - 1} files",
    f"seed={seed}",
    "Basil",
    lib.backend().decode(),
    lib.width(),
    "simdutf",
    lib.simd_name().decode(),
)
