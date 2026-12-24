#!/usr/bin/env bash

# SPDX-License-Identifier: MIT


set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

cpu=${CPU_MODEL:-native}

zig test \
    -fllvm \
    -OReleaseSafe \
    -mcpu="$cpu" \
    --dep basil-utf8 \
    -Mroot=tests/conformance_test.zig \
    -OReleaseSafe \
    -mcpu="$cpu" \
    -Mbasil-utf8=src/root.zig \
    "$@"
