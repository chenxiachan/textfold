"""A text shared by a link, brought into another library (received.py): the page Download makes, read back into a
paper of its own with its levels, its translations, the notes chosen and its PDF, as the sender's TextFold made them;
what in it could run, stripped as it comes; a link fetched only from the share server (share.received); and the app's
routes for it (/api/receive, a saved page dropped on the landing, the reader's page of what came).

Run from the repo root:
    python3 -m unittest discover tests
"""
import base64
import gzip
import http.client
import json
import re
import shutil
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

from textfold import build, kinds, library, local, notes, pdf, received, server, share, store

TEXT = "# A text to share\n\n## Its part\n\nA paragraph with $x^2$ and a [link](https://example.org).\n\nA second one, a < b.\n"
PDF = b"%PDF-1.5\n%%EOF\n"
DATA = re.compile(r'(<script type="application/json" id="paper-data">)(.*?)(</script>)', re.S)


def with_data(html, change):
    """html with its paper-data changed by change(data) (a page made by hand)."""
    def put(m):
        data = json.loads(m.group(2))
        change(data)
        return m.group(1) + json.dumps(data, ensure_ascii=False).replace("</", "<\\/") + m.group(3)
    return DATA.sub(put, html, count=1)


class Library:
    """One library's folder, made the one in use while it is entered."""
    def __init__(self, root):
        self.root = root
        root.mkdir(parents=True, exist_ok=True)

    def __enter__(self):
        self.patches = [mock.patch.object(store, "DATA", self.root / "data"),
                        mock.patch.object(store, "library_root", return_value=self.root)]
        for p in self.patches:
            p.start()
        return self

    def __exit__(self, *a):
        for p in self.patches:
            p.stop()


