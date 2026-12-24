#!/usr/bin/env bash

# SPDX-License-Identifier: MIT
# simdutf8 (Apache-2.0) is used here for benchmark comparison only.
# See https://github.com/simdutf/simdutf

set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

: "${CPU:?Set CPU to one allowed logical CPU}"

[[ $CPU =~ ^[0-9]+$ ]] || exit 2

taskset -c "$CPU" true

model=${CPU_MODEL:-native}

d=.zig-cache/source-1.9.4

mkdir -p "$d"

if [[ ! -f "$d/simdutf.o" ]]; then
    if [[ ! -f "$d/simdutf.cpp" ]]; then
        curl -fsSL --retry 3 \
            "https://github.com/simdutf/simdutf/releases/download/v9.5.1/singleheader.zip" \
            -o "$d/simdutf.zip"
        unzip -o "$d/simdutf.zip" -d "$d"
        rm "$d/simdutf.zip"
    fi

    g++ -std=c++17 -O2 -DNDEBUG -fno-lto \
        -I"$d" \
        -c "$d/simdutf.cpp" \
        -o "$d/simdutf.o"
fi

if [[ ! -f "$d/build/src/libbenchmark.a" ]]; then
    curl -fsSL --retry 3 \
        https://codeload.github.com/google/benchmark/tar.gz/refs/tags/v1.9.4 \
        -o "$d/gb.tgz"

    echo "b334658edd35efcf06a99d9be21e4e93e092bd5f95074c1673d5c8705d95c104  $d/gb.tgz" \
        | sha256sum -c -

    tar -xzf "$d/gb.tgz" -C "$d"

    cmake \
        -S "$d/benchmark-1.9.4" \
        -B "$d/build" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_DISABLE_FIND_PACKAGE_Git=ON \
        -DBENCHMARK_ENABLE_TESTING=OFF

    cmake --build "$d/build" \
        --target benchmark \
        -j 3
fi

zig build-obj \
    -fllvm \
    -OReleaseFast \
    -mcpu="$model" \
    -fPIC \
    --dep basil-utf8 \
    -Mroot=bench/source.zig \
    -OReleaseFast \
    -mcpu="$model" \
    -fPIC \
    -Mbasil-utf8=src/root.zig \
    -femit-bin="$d/source.o"

g++ \
    -std=c++17 \
    -O3 \
    -DNDEBUG \
    -fno-lto \
    -I"$d/benchmark-1.9.4/include" \
    -I"$d" \
    bench/source.cpp \
    "$d/simdutf.o" \
    "$d/source.o" \
    "$d/build/src/libbenchmark.a" \
    -pthread \
    -o "$d/run"

out=bench-results/source-$(date -u +%Y%m%dT%H%M%SZ)-$$

mkdir -p "$out"

{
    echo "CPU=$CPU"
    echo "CPU_MODEL=$model"
    echo "ReleaseFast LLVM"
    echo "Google Benchmark 1.9.4"

    uname -srm

    lscpu 2>/dev/null || \
        grep -m1 "model name" /proc/cpuinfo || \
        true

    zig version
    g++ --version

    git rev-parse HEAD 2>/dev/null || \
        echo "No commit"

    git status --short 2>/dev/null || true

    sha256sum \
        src/*.zig \
        bench/source.{zig,cpp} \
        scripts/bench_source.sh

    if [[ -n ${CORPUS:-} ]]; then
        sha256sum < "$CORPUS"
    fi

    printf 'Options %q\n' "$@"

} > "$out/env.txt"

taskset -c "$CPU" "$d/run" \
    --benchmark_min_time=0.1s \
    --benchmark_min_warmup_time=0.05 \
    --benchmark_repetitions=15 \
    --benchmark_enable_random_interleaving \
    --benchmark_display_aggregates_only=true \
    --benchmark_out="$out/raw.json" \
    --benchmark_out_format=json \
    "$@" \
    2>&1 | tee "$out/console.txt"

echo
echo "Results in $out"
