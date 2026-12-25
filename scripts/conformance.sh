#!/usr/bin/env bash

# SPDX-License-Identifier: MIT

set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

cpu=${CPU_MODEL:-native}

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

zig test \
    "$compiler" \
    -OReleaseSafe \
    -mcpu="$cpu" \
    --dep basil-utf8 \
    -Mroot=tests/conformance_test.zig \
    -OReleaseSafe \
    -mcpu="$cpu" \
    -Mbasil-utf8=src/root.zig \
    "$@"