class Base(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.sender, self.here = Library(self.tmp / "sender"), Library(self.tmp / "here")
        self.pdf = self.tmp / "paper.pdf"
        self.pdf.write_bytes(PDF)

    def shared(self, kinds=("hl", "note", "ask"), with_pdf=True, name=None):
        """A text in the sender's library, its levels written, one translation and three notes, and the page Download
        makes of it: (its id there, the page, the doc as the sender's reader has it)."""
        with self.sender:
            pid = local.import_text(TEXT)
            doc = store.assemble(pid)
            store.save_en(doc, "a-model")
            doc = store.assemble(pid)
            en = store.read(pid, "en")["version"]
            for u in doc["units"].values():
                u.setdefault("tr", {})["zh"] = {"brief": [{"t": "一段"}], "full": [{"t": "一段话"}]}
            for c in doc["chunks"]:
                c.setdefault("tr", {})["zh"] = {"line": "它的部分"}
            doc["meta"].setdefault("titles", {})["zh"] = "一篇要分享的文字"
            store.save_tr(doc, "zh", en, "a-model")
            uid = next(iter(doc["units"]))
            anchor = {"unit": uid, "lang": "en", "level": "full", "tokens": [0, 2], "quote": {"exact": "A paragraph"}}
            notes.put(pid, {"id": "n-hl000001", "anchor": anchor, "text": ""})
            notes.put(pid, {"id": "n-note0001", "anchor": anchor, "text": "Worth a look."})
            notes.put(pid, {"id": "n-ask00001", "kind": "ask", "anchor": anchor, "text": "",
                            "thread": [{"q": "Why?", "a": "Because.", "model": "a-model", "lang": "en"}]})
            if name:
                library.name(pid, name)
            with mock.patch.object(pdf, "has_source", return_value=with_pdf), mock.patch.object(pdf, "path", return_value=self.pdf):
                html, _ = server.saved_page(pid, "en", list(kinds), False, with_pdf)
            return pid, html, json.loads(json.dumps(server.assembled(pid)))   # (as a page carries it: lists, not tuples)


class Received(Base):
    def test_a_shared_text_comes_in_as_it_was_made(self):
        sent, html, theirs = self.shared(name="Their name for it")
        with self.here:
            pid = received.add(html, "https://textfold-share.openshelf-pub.workers.dev/s/dPhQhl7GnmfK3BaM")
            self.assertRegex(pid, r"^shared-[0-9a-f]{12}$")
            self.assertTrue(store.valid_id(pid) and store.readable(pid) and store.has_text(pid))
            self.assertFalse((store.pdir(pid) / "source.html").exists())
            ours = server.assembled(pid)
            self.assertEqual(ours["meta"]["title"], "A text to share")
            self.assertEqual(ours["meta"]["lang"], theirs["meta"]["lang"])
            self.assertEqual(sorted(ours["meta"]["langs"]), sorted(theirs["meta"]["langs"]))
            self.assertEqual(ours["meta"]["versions"], theirs["meta"]["versions"])
            self.assertEqual(ours["meta"]["stale"], [])
            self.assertEqual(ours["meta"]["titles"], {"zh": "一篇要分享的文字"})
            self.assertEqual(ours["meta"]["name"], "Their name for it")
            self.assertEqual(ours["meta"]["shared"]["id"], sent)
            self.assertEqual(ours["meta"]["shared"]["link"], "https://textfold-share.openshelf-pub.workers.dev/s/dPhQhl7GnmfK3BaM")
            for k in ("atoms", "blocks", "bib", "alias"):
                self.assertEqual(ours[k], theirs[k], k)
            self.assertEqual(ours["units"], theirs["units"])   # (their levels and translations, as the sender reads them)
            self.assertEqual(ours["chunks"], theirs["chunks"])
            key = lambda e: json.dumps(e, sort_keys=True)
            self.assertEqual(sorted(map(key, ours["edges"])), sorted(map(key, theirs["edges"])))
            self.assertEqual([n["id"] for n in notes.read(pid)["notes"]], ["n-hl000001", "n-note0001", "n-ask00001"])
            self.assertEqual(notes.read(pid)["paper"]["id"], pid)
            self.assertEqual((store.pdir(pid) / "source.pdf").read_bytes(), PDF)
            self.assertTrue(pdf.has_source(pid) and ours["meta"]["shared"]["pdf"])
            self.assertEqual(store.text_lang(pid), "en")
            row = next(p for p in store.papers() if p["id"] == pid)
            self.assertEqual(sorted(row["langs"]), ["en", "zh"])
            # the reader's page of it, in the app
            page = build.page(ours, app=True)
            self.assertIn('id="paper-data"', page)

    def test_the_notes_sent_are_the_kinds_chosen_and_no_pdf_unless_it_came(self):
        _, html, _ = self.shared(kinds=("hl",), with_pdf=False)
        with self.here:
            pid = received.add(html)
            self.assertEqual([n["id"] for n in notes.read(pid)["notes"]], ["n-hl000001"])
            self.assertFalse((store.pdir(pid) / "source.pdf").exists())
            self.assertFalse(pdf.has_source(pid))
            self.assertIsNone(server.assembled(pid)["meta"]["shared"]["link"])

    def test_the_same_page_twice_is_the_same_paper(self):
        _, html, _ = self.shared()
        with self.here:
            pid = received.add(html)
            notes.put(pid, {"id": "n-mine0001", "anchor": {"unit": "x"}, "text": "my own"})
            self.assertEqual(received.add(html), pid)
            self.assertIn("n-mine0001", [n["id"] for n in notes.read(pid)["notes"]])   # (nothing of it written again)
            self.assertEqual(len([p for p in store.papers() if p["id"].startswith("shared-")]), 1)

    def test_a_text_without_levels_comes_in_to_be_folded_here(self):
        with self.sender:
            pid = local.import_text("# Not folded yet\n\nJust a paragraph here.\n")
            html, _ = server.saved_page(pid, "en", [], False, False)
        with self.here:
            got = received.add(html)
            self.assertIsNone(store.read(got, "en"))
            doc = store.assemble(got)
            self.assertEqual(doc["meta"]["langs"], [])
            self.assertTrue(all("lad" in u for u in doc["units"].values()))   # (the reader's own, as for any text not folded)

    def test_what_could_run_is_stripped_and_the_rest_left_as_it_was(self):
        _, html, _ = self.shared()

        def change(d):
            d["meta"]["abs_url"] = "javascript:alert(1)"
            d["meta"]["license"] = " JavaScript:alert(2)"
            d["meta"]["html_url"] = "https://example.org/page"
            d["meta"]["title"] = "A title <img src=x onerror=alert(3)>"
            a = next(iter(d["atoms"]))
            d["atoms"][a]["html"] = '<a href="javascript:alert(4)" onclick="alert(5)">link</a>'
            d["blocks"].append({"k": "fig", "html": '<figure><img src="data:image/png;base64,AAAA"><script>alert(6)</script>'
                                                     '<svg><animate attributeName="href" to="javascript:alert(7)"/></svg></figure>'})
            d["chunks"][0]["html"] = 'Its part<iframe src="https://evil.example"></iframe>'
            d["notes"][1]["text"] = 'Worth a look <svg onload="alert(8)"></svg>'
            d["notes"][2]["thread"][0]["a"] = "Because <img src=1 onerror=alert(9)>."
            d["alias"]["sec-link"] = "sec-2"   # (an id that ends like a field of an address: not one)
        with self.here:
            pid = received.add(with_data(html, change))
            kept = json.loads((store.pdir(pid) / store.KEPT).read_text(encoding="utf-8"))
            meta = json.loads((store.pdir(pid) / "meta.json").read_text(encoding="utf-8"))
            mine = json.loads((store.pdir(pid) / "notes.json").read_text(encoding="utf-8"))
            everything = json.dumps([kept, meta, mine], ensure_ascii=False).lower()
            for bad in ("javascript:", "onerror", "onclick", "onload", "<script", "<iframe", "<animate"):
                self.assertNotIn(bad, everything, bad)
            self.assertEqual((meta["abs_url"], meta["license"], meta["html_url"]), ("", "", "https://example.org/page"))
            self.assertIn('<img src="data:image/png;base64,AAAA"/>', kept["blocks"][-1]["html"])   # (a picture stays)
            self.assertEqual(kept["alias"]["sec-link"], "sec-2")
            # what no rule touches is the sender's as it was (a < b, a formula's MathML, a link to the web)
            _, plain, theirs = self.shared()
        with self.here:
            got = received.add(plain)
            self.assertEqual(server.assembled(got)["atoms"], theirs["atoms"])

    def test_a_paper_is_named_and_asked_about_as_the_paper_it_was(self):
        _, html, _ = self.shared()
        with self.here:
            def arxiv(d):   # (an arXiv paper's meta: no label, no source kind of its own)
                d["meta"].update(id="2303.10130", version="v5")
                d["meta"].pop("label", None)
                d["meta"].pop("source", None)
            pid = received.add(with_data(html, arxiv))
            meta = json.loads((store.pdir(pid) / "meta.json").read_text(encoding="utf-8"))
            self.assertEqual((meta["label"], meta["shared"]["id"]), ("arXiv:2303.10130v5", "2303.10130"))
            self.assertTrue(kinds.is_paper(meta))

            def shared_on(d):   # (a text that came by a link, shared on: the paper it first was)
                d["meta"].update(id="shared-00000000000a", shared={"id": "2201.11903"})
                d["saved"] = "00000000000b"
            again = received.add(with_data(html, shared_on))
            self.assertEqual(json.loads((store.pdir(again) / "meta.json").read_text(encoding="utf-8"))["shared"]["id"], "2201.11903")

    def test_a_page_that_is_not_one_textfold_made(self):
        _, html, _ = self.shared()
        with self.here:
            for page in ("<html><body>Hello</body></html>",
                         '<script type="application/json" id="paper-data">not json</script>',
                         '<script type="application/json" id="paper-data">{"meta": {"title": "x"}}</script>',
                         with_data(html, lambda d: d.pop("saved")),
                         with_data(html, lambda d: d.update(saved="../../etc")),
                         with_data(html, lambda d: d.update(units=[]))):
                with self.assertRaises(received.NotShared):
                    received.add(page)
            self.assertEqual([p for p in store.papers() if p["id"].startswith("shared-")], [])

    def test_a_pdf_that_is_not_one_stays_out(self):
        _, html, _ = self.shared()
        with self.here:
            pid = received.add(with_data(html, lambda d: d.update(pdf=base64.b64encode(b"<html>no</html>").decode())))
            self.assertFalse((store.pdir(pid) / "source.pdf").exists())


class Share(unittest.TestCase):
    """The share server's links alone are fetched, and what a link holds comes as the page Download made."""
    def setUp(self):
        self.files, self.status = {}, {}
        stand = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                m = re.fullmatch(r"/s/([A-Za-z0-9]{16})/file", self.path)
                sid = m.group(1) if m else ""
                code = stand.status.get(sid, 200 if sid in stand.files else 404)
                body = stand.files.get(sid, b"<html>notice</html>") if code == 200 else b"<html>notice</html>"
                self.send_response(code)
                packed = code == 200 and "gzip" in (self.headers.get("Accept-Encoding") or "")
                if packed:   # (the Worker sends what the app sent gzipped as it is, for the client to unpack)
                    body = gzip.compress(body)
                    self.send_header("Content-Encoding", "gzip")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.base = f"http://127.0.0.1:{self.httpd.server_port}"
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.addCleanup(self.httpd.server_close)
        self.addCleanup(self.httpd.shutdown)
        p = mock.patch.object(share, "SERVER", self.base)
        p.start()
        self.addCleanup(p.stop)

    def test_only_the_share_servers_links(self):
        sid = "dPhQhl7GnmfK3BaM"
        for ok in (f"{self.base}/s/{sid}", f"{self.base}/s/{sid}/", f"{self.base}/s/{sid}/file", f" {self.base}/s/{sid}/view "):
            self.assertEqual(share.link_of(ok), f"{self.base}/s/{sid}", ok)
        for bad in (f"https://evil.example/s/{sid}", f"{self.base}/s/short", f"{self.base}/s/{sid}/../../api/shares",
                    f"{self.base}.evil.example/s/{sid}", f"{self.base}/api/shares", "", None):
            self.assertIsNone(share.link_of(bad), bad)
        with self.assertRaises(share.Refused) as e:
            share.received(f"https://evil.example/s/{sid}")
        self.assertEqual(e.exception.what, "not-shared")

    def test_a_link_brings_its_page_and_what_is_gone_or_out_of_reach_says_so(self):
        self.files["aaaaaaaaaaaaaaaa"] = "<html>the page é</html>".encode("utf-8")
        self.assertEqual(share.received(f"{self.base}/s/aaaaaaaaaaaaaaaa"), "<html>the page é</html>")
        for sid, code in (("bbbbbbbbbbbbbbbb", 404), ("cccccccccccccccc", 410)):
            self.status[sid] = code
            with self.assertRaises(share.Refused) as e:
                share.received(f"{self.base}/s/{sid}")
            self.assertEqual((e.exception.what, e.exception.status), ("share-gone", 404))
        self.status["dddddddddddddddd"] = 503
        with self.assertRaises(share.Refused) as e:
            share.received(f"{self.base}/s/dddddddddddddddd")
        self.assertEqual(e.exception.what, "share-offline")
        with mock.patch.object(share, "SERVER", "http://127.0.0.1:9"), self.assertRaises(share.Refused) as e:
            share.received("http://127.0.0.1:9/s/aaaaaaaaaaaaaaaa")
        self.assertEqual(e.exception.what, "share-offline")
        self.files["eeeeeeeeeeeeeeee"] = b"x" * (share.MAX_FILE + 10)
        with self.assertRaises(share.Refused) as e:
            share.received(f"{self.base}/s/eeeeeeeeeeeeeeee")
        self.assertEqual(e.exception.what, "too-big")


class Jobs:
    def list(self):
        return []


class Routes(Base):
    """/api/receive, a saved page dropped on the landing, and the reader's page of a text that came."""
    def setUp(self):
        super().setUp()
        web = self.tmp / "web"
        web.mkdir()
        for name in (*server.STATIC, "app.html", "template.html"):
            shutil.copy2(build.WEB / name, web / name)
        p = mock.patch.object(build, "WEB", web)
        p.start()
        self.addCleanup(p.stop)
        server.PAGES.clear()
        self.addCleanup(server.PAGES.clear)
        self.share = Share("setUp")
        self.share.setUp()
        self.addCleanup(self.share.doCleanups)
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.make_handler(Jobs()))
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.addCleanup(self.httpd.server_close)
        self.addCleanup(self.httpd.shutdown)

    def ask(self, method, path, body=None, headers=None):
        c = http.client.HTTPConnection("127.0.0.1", self.httpd.server_port, timeout=30)
        data = body if isinstance(body, bytes) else json.dumps(body) if body is not None else None
        c.request(method, path, data, headers={"Host": "localhost", "Content-Type": "application/json", **(headers or {})})
        r = c.getresponse()
        raw = r.read()
        c.close()
        try:
            return r.status, json.loads(raw or b"null")
        except ValueError:
            return r.status, raw

    def test_a_link_comes_in_and_its_page_opens(self):
        _, html, _ = self.shared()
        self.share.files["aaaaaaaaaaaaaaaa"] = html.encode("utf-8")
        with self.here:
            status, got = self.ask("POST", "/api/receive", {"link": f"{self.share.base}/s/aaaaaaaaaaaaaaaa"})
            self.assertEqual(status, 200, got)
            self.assertEqual(got["title"], "A text to share")
            status, page = self.ask("GET", f"/p/{got['paper']}")
            self.assertEqual(status, 200)
            self.assertIn(b'id="paper-data"', page)
            self.assertEqual(self.ask("GET", f"/api/pdf/{got['paper']}")[0], 200)
            status, again = self.ask("POST", "/api/receive", {"link": f"{self.share.base}/s/aaaaaaaaaaaaaaaa/file"})
            self.assertEqual(again["paper"], got["paper"])
            self.assertEqual(self.ask("POST", "/api/receive", {"link": "https://evil.example/s/aaaaaaaaaaaaaaaa"}),
                             (400, {"error": "not-shared"}))
            self.share.status["bbbbbbbbbbbbbbbb"] = 410
            self.assertEqual(self.ask("POST", "/api/receive", {"link": f"{self.share.base}/s/bbbbbbbbbbbbbbbb"}),
                             (404, {"error": "share-gone"}))
            self.share.files["cccccccccccccccc"] = b"<html><body>a page</body></html>"
            self.assertEqual(self.ask("POST", "/api/receive", {"link": f"{self.share.base}/s/cccccccccccccccc"}),
                             (400, {"error": "not-shared"}))

    def test_a_saved_page_dropped_on_the_landing_comes_in_the_same_way(self):
        _, html, _ = self.shared()
        with self.here:
            status, got = self.ask("POST", "/api/files", html.encode("utf-8"),
                                   {"Content-Type": "text/html", "X-Name": "A%20text%20to%20share.html", "X-Lang": "en"})
            self.assertEqual(status, 200, got)
            self.assertRegex(got["paper"], r"^shared-[0-9a-f]{12}$")
            self.assertEqual(self.ask("GET", f"/p/{got['paper']}")[0], 200)
