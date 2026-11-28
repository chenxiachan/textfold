"""A conversion that is slow at work is told from one that has stopped (#113: a fast conversion at 0/0 for fourteen
minutes, its log forty copies of one warning). The jobs list says how long a conversion has run and how long since its
engine last wrote a line, a bar of any pass counted; the log keeps a line written again and again, its numbers aside,
once with how many times, so what came before it stays. In a data folder of its own; the engine is not run.

Run from the repo root:
    python3 -m unittest discover tests
"""
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from textfold import engine, server, store

WARNING = "Explicitly closing <PdfBitmap uninitialized pypdfium2._raw.FPDF_BITMAP at 0x{:x}> @ foreign. This is a potentially unsafe operation!"


class Heard(unittest.TestCase):
    def test_every_line_the_engine_writes_is_reported(self):
        said = []

        def run(cmd, env, log, stop, on_line=None):
            for line in (WARNING.format(0x1f00), "Layout Predict:  50%|#####     | 1/2", "Two Step Extraction:  40%|####      | 2/5",
                         WARNING.format(0x2a40)):
                on_line(line)
            raise RuntimeError("stop here")   # (what it writes after: not what this test is about)
        with tempfile.TemporaryDirectory() as t, mock.patch.object(engine, "where", return_value=Path(t)), \
                mock.patch.object(engine, "_repin"), mock.patch.object(engine, "_run", side_effect=run):
            with self.assertRaisesRegex(RuntimeError, "stop here"):
                engine.convert("a.pdf", Path(t) / "out", progress=lambda *a: said.append(a))
        self.assertEqual(said, [("convert", 0, 0)] * 3 + [("convert", 2, 5)] * 2)   # (its pages kept from the bar that counts them)


class Jobs(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        for p in (mock.patch.object(store, "DATA", Path(tmp.name)), mock.patch.object(server.threading, "Thread")):
            p.start()   # (no workers: the jobs stay as they are put)
            self.addCleanup(p.stop)
        self.jobs = server.Jobs()

    def test_a_warning_written_again_is_counted_once(self):
        job = self.jobs.convert("pdf-0123456789abcdef", "a.pdf", "a.pdf", None, tier="fast")
        log = self.jobs._log(job)
        log("Loading the layout model")
        for k in range(45):
            log(WARNING.format(0x10000 + 16 * k))
        self.assertEqual(job["log"], ["Loading the layout model", WARNING.format(0x10000 + 16 * 44) + " (×45)"])
        log("Page 1 of 9")
        log("Traceback (most recent call last):")
        self.assertEqual(len(job["log"]), 4)

    def test_how_long_it_has_run_and_since_its_engine_last_wrote(self):
        now = time.time()
        conv = self.jobs.convert("pdf-0123456789abcdef", "a.pdf", "a.pdf", None, tier="fast")
        conv.update(status="running", started=now - 900, said=now - 300)
        install = self.jobs.install_engine()
        install.update(status="running", started=now - 120, said=now - 120)
        gen = self.jobs.submit("2401.00001", "zh", False)
        gen.update(status="running", started=now - 60)
        listed = {j["id"]: j for j in self.jobs.list()}
        self.assertAlmostEqual(listed[conv["id"]]["ran"], 900, delta=2)
        self.assertAlmostEqual(listed[conv["id"]]["quiet"], 300, delta=2)
        self.assertNotIn("quiet", listed[install["id"]])   # (its bars of a download are not watched)
        self.assertAlmostEqual(listed[install["id"]]["ran"], 120, delta=2)
        self.assertNotIn("ran", listed[gen["id"]])
        self.assertNotIn("ran", conv)   # (the job itself is not changed by being listed)
        self.jobs._progress(conv, self.jobs.stops[conv["id"]])("convert", 0, 0)
        self.assertLess({j["id"]: j for j in self.jobs.list()}[conv["id"]]["quiet"], 2)   # a line just written


if __name__ == "__main__":
    unittest.main()
