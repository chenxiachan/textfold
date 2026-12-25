import json
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

from textfold import epmc, fetch, identifiers, library, pdf, server, store


class IdentifierImport(unittest.TestCase):
    def test_citation_forms_share_ids_and_preserve_balanced_doi_suffixes(self):
        refs, repeats, unknown = identifiers.extract(
            "arXiv:1706.03762v3; https://arxiv.org/pdf/1706.03762.pdf\n"
            "https://doi.org/10.48550/arXiv.1706.03762\n"
            "(doi:10.1234%2FABC(2)). 10.1234/abc(2),PMC7778976\n"
            "https://arxiv.org/abs/hep-th/9901001v2 PMID:12345678\n"
            "https://pubmed.ncbi.nlm.nih.gov/12345678/ PPR1212834\nunknown")
        self.assertEqual(refs, ["1706.03762", "10.1234/ABC(2)", "PMC7778976", "hep-th/9901001", "PMID:12345678", "PPR1212834"])
        self.assertEqual((repeats, unknown), (4, ["unknown"]))

    def test_legacy_arxiv_and_pubmed_resolve(self):
        pid = store.resolve("arXiv:hep-th/9901001v2")
        self.assertTrue(store.valid_id(pid))
        self.assertEqual(store.resolve(pid), pid)
        self.assertEqual(fetch.arxiv_ref(pid), "hep-th/9901001")
        self.assertEqual(next(pdf.candidates(pid, {})), "https://arxiv.org/pdf/hep-th/9901001")
        data = {"resultList": {"result": [{"isOpenAccess": "Y", "fullTextIdList": {"fullTextId": ["PMC7778976"]}}]}}
        with patch.object(epmc, "_get", return_value=json.dumps(data).encode()):
            self.assertEqual(store.resolve("PMID:12345678"), "pmc7778976")

    def test_batch_nested_filing_existing_and_partial_failure(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(store, "DATA", Path(tmp)), patch.object(threading.Thread, "start"):
            jobs = server.Jobs()
            parent = library.change({"op": "new", "name": "Parent"})["folders"][0]["id"]
            with self.assertRaises(ValueError):
                jobs.batch_import("no identifiers", "zh", parent, "Empty")
            self.assertEqual(len(library.folders()["folders"]), 1)
            existing = "2301.00001"
            library.file_import(existing, parent)
            with patch.object(store, "readable", side_effect=lambda pid: pid == existing), patch.object(epmc, "by_doi", side_effect=ValueError("no-fulltext")):
                batch = jobs.batch_import("2301.00001 10.1234/missing 2302.00002", "zh", parent, "Batch")
                jobs._dispatch_batch(batch, threading.Event())
            child = jobs.items[batch["entries"][2]["job"]]
            d = store.pdir(child["pid"])
            d.mkdir(parents=True)
            (d / "meta.json").write_text('{"title":"Paper"}')
            jobs._progress(child, threading.Event())("parse", 0, 1)
            report = jobs.batch_report(batch["id"])
            self.assertEqual(report["entries"][0]["state"], "existing")
            self.assertEqual(report["entries"][1]["error"], "no-fulltext")
            folders = library.folders()
            self.assertEqual(folders["folders"][-1]["parent"], parent)
            self.assertEqual(folders["of"], {existing: parent, child["pid"]: batch["folder"]})
            library.redirect_import(child["pid"], "pdf-0123456789abcdef")
            self.assertEqual(library.folders()["of"]["pdf-0123456789abcdef"], batch["folder"])
            other = jobs.batch_import("2302.00002", "en", parent, None)
            self.assertEqual(other["folder"], parent)
            self.assertEqual(len(library.folders()["folders"]), 2)

    def test_batch_queue_history_and_pdf_followup(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(store, "DATA", Path(tmp)), patch.object(threading.Thread, "start"):
            jobs = server.Jobs()
            first = jobs.batch_import("2301.00001", None, None, None)
            second = jobs.batch_import("2301.00002", "zh", None, None)
            self.assertTrue(jobs.q.empty())
            self.assertEqual(jobs.batch_queue.get_nowait(), first["id"])
            self.assertEqual([row["id"] for row in jobs.recent_batches()], [second["id"], first["id"]])
            self.assertNotIn("refs", jobs.recent_batches(1)[0])
            jobs._dispatch_batch(first, threading.Event())
            child = jobs.items[jobs.q.get_nowait()]
            conversion = jobs._new(jobs.eq, kind="convert")
            followup = jobs.submit("2301.00003", "zh", False)
            child.update(status="moved", next=conversion["id"])
            conversion.update(status="done", next=followup["id"])
            self.assertEqual(jobs.batch_report(first["id"])["entries"][0]["state"], "queued")
            followup.update(status="error", readable=True, error="no-model")
            report = jobs.batch_report(first["id"])
            self.assertTrue(report["entries"][0]["readable"])
            self.assertEqual(report["entries"][0]["error"], "no-model")

    def test_restarted_batch_preserves_results_and_unresolved_identifiers(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(store, "DATA", Path(tmp)), patch.object(threading.Thread, "start"):
            jobs = server.Jobs()
            original = jobs.batch_import("2301.00001 2301.00002 2301.00003", "zh", None, "Reading")
            stop = threading.Event()
            def resolve(ref):
                if ref.endswith("003"):
                    stop.set()
                return ref
            with patch.object(store, "resolve", side_effect=resolve), self.assertRaises(server.llm.Stopped):
                jobs._dispatch_batch(original, stop)
            child = jobs.items[jobs.q.get_nowait()]
            child["status"] = "done"
            jobs._checkpoint_import(child)
            doc = store.pdir("2301.00002")
            doc.mkdir(parents=True)
            (doc / "meta.json").write_text("{}")
            (doc / "source.html").write_text("original")
            fresh = server.Jobs()
            self.assertEqual([row["id"] for row in fresh.recent_batches()], [original["id"]])
            report = fresh.batch_report(original["id"])
            self.assertEqual((report["status"], report["folder"], report["lang"]), ("interrupted", original["folder"], "zh"))
            self.assertEqual([r["state"] for r in report["entries"]], ["done", "interrupted", "interrupted"])
            self.assertEqual([r["readable"] for r in report["entries"][1:]], [True, False])
            self.assertTrue(fresh.q.empty() and fresh.batch_queue.empty())

    def test_history_retains_thirty_batches_and_honors_user_stop(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(store, "DATA", Path(tmp)), patch.object(threading.Thread, "start"):
            jobs = server.Jobs()
            ids = [jobs.batch_import("2301.00001", None, None, None)["id"] for _ in range(31)]
            jobs.stop(ids[-1])
            fresh = server.Jobs()
            self.assertEqual([r["id"] for r in fresh.recent_batches()], ids[:0:-1])
            self.assertIsNone(fresh.batch_report(ids[0]))
            self.assertEqual(fresh.batch_report(ids[-1])["entries"][0]["state"], "stopped")
