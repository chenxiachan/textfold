"""Share by a link (share.py): the page Download makes goes to the share server, which keeps it 14 days and runs
nothing in it but TextFold's own scripts. Here: the scripts a saved page carries are the ones share.hashes() names, the
reader's check of PDF.js knows the PDF.js TextFold carries, and a link is made, listed and taken down against a stand-in
for the share server (share/worker/ has its own tests).

Run from the repo root:
    python3 -m unittest discover tests
"""
import base64
import gzip
import hashlib
import http.client
import json
import re
import shutil
import socket
import tempfile
import threading
import time
import unittest
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock
from urllib.parse import parse_qs, urlparse

from textfold import __version__, build, local, pdf, server, share, store


def sha(b):
    return base64.b64encode(hashlib.sha256(b).digest()).decode()


class Scripts(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        p = mock.patch.object(store, "DATA", Path(tmp.name) / "data")
        p.start()
        self.addCleanup(p.stop)

    def test_every_script_a_saved_page_runs_is_one_the_server_lets_run(self):
        pid = local.import_text("# A text\n\nA paragraph with $x^2$ in it.\n\n```mermaid\ngraph TD; A-->B\n```\n")
        doc = store.assemble(pid)
        html = build.page(doc, app=False, saved={"notes": [{"id": "n1"}], "saved": "abc", "lang": "en"})
        found = [m.group(1) for m in re.finditer(r"<script>(.*?)</script>", html, re.S)]
        self.assertGreaterEqual(len(found), 3)   # i18n, the reader, KaTeX (the notes need it), Mermaid when drawn
        allowed = set(share.hashes())
        for text in found:
            self.assertIn("sha256-" + sha(text.encode("utf-8")), allowed)
        self.assertNotIn("<script>", re.sub(r"<script>.*?</script>", "", html, flags=re.S))   # (and no other runs)

    def test_the_hashes_are_what_a_policy_names(self):
        for h in share.hashes():
            self.assertRegex(h, r"^sha256-[A-Za-z0-9+/]{43}=$")
        self.assertEqual(len(share.hashes()), len(build.INSIDE))

    def test_the_reader_knows_the_pdfjs_it_is_carried_with(self):
        js = (build.WEB / "reader.js").read_text(encoding="utf-8")
        m = re.search(r"const PDFJS_SHA = (\{.*?\} \});", js, re.S)
        self.assertIsNotNone(m)
        kept = json.loads(re.sub(r"([{,]\s*)'?([\w.]+)'?:", r'\1"\2":', m.group(1)).replace("'", '"'))
        p = build.VENDOR / "pdfjs"
        self.assertEqual(kept["lib"], sha((p / "pdf.min.mjs").read_text(encoding="utf-8").encode("utf-8")))
        self.assertEqual(kept["worker"], sha((p / "pdf.worker.min.mjs").read_text(encoding="utf-8").encode("utf-8")))
        self.assertEqual(kept["wasm"], {w.name: sha(w.read_bytes()) for w in sorted((p / "wasm").glob("*.wasm"))})


class StandIn:
    """The share server as the app sees it: makes a link for a page, takes one down by its key."""
    def __init__(self):
        self.got, self.answer = [], None
        stand = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def reply(self, status, data=None):
                body = json.dumps(data).encode() if data is not None else b""
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                if self.headers["Content-Type"] == "application/gzip":   # (the page as it will be shown)
                    body = gzip.decompress(body)
                stand.got.append(("POST", self.path, dict(self.headers), body))
                if stand.answer:
                    return self.reply(*stand.answer)
                sid = f"a{len(stand.got):015d}"
                until = (datetime.now(timezone.utc) + timedelta(days=14)).isoformat().replace("+00:00", "Z")
                self.reply(201, {"id": sid, "url": f"{stand.base}/s/{sid}", "expires": until, "token": f"key-{sid}"})

            def do_DELETE(self):
                stand.got.append(("DELETE", self.path, dict(self.headers), b""))
                self.reply(204)

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.base = f"http://127.0.0.1:{self.httpd.server_port}"
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


class Links(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.stand = StandIn()
        self.addCleanup(self.stand.close)
        for p in (mock.patch.object(share, "SERVER", self.stand.base), mock.patch.object(store, "library_root", return_value=self.root)):
            p.start()
            self.addCleanup(p.stop)

    def test_a_link_is_made_listed_and_taken_down(self):
        got = share.create("2512.23916", "<!doctype html><p>页</p>", "2512.23916 A title", "A title")
        self.assertEqual(set(got), {"id", "url", "expires"})   # (the key stays here)
        method, path, headers, body = self.stand.got[0]
        self.assertEqual(method, "POST")
        q = parse_qs(urlparse(path).query)
        self.assertEqual((q["version"], q["name"], q["title"]), ([__version__], ["2512.23916 A title"], ["A title"]))
        self.assertNotIn("days", q)
        self.assertTrue(headers["User-Agent"].startswith("TextFold/"))
        named = {k.lower(): v for k, v in headers.items()}["x-textfold-scripts"]   # (the server checks them against the release's)
        self.assertEqual(named.split(), share.hashes())
        self.assertEqual(headers["Content-Type"], "application/gzip")   # kept and sent on gzipped, half the size
        self.assertEqual(body, "<!doctype html><p>页</p>".encode("utf-8"))
        kept = json.loads((self.root / "shares.json").read_text(encoding="utf-8"))
        self.assertEqual(kept[0]["token"], f"key-{got['id']}")
        self.assertEqual([x["id"] for x in share.links("2512.23916")], [got["id"]])
        self.assertEqual(share.links("other"), [])
        self.assertNotIn("token", share.links()[0])
        share.revoke(got["id"])
        method, path, headers, _ = self.stand.got[1]
        self.assertEqual((method, path, headers["Authorization"]), ("DELETE", f"/api/shares/{got['id']}", f"Bearer key-{got['id']}"))
        self.assertEqual(share.links(), [])

    def test_a_link_past_its_date_leaves_the_list(self):
        old = {"id": "a000000000000009", "url": "x", "expires": "2020-01-01T00:00:00.000Z", "token": "k", "paper": "p"}
        (self.root / "shares.json").write_text(json.dumps([old]), encoding="utf-8")
        self.assertEqual(share.links(), [])
        self.assertEqual(json.loads((self.root / "shares.json").read_text(encoding="utf-8")), [])

    def test_too_big_is_refused_here_before_it_is_sent(self):
        with self.assertRaises(share.Refused) as e:
            share.create("p", "x" * (share.MAX_FILE + 1), "p", "t")
        self.assertEqual((e.exception.what, e.exception.status), ("too-big", 413))
        self.assertEqual(self.stand.got, [])

    def test_what_the_server_refuses_and_what_it_must_not_answer(self):
        for answer, what in (((429, {"error": "limit"}), "limit"), ((413, {"error": "too-big"}), "too-big"),
                             ((400, {"error": "unknown-version"}), "old-version"), ((503, {"error": "unavailable"}), "offline"), ((409, {"error": "not-release"}), "not-release"),
                             ((500, {"error": "boom"}), "offline")):
            self.stand.answer = answer
            with self.subTest(what=what), self.assertRaises(share.Refused) as e:
                share.create("p", "<p>", "p", "t")
            self.assertEqual(e.exception.what, what)
        self.stand.answer = (201, {"id": "a000000000000001", "url": "https://elsewhere.example/s/a000000000000001",
                                   "expires": "2099-01-01T00:00:00Z", "token": "k"})
        with self.assertRaises(share.Refused) as e:   # a link to another server is no link of ours
            share.create("p", "<p>", "p", "t")
        self.assertEqual(e.exception.what, "bad-answer")
        self.assertFalse((self.root / "shares.json").exists())

    def test_no_server_is_offline(self):
        with mock.patch.object(share, "SERVER", "http://127.0.0.1:9"), self.assertRaises(share.Refused) as e:
            share.create("p", "<p>", "p", "t")
        self.assertEqual(e.exception.what, "offline")


class Connecting(unittest.TestCase):
    """The share server is reached over IPv4 first: a network whose IPv6 reaches nothing costs nothing."""
    def setUp(self):
        self.listening = socket.socket()
        self.listening.bind(("127.0.0.1", 0))
        self.listening.listen(4)
        self.addCleanup(self.listening.close)
        self.port = self.listening.getsockname()[1]

    def test_ipv4_first_whatever_order_the_names_come_in(self):
        unreachable = (socket.AF_INET6, socket.SOCK_STREAM, 6, "", ("2001:db8::1", self.port, 0, 0))   # (documentation range)
        here = (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", self.port))
        with mock.patch.object(socket, "getaddrinfo", return_value=[unreachable, unreachable, here]):
            t = time.time()
            s = share._connect(("share.test", self.port), 300)
        self.addCleanup(s.close)
        self.assertLess(time.time() - t, 2)
        self.assertEqual(s.getpeername()[0], "127.0.0.1")
        self.assertEqual(s.gettimeout(), 300)

    def test_an_address_that_refuses_gives_way_to_the_next(self):
        closed = socket.socket()
        closed.bind(("127.0.0.1", 0))
        gone = closed.getsockname()[1]
        closed.close()
        first = (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", gone))
        second = (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", self.port))
        with mock.patch.object(socket, "getaddrinfo", return_value=[first, second]):
            s = share._connect(("share.test", self.port), 30)
        self.addCleanup(s.close)
        self.assertEqual(s.getpeername()[1], self.port)
        with mock.patch.object(socket, "getaddrinfo", return_value=[first]), self.assertRaises(OSError):
            share._connect(("share.test", gone), 30)

    def test_the_share_server_is_asked_through_it(self):
        self.assertTrue(any(isinstance(h, share._Handler) for h in share._OPEN.handlers))


class Jobs:
    def list(self):
        return []


class Routes(unittest.TestCase):
    """The app's own: /api/share makes the file Download makes and sends it; a PDF over 10 MB is not sent."""
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        web = root / "web"
        web.mkdir()
        for name in (*server.STATIC, "app.html", "template.html"):
            shutil.copy2(build.WEB / name, web / name)
        self.pdf = root / "paper.pdf"
        self.pdf.write_bytes(b"%PDF-1.5\n%%EOF\n")
        self.stand = StandIn()
        self.addCleanup(self.stand.close)
        patches = [mock.patch.object(build, "WEB", web), mock.patch.object(store, "DATA", root / "data"),
                   mock.patch.object(store, "library_root", return_value=root),
                   mock.patch.object(pdf, "has_source", return_value=True), mock.patch.object(pdf, "path", return_value=self.pdf),
                   mock.patch.object(share, "SERVER", self.stand.base)]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)
        server.PAGES.clear()
        self.addCleanup(server.PAGES.clear)
        self.pid = local.import_text("# A text to share\n\nA paragraph.\n")
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.make_handler(Jobs()))
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.addCleanup(self.httpd.server_close)
        self.addCleanup(self.httpd.shutdown)

    def ask(self, method, path, body=None):
        c = http.client.HTTPConnection("127.0.0.1", self.httpd.server_port, timeout=30)
        c.request(method, path, json.dumps(body) if body is not None else None,
                  headers={"Host": "localhost", "Content-Type": "application/json"})
        r = c.getresponse()
        data = json.loads(r.read() or b"null")
        c.close()
        return r.status, data

    def test_share_list_and_take_down(self):
        status, got = self.ask("POST", "/api/share", {"paper": self.pid, "kinds": ["hl"], "pdf": True, "name": "a/b"})
        self.assertEqual(status, 200, got)
        _, path, _, body = self.stand.got[0]
        q = parse_qs(urlparse(path).query)
        self.assertEqual((q["name"], q["title"]), (["a b"], ["A text to share"]))
        self.assertIn(b'id="paper-data"', body)
        self.assertIn(base64.b64encode(self.pdf.read_bytes()), body)   # (the PDF, as Download carries it)
        status, listed = self.ask("GET", f"/api/shares?paper={self.pid}")
        self.assertEqual([x["url"] for x in listed["links"]], [got["url"]])
        status, _ = self.ask("POST", "/api/share/revoke", {"id": got["id"]})
        self.assertEqual(status, 200)
        self.assertEqual(self.ask("GET", f"/api/shares?paper={self.pid}")[1]["links"], [])
        self.assertEqual(self.ask("POST", "/api/share/revoke", {"id": got["id"]})[0], 404)

    def test_a_pdf_over_ten_megabytes_stays_out_and_the_page_says_where_it_is(self):
        kept = store.pdir(self.pid) / "source.pdf"   # where the app keeps a paper's PDF
        shutil.copy2(self.pdf, kept)
        with open(kept, "r+b") as f:
            f.truncate(share.MAX_PDF + 50_000)
        self.pdf = kept
        site = "https://arxiv.org/pdf/2201.11903v6"
        with mock.patch.object(pdf, "where", return_value=site), mock.patch.object(pdf, "path", return_value=kept):
            status, listed = self.ask("GET", f"/api/shares?paper={self.pid}")   # the dialog knows before
            self.assertEqual(listed["pdf"], {"mb": 10.1, "over": True, "open": site})
            status, got = self.ask("POST", "/api/share", {"paper": self.pid, "pdf": True})
        self.assertEqual(status, 200, got)
        self.assertEqual(got["pdf_left_out"], {"mb": 10.1, "open": site})
        body = self.stand.got[0][3]
        self.assertNotIn(base64.b64encode(self.pdf.read_bytes()[:3000]), body)
        self.assertNotIn(b'"pdfjs"', body)
        self.assertIn(b'"pdfOpen":"https://arxiv.org/pdf/2201.11903v6"', body)   # the Original button's link

    def test_a_pdf_read_from_this_computer_is_nowhere_else(self):
        with mock.patch.object(pdf, "where", return_value="https://elsewhere.example/x.pdf"):
            self.assertIsNone(server.pdf_online("pdf-0123456789abcdef"))
        self.assertEqual(server.mb(share.MAX_PDF), 10.0)
        self.assertEqual(server.mb(share.MAX_PDF + 1), 10.1)


if __name__ == "__main__":
    unittest.main()
