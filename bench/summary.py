# SPDX-License-Identifier: MIT

import csv
import json
import statistics as st
import sys

with open(sys.argv[1]) as f:
    data = json.load(f)

ctx = data["context"]

if ctx["library_build_type"] != "release":
    raise SystemExit("Expected a Release build of Google Benchmark")

rows = {}

for b in data["benchmarks"]:
    if b["run_type"] != "iteration":
        continue

    kind, n, frame, path, _ = b["run_name"].split("/")

    if b["time_unit"] != "ns" or b.get("error_occurred"):
        raise SystemExit("Invalid benchmark measurement")

    key = (kind, int(n), int(frame))

    rows.setdefault(key, {}).setdefault(path, []).append(b["real_time"])

out = csv.writer(sys.stdout)

out.writerow(
    [
        "input",
        "bytes",
        "frame",
        "separate_ns",
        "fused_ns",
        "speedup",
        "separate_cv_pct",
        "fused_cv_pct",
    ]
)

for key, paths in sorted(rows.items()):
    a = paths["separate"]
    b = paths["fused"]

    if len(a) != 15 or len(b) != 15:
        raise SystemExit("Expected 15 runs per implementation")

    x = st.median(a)
    y = st.median(b)

    out.writerow(
        [
            *key,
            round(x, 2),
            round(y, 2),
            round(x / y, 3),
            round(100 * st.stdev(a) / st.mean(a), 2),
            round(100 * st.stdev(b) / st.mean(b), 2),
        ]
    )
