"""Read built-in display presentation intervals inside the physical-device XCTest pinch windows."""

import argparse
from datetime import datetime
import json
from math import ceil
from pathlib import Path
import re
import xml.etree.ElementTree as ET


def pinch_windows(log, trace_start):
    case = r"Test Case '-\[ReaderHitches.ReaderHitches testLevelChanges\]'"
    match = re.search(case + r" started\.(.*?)" + case + r" passed", log, re.DOTALL)
    if not match or "** TEST SUCCEEDED **" not in log:
        raise ValueError("A passing ReaderHitches.testLevelChanges log is required.")
    log = match[1]
    test_start = re.search(r"Start Test at ([\d-]+ [\d:.]+)", log)
    if not test_start:
        raise ValueError("The XCTest log is missing its start time.")
    offset = datetime.fromisoformat(test_start[1]).replace(tzinfo=trace_start.tzinfo) - trace_start
    windows = re.findall(r"t =\s*([\d.]+)s\s+Pinching with rect[^\n]+\n\s*t =\s*([\d.]+)s\s+Wait for", log)
    if len(windows) != 6 or any(float(start) >= float(end) for start, end in windows):
        raise ValueError("Expected one warm-up and five completed, measured pinch windows.")
    return [(offset.total_seconds() + float(start), offset.total_seconds() + float(end))
            for start, end in windows[1:]]


def presentation_times(surfaces):
    rows = ET.parse(surfaces).getroot()
    nodes = {node.get("id"): node for node in rows.iter() if node.get("id")}
    times = set()
    for row in rows.iter("row"):
        start = row.find("start-time")
        display = row.find("display-name")
        if start is None or display is None:
            continue
        if display.get("ref"):
            display = nodes[display.get("ref")]
        if display.get("fmt", "").startswith("Built-In Display"):
            if start.get("ref"):
                start = nodes[start.get("ref")]
            times.add(int(start.text) / 1e9)
    return sorted(times)


def summarize(toc, surfaces, log):
    summary = ET.parse(toc).find(".//summary")
    trace_start = datetime.fromisoformat(summary.findtext("start-date"))
    trace_end = datetime.fromisoformat(summary.findtext("end-date"))
    duration = (trace_end - trace_start).total_seconds()
    timestamps = presentation_times(surfaces)
    gaps = []
    counts = []
    for start, end in pinch_windows(log.read_text(), trace_start):
        if start < 0 or end > duration:
            raise ValueError("The trace started late or ended before the measured gestures finished.")
        frames = [stamp for stamp in timestamps if start <= stamp <= end]
        if len(frames) < 2:
            raise ValueError("The trace must cover every measured gesture with built-in display swaps.")
        counts.append(len(frames))
        gaps.extend((b - a) * 1000 for a, b in zip(frames, frames[1:]))
    gaps.sort()
    return {"presentations_per_pinch": counts, "intervals": len(gaps),
            "p50_ms": round(gaps[ceil(len(gaps) * .5) - 1], 2),
            "p95_ms": round(gaps[ceil(len(gaps) * .95) - 1], 2),
            "worst_ms": round(max(gaps), 2)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ["toc", "surfaces", "log"]:
        parser.add_argument(arg, type=Path)
    args = parser.parse_args()
    print(json.dumps(summarize(args.toc, args.surfaces, args.log), indent=2))
