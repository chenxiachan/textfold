"""A text shared by a link: the page Download makes (one HTML file: the levels, the notes chosen, the PDF if asked for),
kept for 14 days on TextFold's share server (share/worker/), then deleted. Anyone with the link opens it there and
can download it. The server runs no script in it but TextFold's own (hashes(): their hashes, read by the server from
each version's release), so a page made by hand to look like one runs nothing.

Each link made on this computer is kept in shares.json in the library, with the key that takes it down again; the key
is never shown. A link past its date is dropped from the list.

    python -m textfold.share hashes    the scripts a shared page may run, for the release (share-hashes.json)
"""
import base64
import gzip
import hashlib
import http.client
import json
import os
import re
import socket
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib
from datetime import datetime, timezone

from . import __version__, build, store

SERVER = (os.environ.get("TEXTFOLD_SHARE_URL") or "https://textfold-share.openshelf-pub.workers.dev").rstrip("/")
MAX_PDF = 10 * 2**20    # the original PDF beside the text
MAX_FILE = 25 * 2**20   # the whole page, as the server takes it at most
UA = {"User-Agent": f"TextFold/{__version__}"}   # (Cloudflare turns away Python's own, #115)
_lock = threading.Lock()


def _connect(address, timeout=socket._GLOBAL_DEFAULT_TIMEOUT, source_address=None, *rest, **kw):
    """socket.create_connection, the server's IPv4 addresses first, each given 10 s to answer. On a network whose IPv6
    reaches nothing, Python (unlike a browser or curl, which try both at once) otherwise waits the system's connect
    timeout on each IPv6 address before an IPv4 one: 75 s each on macOS, and the share server has two (2026-12-07, a
    link took 157 s to make where curl took 5). A network with IPv6 alone has no IPv4 address to try first."""
    host, port = address
    infos = sorted(socket.getaddrinfo(host, port, 0, socket.SOCK_STREAM), key=lambda i: i[0] != socket.AF_INET)
    wait = timeout if isinstance(timeout, (int, float)) else socket.getdefaulttimeout()
    err = OSError(f"no address for {host}")
    for family, kind, proto, _, addr in infos:
        s = socket.socket(family, kind, proto)
        try:
            s.settimeout(min(10, wait) if wait else 10)
            if source_address:
                s.bind(source_address)
            s.connect(addr)
            s.settimeout(wait)
            return s
        except OSError as e:
            err = e
            s.close()
    raise err


class _HTTPS(http.client.HTTPSConnection):
    def __init__(self, *a, **kw):
        super().__init__(*a, **kw)
        self._create_connection = _connect   # (a proxy, when one is set, is reached the same way)


class _Handler(urllib.request.HTTPSHandler):
    def https_open(self, req):
        kw = {"context": self._context}
        if getattr(self, "_check_hostname", None) is not None:   # (Python 3.9 to 3.11)
            kw["check_hostname"] = self._check_hostname
        return self.do_open(_HTTPS, req, **kw)


_OPEN = urllib.request.build_opener(_Handler)


class Refused(Exception):
    """A link not made or not taken down: what (too-big, limit, offline, old-version, not-release, bad-answer,
    no-such-link) and the status the app answers with."""
    def __init__(self, what, status=400):
        super().__init__(what)
        self.what, self.status = what, status


def hashes():
    """Every script a saved page may carry, named as a Content-Security-Policy names a script it lets run."""
    return sorted({"sha256-" + base64.b64encode(hashlib.sha256(f().encode("utf-8")).digest()).decode()
                   for f in build.INSIDE.values()})


def _file():
    return store.library_root() / "shares.json"


def _read():
    try:
        data = json.loads(store.read_text(_file()))
    except (OSError, ValueError):
        return []
    return [x for x in data if isinstance(x, dict) and isinstance(x.get("id"), str)] if isinstance(data, list) else []


def _write(items):
    f = _file()
    f.parent.mkdir(parents=True, exist_ok=True)
    tmp = f.with_suffix(".tmp")
    tmp.write_text(json.dumps(items, indent=1, ensure_ascii=False), encoding="utf-8")
    tmp.replace(f)


def _until(item):
    try:
        at = datetime.fromisoformat(str(item.get("expires", "")).replace("Z", "+00:00"))
    except ValueError:
        return datetime.min.replace(tzinfo=timezone.utc)
    return at if at.tzinfo else at.replace(tzinfo=timezone.utc)


def _ask(req, timeout):
    """The server's answer as (status, JSON); Refused when it cannot be reached."""
    try:
        with _OPEN.open(req, timeout=timeout) as r:
            raw, status = r.read(), r.status
    except urllib.error.HTTPError as e:
        raw, status = e.read(), e.code
    except (OSError, ValueError):
        raise Refused("offline", 502)
    try:
        return status, json.loads(raw) if raw else {}
    except ValueError:
        return status, {}


