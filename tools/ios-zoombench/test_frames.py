import tempfile
import unittest
from datetime import datetime
from pathlib import Path

from frames import pinch_windows, summarize


def log_for(starts):
    case = "Test Case '-[ReaderHitches.ReaderHitches testLevelChanges]'"
    windows = "".join(f"t = {s}.00s Pinching with rect {{50,50}}\nt = {s}.75s Wait for app\n"
                      for s in starts)
    return (f"{case} started.\nt = 0.00s Start Test at 2026-12-02 12:00:00.000\n"
            f"{windows}{case} passed (8 seconds).\n** TEST SUCCEEDED **")


class FrameTests(unittest.TestCase):
    def test_rejects_missing_pinches_and_failed_tests(self):
        start = datetime.fromisoformat("2026-12-02T12:00:00-05:00")
        for log in [log_for(range(5)), log_for(range(6)).replace("passed", "failed")]:
            with self.subTest(log=log), self.assertRaises(ValueError):
                pinch_windows(log, start)

    def test_counts_only_distinct_builtin_swaps_within_each_measured_pinch(self):
        with tempfile.TemporaryDirectory() as tmp:
            log, toc, surfaces = [Path(tmp) / f for f in ["test.log", "toc.xml", "surfaces.xml"]]
            log.write_text(log_for(range(6)))
            rows = []
            for i in range(1, 6):
                rows.extend([
                    f'<row><start-time id="t{i}">{i * 10**9}</start-time>'
                    '<display-name ref="builtin"/></row>',
                    f'<row><start-time ref="t{i}"/><display-name ref="builtin"/></row>',
                    f'<row><start-time>{i * 10**9 + 20_000_000}</start-time>'
                    '<display-name ref="builtin"/></row>',
                    f'<row><start-time>{i * 10**9 + 30_000_000}</start-time>'
                    '<display-name fmt="External"/></row>',
                ])
            surfaces.write_text('<data><display-name id="builtin" fmt="Built-In Display"/>'
                                + ''.join(rows) + '</data>')
            summary = ('<summary><start-date>2026-12-02T12:00:00-05:00</start-date>'
                       '<end-date>2026-12-02T12:00:%s-05:00</end-date></summary>')
            toc.write_text("<toc>" + summary % "06" + "</toc>")
            self.assertEqual(summarize(toc, surfaces, log), {
                "presentations_per_pinch": [2] * 5, "intervals": 5,
                "p50_ms": 20, "p95_ms": 20, "worst_ms": 20,
            })
            toc.write_text("<toc>" + summary % "05.500" + "</toc>")
            with self.assertRaisesRegex(ValueError, "ended before"):
                summarize(toc, surfaces, log)
