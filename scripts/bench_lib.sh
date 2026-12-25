#!/usr/bin/env bash

# SPDX-License-Identifier: MIT

case "${LLVM:-true}" in
    true)
        compiler=-fllvm
        ;;
    false)
        compiler=-fno-llvm
        ;;
    *)
        echo "LLVM must be true or false" >&2
        exit 2
        ;;
esac

d=.zig-cache/bench

mkdir -p "$d"

for f in simdutf.cpp simdutf.h; do
    if [[ ! -f "$d/$f" ]]; then
        curl -fsSL --retry 3 \
            "https://github.com/simdutf/simdutf/releases/download/v9.6.0/$f" \
            -o "$d/$f.tmp"

        mv "$d/$f.tmp" "$d/$f"
    fi
done

(
    cd "$d"

    sha256sum -c - <<'HASH'
a533f859767826bdd3e4c137868da73712d555c94da2b8d31ad395d5699238e4  simdutf.cpp
f4895d80d4687862cf5ca518c22a1d8b8af963c35989ccd06aaa7ea6f19372c1  simdutf.h
HASH
)

if [[ ! -f /usr/include/benchmark/benchmark.h ]]; then
    echo "Google Benchmark headers not found; install libbenchmark-dev" >&2
    exit 1
fi

target_cpu=${CPU_MODEL:-native}

zig build-obj \
    "$compiler" \
    -OReleaseFast \
    -mcpu="$target_cpu" \
    -fPIC \
    --dep basil-utf8 \
    -Mroot=bench/source.zig \
    -OReleaseFast \
    -mcpu="$target_cpu" \
    -fPIC \
    -Mbasil-utf8=src/root.zig \
    -femit-bin="$d/bridge.o"

g++ \
    -std=c++17 \
    -O3 \
    -march=native \
    -DNDEBUG \
    -fno-lto \
    -fPIC \
    -shared \
    -Wl,-z,defs \
    -I"$d" \
    bench/source.cpp \
    "$d/simdutf.cpp" \
    "$d/bridge.o" \
    -lbenchmark \
    -pthread \
    -o "$d/libbench.so"
