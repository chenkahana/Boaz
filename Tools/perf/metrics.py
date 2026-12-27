#!/usr/bin/env python3
"""Prints what a test run's `measure` blocks measured, from its result bundle: `xcodebuild -quiet` doesn't.

Usage: python3 Tools/perf/metrics.py build/UITestResults.xcresult
"""
import json
import statistics
import subprocess
import sys


def rows(tests: list) -> list[str]:
    lines = []
    for test in tests:
        name = test.get("testIdentifier", "").rstrip("()")
        for run in test.get("testRuns", []):
            for metric in run.get("metrics", []):
                values = metric.get("measurements", [])
                if values:
                    lines.append(f"METRIC {name} | {metric.get('displayName')} | median {statistics.median(values):.4g} "
                                 f"{metric.get('unitOfMeasurement')} | {min(values):.4g} to {max(values):.4g} | n={len(values)}")
    return lines


if __name__ == "__main__":
    # Never fails the test run it reports on.
    result = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "metrics", "--path", sys.argv[1]],
                            capture_output=True, text=True)
    try:
        print("\n".join(rows(json.loads(result.stdout))) or "No measurements")
    except (ValueError, AttributeError) as error:
        print(f"No measurements: {error} {result.stderr.strip()}")
