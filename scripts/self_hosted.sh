#!/usr/bin/env bash

# SPDX-License-Identifier: MIT

set -euo pipefail

cd -- "$(dirname -- "$0")/.."

if [[ $(uname -m) != x86_64 ]]; then
    echo "Run on an x86-64 host with AVX2." >&2
    exit 1
fi

if [[ -r /proc/cpuinfo ]] &&
    ! grep -qw avx2 /proc/cpuinfo; then

    echo "The complete x86-64 matrix requires AVX2." >&2
    exit 1
fi

for cpu in \
    baseline \
    baseline+ssse3 \
    baseline+avx \
    baseline+avx2 \
    native
do
    for mode in Debug ReleaseSafe ReleaseFast; do
        printf '\nSelf-hosted %s %s\n' "$cpu" "$mode"

        zig build test \
            -Dllvm=false \
            -Dcpu="$cpu" \
            -Doptimize="$mode" \
            --summary all
    done
done

for cpu in baseline+ssse3 baseline+avx2; do
    width=16

    if [[ $cpu == baseline+avx2 ]]; then
        width=32
    fi

    zig test \
        -fno-llvm \
        -OReleaseFast \
        -mcpu="$cpu" \
        --dep basil-utf8 \
        -Mroot=tests/cross.zig \
        -OReleaseFast \
        -mcpu="$cpu" \
        -Mbasil-utf8=src/root.zig \
        2>&1 | tee ".zig-cache/self-$cpu.log"

    grep -Eq \
        "BASIL stage2_x86_64 x86 $width$" \
        ".zig-cache/self-$cpu.log"

    printf '\nSelf-hosted conformance %s\n' "$cpu"

    LLVM=false CPU_MODEL="$cpu" \
        bash scripts/conformance.sh \
        --test-filter 'every legal' \
        --test-filter 'vectors,' \
        --test-filter '100000' \
        --test-filter 'guard pages' \
        --test-filter 'custom source' \
        --test-filter 'all byte pairs'
done
