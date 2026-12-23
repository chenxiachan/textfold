"""Where an arXiv paper is read from first, as the reader chose in Settings (arxiv_source): arXiv's HTML (the default),
ar5iv's, or its PDF; the others follow. No network: arXiv and ar5iv answer from here, and the server's job runs with
the pipeline and the PDF's download stood in for.
Run from the repo root:
    python3 -m unittest tests.test_arxiv_source
"""
import email.message
import json
import os
import queue
import site
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from unittest import mock

from textfold import fetch, models, pipeline, server, store

ROOT = Path(__file__).resolve().parent.parent
PID = "2512.23916"
ARXIV, AR5IV = f"https://arxiv.org/html/{PID}", f"https://ar5iv.labs.arxiv.org/html/{PID}"
PAGE = b'<html><article class="ltx_document"><p class="ltx_p">Body</p></article></html>'
ABS = b'<meta name="citation_title" content="A paper"><meta name="citation_author" content="Chen, Xia">'


class Response:
    def __init__(self, body, url):
        self.body, self.url = body, url
        self.headers = email.message.Message()

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def read(self, amt=None):
        return self.body if amt is None else self.body[:amt]

    def geturl(self):
        return self.url


def missing(url):
    return urllib.error.HTTPError(url, 404, "Not Found", email.message.Message(), None)


class Order(unittest.TestCase):
    def fetched(self, first, pages):
        """The paper fetched with `first`, arXiv and ar5iv answering `pages` (url: body, or None for a 404): the addresses
        asked for its HTML, and its meta.json (None: the 404 raised)."""
        asked = []

        def answer(req, timeout=None):
            url = req.full_url
            if "/abs/" in url:
                return Response(ABS, url)
            asked.append(url)
            if pages.get(url) is None:
                raise missing(url)
            return Response(pages[url], url)

        with tempfile.TemporaryDirectory() as tmp, mock.patch("urllib.request.urlopen", side_effect=answer), \
                mock.patch("textfold.fetch.time.sleep"):
            try:
                d = fetch.fetch(PID, Path(tmp), first=first)
            except urllib.error.HTTPError as e:
                self.assertEqual((e.code, e.url), (404, ARXIV))   # (arXiv's: the paper is then read from its PDF)
                return asked, None
            return asked, json.loads((d / "meta.json").read_text(encoding="utf-8"))

    def test_arxiv_first_by_default_and_ar5iv_when_arxiv_has_none(self):
        asked, meta = self.fetched("html", {ARXIV: PAGE, AR5IV: PAGE})
        self.assertEqual((asked, meta["html_url"]), ([ARXIV], ARXIV))
        asked, meta = self.fetched("html", {AR5IV: PAGE})
        self.assertEqual((asked, meta["html_url"]), ([ARXIV, AR5IV], AR5IV))
        self.assertEqual(self.fetched(None, {ARXIV: PAGE})[0], [ARXIV])   # (a settings file from before: the default)

    def test_ar5iv_first_when_chosen(self):
        asked, meta = self.fetched("ar5iv", {ARXIV: PAGE, AR5IV: PAGE})
        self.assertEqual((asked, meta["html_url"], meta["title"]), ([AR5IV], AR5IV, "A paper"))

    def test_ar5iv_first_then_arxiv_when_ar5iv_has_none(self):
        for label, ar5iv in (("not there", None), ("not the paper's text", b"<html><body>No HTML</body></html>")):
            with self.subTest(label):
                asked, meta = self.fetched("ar5iv", {ARXIV: PAGE, AR5IV: ar5iv})
                self.assertEqual((asked, meta["html_url"]), ([AR5IV, ARXIV], ARXIV))

    def test_neither_has_it_and_ar5iv_is_asked_once(self):
        for first in ("html", "ar5iv"):
            with self.subTest(first):
                asked, meta = self.fetched(first, {})
                self.assertIsNone(meta)
                self.assertEqual(sorted(asked), sorted([ARXIV, AR5IV]))

    def test_the_pipeline_fetches_with_the_setting(self):
        class Fetched(Exception):
            pass

        for chosen in ("html", "ar5iv", "pdf"):
            with self.subTest(chosen), mock.patch.object(models, "load_settings", return_value={"arxiv_source": chosen}), \
                    mock.patch.object(pipeline, "fetch", side_effect=Fetched) as f, self.assertRaises(Fetched):
                pipeline.generate(PID, "en", None)
            self.assertEqual(f.call_args.kwargs["first"], chosen)   # (pdf: arXiv's HTML first, if its PDF is out of reach)


