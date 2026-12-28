#!/usr/bin/env python3
"""Prints what a test run's `measure` blocks measured and how long those tests took, from its result bundle:
`xcodebuild -quiet` doesn't.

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


def seconds(nodes: list, measured: set[str]) -> float:
    """How long the tests that measured something took."""
    return sum((node.get("durationInSeconds") or 0) if node.get("nodeIdentifier", "").rstrip("()") in measured
               else seconds(node.get("children", []), measured) for node in nodes)


def read(kind: str, bundle: str):
    result = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", kind, "--path", bundle],
                            capture_output=True, text=True)
    return json.loads(result.stdout)


if __name__ == "__main__":
    # Never fails the test run it reports on.
    try:
        tests = read("metrics", sys.argv[1])
        print("\n".join(rows(tests)) or "No measurements")
        measured = {test.get("testIdentifier", "").rstrip("()") for test in tests}
        print(f"The tests that measured took {seconds(read('tests', sys.argv[1])['testNodes'], measured):.0f} s")
    except (ValueError, AttributeError, KeyError) as error:
        print(f"No measurements: {error!r}")
