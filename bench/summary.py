# SPDX-License-Identifier: MIT

import csv
import json
import math
import statistics as st
import sys
from collections import defaultdict
from pathlib import Path

if len(sys.argv) != 2:
    sys.exit("Usage: python3 bench/summary.py RESULTS.json")


path = Path(sys.argv[1])

if path.is_dir():
    files = list(path.glob("*.json"))

    if len(files) != 1:
        sys.exit("Pass the specific Google Benchmark JSON file")

    path = files[0]


with path.open(encoding="utf-8") as f:
    data = json.load(f)


ctx = data["context"]

if ctx.get("library_build_type") != "release":
    sys.exit("Expected a Release build of Google Benchmark")


pairs = {
    "validation": ("simdutf8", "pure"),
    "unmask": ("separate", "fused"),
}

groups = defaultdict(dict)


for b in data["benchmarks"]:
    name = b.get("run_name", b["name"])

    if b.get("error_occurred") or b.get("skipped"):
        sys.exit(f"{name}: {b.get('error_message', 'failed or skipped')}")

    parts = name.split("/")

    if len(parts) == 5:
        kind, n, frame, method, clock = parts

        suite = "unmask"
        frame = int(frame)

    elif len(parts) == 4:
        kind, method, n, clock = parts

        suite = "validation"
        frame = 0

    else:
        sys.exit(f"Unexpected benchmark name: {name}")

    if method not in pairs[suite] or clock != "real_time":
        sys.exit(f"Unexpected benchmark: {name}")

    if b["time_unit"] != "ns" or b["repetitions"] != 15:
        sys.exit(f"{name}: expected nanoseconds and 15 repetitions")

    key = (suite, kind, int(n), frame)

    row = groups[key].setdefault(
        method,
        {"samples": []},
    )

    value = b["real_time"]

    if b["run_type"] == "iteration":
        row["samples"].append(value)

    elif b.get("aggregate_name") in ("median", "cv"):
        row[b["aggregate_name"]] = value


def stats(row, key):
    values = row["samples"]

    if values:
        if len(values) != 15 or any(not math.isfinite(v) or v <= 0 for v in values):
            sys.exit(f"Invalid samples for {key}")

        return (
            st.median(values),
            100 * st.stdev(values) / st.mean(values),
        )

    # Support Google Benchmark aggregate only output.
    if "median" not in row or "cv" not in row:
        sys.exit(f"Missing median or CV for {key}")

    return row["median"], 100 * row["cv"]


if not groups:
    sys.exit("No benchmark results")


rows = []

for key, methods in sorted(groups.items()):
    suite, kind, n, frame = key

    base, test = pairs[suite]

    if set(methods) != {base, test}:
        sys.exit(f"Incomplete comparison for {key}")

    a, ca = stats(methods[base], key)
    b, cb = stats(methods[test], key)

    if not all(math.isfinite(x) for x in (a, b, ca, cb)) or min(a, b) <= 0:
        sys.exit(f"Invalid measurements for {key}")

    rows.append(
        [
            suite,
            kind,
            n,
            frame or "",
            base,
            "basil" if test == "pure" else test,
            round(a, 3),
            round(b, 3),
            round(a / b, 3),
            round(ca, 2),
            round(cb, 2),
        ]
    )


out = csv.writer(sys.stdout, lineterminator="\n")

out.writerow(
    [
        "suite",
        "input",
        "bytes",
        "frame",
        "baseline",
        "candidate",
        "baseline_ns",
        "candidate_ns",
        "speedup",
        "baseline_cv_pct",
        "candidate_cv_pct",
    ]
)

out.writerows(rows)