class PdfFirst(unittest.TestCase):
    def run_job(self, chosen, pid=PID, pdf_ok=True, have=None):
        """One generate job through the server's worker: the PDF's addresses asked, the papers generated, and the job."""
        jobs = server.Jobs.__new__(server.Jobs)
        jobs.items, jobs.stops, jobs.q = {}, {}, queue.Queue()
        jobs.document_locks = [threading.Lock()]
        jobs.watch_lock, jobs.batch_watch = threading.Lock(), {}
        job = {"id": "j-1", "kind": "generate", "pid": pid, "lang": "en", "force": False, "status": "queued", "log": []}
        jobs.items["j-1"], jobs.stops["j-1"] = job, threading.Event()
        asked, made = [], []

        def link(j, url=None):
            asked.append(url)
            if not pdf_ok:
                raise ValueError("not-pdf")
            j.update(status="moved", next="j-2", finished=time.time())

        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(store, "DATA", Path(tmp)), \
                mock.patch.object(store, "library_root", return_value=Path(tmp)), \
                mock.patch.object(models, "load_settings", return_value={"arxiv_source": chosen}), \
                mock.patch.object(models, "resolve", side_effect=RuntimeError("no model")), \
                mock.patch.object(pipeline, "generate", side_effect=lambda p, *a, **k: made.append(p)), \
                mock.patch.object(jobs, "_pdf_link", side_effect=link, create=True):
            if have:
                store.pdir(pid).mkdir(parents=True)
                (store.pdir(pid) / have).write_text("{}", encoding="utf-8")
            jobs.q.put("j-1")
            threading.Thread(target=jobs.work, daemon=True).start()
            for _ in range(200):
                if job["status"] not in ("queued", "running"):
                    break
                time.sleep(0.01)
        return asked, made, job["status"]

    def test_its_pdf_first_when_chosen(self):
        self.assertEqual(self.run_job("pdf"), ([f"https://arxiv.org/pdf/{PID}"], [], "moved"))

    def test_its_html_when_its_pdf_is_out_of_reach(self):
        self.assertEqual(self.run_job("pdf", pdf_ok=False), ([f"https://arxiv.org/pdf/{PID}"], [PID], "done"))

    def test_a_paper_in_the_library_stays_as_it_was_read(self):
        for have in ("meta.json", "source.html"):
            with self.subTest(have):
                self.assertEqual(self.run_job("pdf", have=have), ([], [PID], "done"))

    def test_not_for_other_choices_or_other_texts(self):
        self.assertEqual(self.run_job("html"), ([], [PID], "done"))
        self.assertEqual(self.run_job("ar5iv"), ([], [PID], "done"))
        self.assertEqual(self.run_job("pdf", pid="web-0123456789abcdef"), ([], ["web-0123456789abcdef"], "done"))


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Setting(unittest.TestCase):
    """The choice through the server's settings, on a server of its own (its own HOME and data folder; no model)."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.home, data = Path(cls.tmp.name) / "home", Path(cls.tmp.name) / "data"
        cls.home.mkdir()
        cls.port = free_port()
        env = {**os.environ, "HOME": str(cls.home), "USERPROFILE": str(cls.home), "LOCALAPPDATA": str(cls.home / "AppData" / "Local"),
               "TEXTFOLD_DATA": str(data), "TEXTFOLD_NO_MODELS": "1", "PYTHONUSERBASE": site.getuserbase()}
        cls.proc = subprocess.Popen([sys.executable, "-m", "textfold", "serve", "--port", str(cls.port)], cwd=ROOT, env=env,
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(100):
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{cls.port}/api/papers", timeout=1)
                break
            except OSError:
                time.sleep(0.1)

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait(timeout=10)
        cls.tmp.cleanup()

    def call(self, path, body=None):
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", data=None if body is None else json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.loads(r.read())

    def test_chosen_kept_and_reported(self):
        self.assertEqual(self.call("/api/models")["arxivSource"], "html")
        self.assertEqual(self.call("/api/settings", {"arxiv_source": "ar5iv"})["arxivSource"], "ar5iv")
        saved = json.loads((self.home / ".textfold" / "settings.json").read_text(encoding="utf-8"))
        self.assertEqual(saved["arxiv_source"], "ar5iv")
        self.assertEqual(self.call("/api/settings", {"arxiv_source": "elsewhere"})["arxivSource"], "ar5iv")   # (not one: unchanged)
        self.assertEqual(self.call("/api/settings", {"pdf_tier": "fast"})["arxivSource"], "ar5iv")   # (another setting leaves it)
        self.assertEqual(self.call("/api/settings", {"arxiv_source": "pdf"})["arxivSource"], "pdf")


if __name__ == "__main__":
    unittest.main()
