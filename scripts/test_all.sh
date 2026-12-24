#!/usr/bin/env bash

# SPDX-License-Identifier: MIT

set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

suite=${1:-all}

args=(
    "-Dsuite=$suite"
    --summary all
)

for mode in Debug ReleaseSafe ReleaseFast; do
    printf '\nRunning %s (%s)\n' "$suite" "$mode"

    zig build test "${args[@]}" -Doptimize="$mode"
done

printf '\nChecking x86-64 scalar fallback\n'

step=Check

if [[ $(uname -s)-$(uname -m) == Linux-x86_64 ]]; then
    step=test
else
    echo "Cross-compiling only on this host."
fi

zig build "$step" "${args[@]}" \
    -Dtarget=x86_64-linux \
    -Dcpu=baseline

if [[ $suite != validator ]]; then
    printf '\nChecking unsupported architecture warning\n'

    if ! log=$(zig build Check "${args[@]}" \
        -Dtarget=sparc64-linux \
        -Dcpu=baseline 2>&1); then

        printf '%s\n' "$log" >&2
        exit 1
    fi

    printf '%s\n' "$log"

    if ! grep -Eiq 'warning: basil-utf8.*sparc64.*scalar' <<< "$log"; then
        echo "Missing SPARC64 scalar fallback warning." >&2
        exit 1
    fi
fi

printf '\nAll checks passed (%s).\n' "$suite"
