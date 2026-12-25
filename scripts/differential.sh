#!/usr/bin/env bash

# SPDX-License-Identifier: MIT

set -euo pipefail

cd -- "$(dirname -- "$0")/.."

source scripts/bench_lib.sh

python3 tests/differential.py "$@"
