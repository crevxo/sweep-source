#!/usr/bin/env python3
"""Read-only scan comparison. Never delete anything to measure the scan."""
import argparse
import json
import statistics
import subprocess
from pathlib import Path

def scan(binary, scope):
    result = subprocess.run([binary, "--benchmark-" + scope], capture_output=True, timeout=90, check=True)
    sample = json.loads(result.stdout)
    if sample["scope"] != scope:
        raise ValueError("Both builds must use the same scope")
    return sample

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sweep", type=Path, default=Path(__file__).resolve().parents[1] / "dist/Sweep.app/Contents/MacOS/Sweep")
    parser.add_argument("--baseline", type=Path, help="Older Sweep executable with the benchmark entry point")
    parser.add_argument("--scope", choices=["junk", "cleanup"], default="junk")
    parser.add_argument("--runs", type=int, choices=range(1, 11), default=3)
    parser.add_argument("--reference", type=Path, help="Independent comparison observations in JSON")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    binaries = {"Sweep": args.sweep}
    if args.baseline:
        binaries["Previous Sweep"] = args.baseline
    runs = {name: [] for name in binaries}
    for i in range(args.runs):
        order = list(binaries)
        if i % 2:
            order.reverse()
        for name in order:
            runs[name].append(scan(binaries[name], args.scope))
    if args.reference:
        reference = json.loads(args.reference.read_text())
        if reference["scope"] != args.scope or len(reference["runs"]) != args.runs:
            parser.error("Reference scope and run count must match")
        if reference["name"] in runs:
            parser.error("Reference needs a distinct name")
        runs[reference["name"]] = reference["runs"]
    fields = ["seconds", "peakRSSBytes", "foundBytes", "selectedBytes", "protectedSelections",
              "reviewedRows", "falsePositives", "reclaimedBytes"]
    medians = {}
    for name, samples in runs.items():
        medians[name] = {}
        for field in fields:
            values = [s.get(field) for s in samples]
            if all(isinstance(v, (int, float)) and v >= 0 for v in values):
                medians[name][field] = statistics.median(values)
    print(json.dumps(medians, indent=2))
    if args.output:
        args.output.write_text(json.dumps(dict(scope=args.scope, medians=medians, runs=runs), indent=2) + "\n")

if __name__ == "__main__":
    main()
