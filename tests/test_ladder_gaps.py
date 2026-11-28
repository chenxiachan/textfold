"""What a generation came back without is kept as a gap, and the next generation asks for that alone (#151: a book's
generation that ran out of its agent's quota part-way kept the paragraphs it had no reply for at their first sentences,
stored as if the model had written them; nothing told the reader, and nothing asked again short of folding the whole
book again). A part not answered, a paragraph left out of its reply, a section's own line, the links: each is a gap of
the layer (store.save_en), the reader is told how many (meta.gaps, as for a translation), and generating the text in
its own language again asks for those, the rest kept. A paragraph the model wrote nothing for is no gap. A model that
stands in for one, a data folder of its own; no network.

Run from the repo root:
    python3 -m unittest discover tests
"""
import re
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

from textfold import llm, local, pipeline, store

CFG = {"kind": "api", "id": "fake/levels", "effort": "none"}
TEXT = """# Notes on folding

## Introduction

Readers skim long papers. They miss the argument.

A ladder of levels helps them. Each level keeps the one below it.

## Method

We fold each paragraph into a takeaway. The takeaway is one line.

We check the folds by hand.
"""


class Model:
    """Answers the level prompts: every unit it is shown, its takeaway "Point <its first words>"; a section's line asked
    alone, "The whole section"; the links, none. fail: the sections whose calls fail; leave: the first words of a
    paragraph it leaves out of its reply; blank: those of one it writes nothing for; line: its sections' own lines fail;
    links: its links fail. asked: the sections asked for (and whether anew), lines and links: theirs."""
    def __init__(self, fail=(), leave=None, blank=None, line=False, links=False):
        self.fail, self.leave, self.blank, self.line, self.links = set(fail), leave, blank, line, links
        self.asked, self.lines, self.linked = [], [], 0
        self.lock = threading.Lock()

    def __call__(self, prompt, schema, model, cache_dir, force=False, timeout=900, system=None):
        if "links" in schema["properties"]:
            with self.lock:
                self.linked += 1
            if self.links:
                raise RuntimeError("timed out")
            return {"out": {"links": []}, "cost": 0}, False
        sec = re.search(r"^This section: (.*)$", prompt, re.M).group(1)
        if "units" not in schema["properties"]:
            with self.lock:
                self.lines.append(sec)
            if self.line:
                raise RuntimeError("usage limit reached")
            return {"out": {"section": {"takeaway": "The whole section", "topic": "whole section"}}, "cost": 0}, False
        units = re.findall(r"^\[U(\d+)\][^\n]*\n  0: ([^\n]*)", prompt, re.M)
        with self.lock:
            self.asked.append((sec, force))
        if any(name in sec for name in self.fail):
            raise RuntimeError("usage limit reached")
        out = [{"id": f"U{n}", "role": "claim", "takeaway": "" if self.blank and t.startswith(self.blank) else "Point " + " ".join(t.split()[:3]),
                "topic": "Point", "reason": "", "evidence": [0]} for n, t in units if not (self.leave and t.startswith(self.leave))]
        return {"out": {"section": {"takeaway": f"A part of {len(units)} units", "topic": "part"}, "units": out}, "cost": 0}, False