def create(pid, html, name, title):
    """A link to html (the page Download makes of pid), for 14 days; what the reader shows of it: {id, url, expires}."""
    body = html.encode("utf-8")
    if len(body) > MAX_FILE:
        raise Refused("too-big", 413)
    # gzipped: the server keeps it so and sends it on so, for the browser to unpack; about half the size (the PDF in
    # base64, pdf.js and the reader's scripts in every page), so the day's bytes hold about twice the links
    body = gzip.compress(body, compresslevel=6, mtime=0)
    q = urllib.parse.urlencode({"version": __version__, "name": name[:120], "title": title[:300]})
    req = urllib.request.Request(f"{SERVER}/api/shares?{q}", data=body, method="POST",   # (with the scripts it runs)
                                 headers={**UA, "Content-Type": "application/gzip", "X-TextFold-Scripts": " ".join(hashes())})
    status, got = _ask(req, 300)
    if status != 201:
        what = got.get("error") if isinstance(got, dict) and isinstance(got.get("error"), str) else ""
        if what in ("unknown-version", "old-version"):   # a version whose scripts the server does not let run
            raise Refused("old-version", 409)
        if what == "not-release":   # scripts no release has: a build from source, changed since its version's release
            raise Refused("not-release", 409)
        raise Refused(what if what in ("too-big", "limit") else "offline", 413 if what == "too-big" else 429 if what == "limit" else 502)
    item = {k: got.get(k) for k in ("id", "url", "expires", "token")}
    if not (isinstance(item["id"], str) and re.fullmatch(r"[A-Za-z0-9]{8,40}", item["id"])
            and item["url"] == f"{SERVER}/s/{item['id']}" and isinstance(item["token"], str) and item["token"]
            and _until(item) > datetime.now(timezone.utc)):
        raise Refused("bad-answer", 502)
    item.update(paper=pid, title=title, made=time.strftime("%Y-%m-%dT%H:%M:%S"))
    with _lock:
        items = _read()
        items.append(item)
        _write(items)
    return {k: item[k] for k in ("id", "url", "expires")}


def links(pid=None):
    """The links made here that still open (pid's alone, given one), newest first; those past their date are dropped."""
    now = datetime.now(timezone.utc)
    with _lock:
        items = _read()
        live = [x for x in items if _until(x) > now]
        if len(live) != len(items):
            _write(live)
    return [{k: x.get(k) for k in ("id", "url", "expires", "paper", "title")}
            for x in reversed(live) if pid is None or x.get("paper") == pid]


def revoke(sid):
    """Take a link down: the server deletes the page (one it has deleted already counts as down), then it leaves the list."""
    with _lock:
        item = next((x for x in _read() if x.get("id") == sid), None)
    if item is None:
        raise Refused("no-such-link", 404)
    req = urllib.request.Request(f"{SERVER}/api/shares/{urllib.parse.quote(sid)}", method="DELETE",
                                 headers={**UA, "Authorization": f"Bearer {item.get('token', '')}"})
    status, _ = _ask(req, 60)
    if status not in (204, 404, 410):
        raise Refused("offline", 502)
    with _lock:
        _write([x for x in _read() if x.get("id") != sid])
    return {"removed": sid}


_LINK = re.compile(r"/s/([A-Za-z0-9]{16})(?:/(?:file|view))?/?")


def link_of(link):
    """A link of this TextFold's share server, as its page has it (<server>/s/<id>); None for anything else: the app
    fetches nothing a link names but the share server's own pages."""
    link = str(link or "").strip()
    m = _LINK.fullmatch(link[len(SERVER):]) if link.startswith(SERVER + "/s/") else None
    return f"{SERVER}/s/{m.group(1)}" if m else None


def received(link):
    """The page a share link holds (the file its Download gives), as text. Refused: not one of the share server's
    links (not-shared), gone or past its days (share-gone), the server out of reach (share-offline), too big."""
    url = link_of(link)
    if not url:
        raise Refused("not-shared", 400)
    req = urllib.request.Request(f"{url}/file", headers={**UA, "Accept-Encoding": "gzip"})   # (kept so: half the bytes)
    try:
        with _OPEN.open(req, timeout=300) as r:
            raw, packed = r.read(MAX_FILE + 1), r.headers.get("Content-Encoding", "").strip().lower() == "gzip"
    except urllib.error.HTTPError as e:
        raise Refused("share-gone" if e.code in (404, 410) else "share-offline", 404 if e.code in (404, 410) else 502)
    except (OSError, ValueError):
        raise Refused("share-offline", 502)
    if packed:
        try:
            z = zlib.decompressobj(16 + zlib.MAX_WBITS)
            raw = z.decompress(raw, MAX_FILE + 1)   # (never more than a page may be)
        except zlib.error:
            raise Refused("share-offline", 502)
    if len(raw) > MAX_FILE:
        raise Refused("too-big", 413)
    return raw.decode("utf-8", "replace")


if __name__ == "__main__":
    if sys.argv[1:] == ["hashes"]:
        print(json.dumps({"version": __version__, "scripts": hashes()}, indent=1))
    else:
        sys.exit(__doc__)
