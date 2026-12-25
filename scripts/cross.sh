#!/usr/bin/env bash

# SPDX-License-Identifier: MIT

set -euo pipefail

cd -- "$(dirname -- "$0")/.."

mkdir -p .zig-cache/cross

ulimit -c 0

run_target() {
    local target=$1
    local cpu=$2
    local backend=$3
    local width=$4
    local runner=$5
    local model=$6

    local output=".zig-cache/cross/$target-$cpu-$model"

    local -a target_args=(
        -target "$target"
        -mcpu="$cpu"
        -OReleaseFast
    )

    local -a run=()

    if [[ "$runner" == wasi ]]; then
        run=(node scripts/wasi.cjs)
    elif [[ "$runner" != host ]]; then
        run=("qemu-$runner" -cpu "$model")
    fi

    printf '\nTesting %s %s %s\n' \
        "$target" "$cpu" "$model"

    zig test \
        -fllvm \
        -fstrip \
        -fsingle-threaded \
        "${target_args[@]}" \
        --dep basil-utf8 \
        -Mroot=tests/cross.zig \
        "${target_args[@]}" \
        -Mbasil-utf8=src/root.zig \
        --test-no-exec \
        -femit-bin="$output"

    timeout 120s "${run[@]}" "$output" \
        2>&1 | tee "$output.log"

    grep -Eq \
        "BASIL stage2_llvm $backend $width$" \
        "$output.log"
}

case "${1:-all}" in
    arm)
        run_target arm-linux-musleabihf \
            cortex_a7 neon32 16 arm cortex-a7

        run_target arm-linux-musleabi \
            cortex_a7 neon32 16 arm cortex-a7

        run_target aarch64-linux \
            baseline neon 16 aarch64 max

        for vq in 1 2 4; do
            run_target aarch64-linux \
                baseline+sve sve 32 \
                aarch64 "max,sve-max-vq=$vq"
        done
        ;;

    riscv)
        for vlen in 128 256 512; do
            run_target riscv64-linux \
                "baseline+v+zvl${vlen}b" \
                rvv "$((vlen/8))" \
                riscv64 "rv64,v=true,vlen=$vlen"
        done
        ;;

    power)
        run_target powerpc64-linux \
            pwr8 powerpc 16 ppc64 power8

        run_target powerpc64le-linux \
            pwr8 powerpc 16 ppc64le power8

        run_target powerpc64le-linux \
            pwr9 powerpc 16 ppc64le power9

        run_target s390x-linux \
            z13 s390x 16 s390x max
        ;;

    other)
        run_target loongarch64-linux \
            la464-lasx loongarch 16 loongarch64 la464

        run_target loongarch64-linux \
            la464 loongarch 32 loongarch64 la464

        run_target mipsel-linux \
            mips32r5+msa+fp64+nan2008 \
            msa 16 mipsel P5600

        run_target wasm32-wasi \
            baseline+simd128 wasm 16 wasi node

        run_target sparc64-linux \
            baseline scalar 1 sparc64 "Sun UltraSparc III"
        ;;

    x86)
        run_target x86-linux \
            baseline+ssse3 x86 16 i386 max

        run_target x86_64-linux \
            baseline scalar 1 host native

        run_target x86_64-linux \
            baseline+ssse3 x86 16 host native

        run_target x86_64-linux \
            baseline+avx x86 16 host native

        run_target x86_64-linux \
            baseline+avx2 x86 32 host native
        ;;

    avx512)
        run_target x86_64-linux \
            baseline+avx512bw x86 64 host native

        run_target x86_64-linux \
            baseline+avx512vbmi x86 64 host native
        ;;

    all)
        for group in arm riscv power other x86; do
            bash "$0" "$group"
        done
        ;;

    *)
        echo "Expected arm, riscv, power, other, x86, avx512 or all" >&2
        exit 2
        ;;
esac