class Gaps(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        p = mock.patch.object(store, "DATA", self.tmp / "data")
        p.start()
        self.addCleanup(p.stop)

    def generate(self, model, text=TEXT):
        self.pid = getattr(self, "pid", None) or local.import_text(text)
        with mock.patch.object(llm, "call", model):
            pipeline.generate(self.pid, None, CFG)
        return store.read(self.pid, "en")

    def units(self, title):
        doc = store.assemble(self.pid)
        return [doc["units"][uid] for c in doc["chunks"] if c["title"] == title for uid in c["units"]]

    def test_a_section_not_answered_is_a_gap_and_alone_asked_for_again(self):
        en = self.generate(Model(fail=["Method"]))
        method = [u["id"] for u in self.units("Method")]
        self.assertEqual(en["gaps"], {"units": sorted(method)})
        self.assertEqual(store.assemble(self.pid)["meta"]["gaps"], {"en": 2})   # (what the reader is told)
        intro = {u["id"]: u["lad"] for u in self.units("Introduction")}
        model = Model()
        en = self.generate(model)
        self.assertEqual([s for s, _ in model.asked], ["Method"])   # (that section, nothing else)
        self.assertEqual(model.linked, 0)   # (its links were made: not asked again)
        self.assertNotIn("gaps", en)
        self.assertNotIn("gaps", store.assemble(self.pid)["meta"])
        self.assertTrue(all(u["lad"]["role"] == "claim" for u in self.units("Method")))
        self.assertEqual({u["id"]: u["lad"] for u in self.units("Introduction")}, intro)   # (the rest as it was)
        model = Model()
        self.generate(model)   # no gaps: nothing asked
        self.assertEqual((model.asked, model.lines, model.linked), ([], [], 0))

    def test_a_paragraph_the_model_wrote_nothing_for_is_no_gap(self):
        en = self.generate(Model(blank="We check the folds"))
        self.assertNotIn("gaps", en)
        self.assertEqual(self.units("Method")[1]["lad"]["model"], "local")   # (its own first sentence, as before)

    def test_a_paragraph_left_out_is_a_gap_asked_for_anew(self):
        en = self.generate(Model(leave="We check the folds"))
        uid = self.units("Method")[1]["id"]
        self.assertEqual(en["gaps"], {"units": [uid]})
        model = Model()
        en = self.generate(model)
        self.assertEqual(model.asked, [("Method", True)])   # (anew: the reply kept left it out)
        self.assertNotIn("gaps", en)
        self.assertEqual(self.units("Method")[1]["lad"]["role"], "claim")

    def test_a_sections_own_line_that_failed_is_asked_for_alone(self):
        long = "\n\n".join(f"Row {k} reads a value of its own." for k in range(90))   # (in parts: its line, one call more)
        en = self.generate(Model(line=True), f"# A book\n\n## Long\n\n{long}\n\n## Short\n\nOne line here.\n")
        cid = next(c["id"] for c in store.assemble(self.pid)["chunks"] if c["title"] == "Long")
        self.assertEqual(en["gaps"], {"chunks": [cid]})
        model = Model()
        en = self.generate(model)
        self.assertEqual((model.asked, model.lines), ([], ["Long"]))   # (the line alone: its paragraphs were answered)
        self.assertNotIn("gaps", en)
        self.assertIsNotNone(en["chunks"][cid])

    def test_links_that_failed_are_a_gap_asked_for_alone(self):
        en = self.generate(Model(links=True))
        self.assertEqual(en["gaps"], {"links": True})
        self.assertEqual(store.assemble(self.pid)["meta"]["gaps"], {"en": 1})
        model = Model()
        en = self.generate(model)
        self.assertEqual((model.asked, model.lines, model.linked), ([], [], 1))
        self.assertNotIn("gaps", en)

    def test_asked_again_and_failed_again_nothing_is_written(self):
        version = self.generate(Model(fail=["Method"]))["version"]
        with self.assertRaisesRegex(RuntimeError, "usage limit reached"):   # (the reader is told why)
            self.generate(Model(fail=["Method"]))
        self.assertEqual(store.read(self.pid, "en")["version"], version)

    def test_links_asked_again_and_failed_again_nothing_is_written(self):
        version = self.generate(Model(links=True))["version"]   # (the levels made; the links a gap)
        model = Model(links=True)
        self.generate(model)   # (an extra: failed again, the generation does not fail, #91)
        self.assertEqual(model.linked, 1)
        self.assertEqual(store.read(self.pid, "en")["version"], version)

    def test_without_a_model_a_text_with_gaps_still_opens(self):
        self.generate(Model(fail=["Method"]))
        with mock.patch.object(llm, "call") as call:
            self.assertEqual(pipeline.generate(self.pid, None, None), self.pid)
        call.assert_not_called()
        self.assertEqual(store.assemble(self.pid)["meta"]["gaps"], {"en": 2})


if __name__ == "__main__":
    unittest.main()
