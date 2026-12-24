#!/usr/bin/env bash

# SPDX-License-Identifier: MIT

exec bash "$(dirname -- "${BASH_SOURCE[0]}")/test_all.sh" validator
