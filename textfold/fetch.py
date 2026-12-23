"""Download a paper's arXiv HTML (LaTeXML) and its metadata, once; and every download of TextFold's (urlread): a
network that drops a connection now and then is asked again, rather than ending the import."""
import email.utils
import hashlib
import http.client
import json
import re
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from collections import Counter
from html import unescape
from pathlib import Path

from . import __version__, identifiers

UA = {"User-Agent": f"TextFold/{__version__} (research prototype; github.com/chenxiachan/textfold)"}


def paper_id(ref):
    """'https://arxiv.org/abs/2512.23916v2' -> '2512.23916' (the reader always follows the latest version)."""
    legacy = re.search(rf"(?<![\w-])({identifiers.LEGACY})(?:v\d+)?(?:\.pdf)?(?:$|[?#])", ref, re.I)
    if legacy:
        return "arxiv-" + legacy[1].lower().replace("/", "_")
    m = re.search(r"(\d{4}\.\d{4,5})(v\d+)?", ref)
    if not m:
        raise ValueError(f"not an arXiv id: {ref}")
    return m.group(1)


def arxiv_ref(pid):
    return pid[6:].replace("_", "/") if pid.startswith("arxiv-") else pid


AGAIN = (1, 2, 5, 10)              # seconds before each new try: five in all, 18 s of waiting at most
BUSY = {429, 500, 502, 503, 504}   # a server busy or briefly down: a later try is answered


class Unreachable(urllib.error.URLError):
    """Every try failed on the way. It reads as the code the app has a sentence for, with the host: net-down:arxiv.org
    (a URLError still, for those who try another address on one)."""
    def __init__(self, host, last):
        super().__init__(last)
        self.host = host

    def __str__(self):
        return f"net-down:{self.host}"


def _later(e, wait):
    """The wait before the next try: what a busy server asks (Retry-After, in seconds or as a date; a minute at most),
    else `wait`."""
    v = (e.headers.get("Retry-After") or "").strip() if e.headers else ""
    if v.isdigit():
        return min(int(v), 60)
    try:
        return min(max(0.0, email.utils.parsedate_to_datetime(v).timestamp() - time.time()), 60)
    except (TypeError, ValueError, IndexError):
        return wait


def urlread(req, timeout=60, limit=None, check=None, busy=BUSY, again=AGAIN):
    """A request's body, its address after redirects, and its headers. A failure on the way (a connection dropped or
    reset, a TLS stream cut short, a timeout, no network) is tried again after `again`'s waits, and so is a busy
    server's answer (`busy`). An answer that will not change (404, 403, a certificate refused) is raised at once, as is
    what `check` raises on the response, before its body is read. Every try failed on the way: Unreachable."""
    if isinstance(req, str):
        req = urllib.request.Request(req, headers=UA)
    for i in range(len(again) + 1):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                if check:
                    check(r)
                return (r.read() if limit is None else r.read(limit)), r.geturl(), r.headers
        except urllib.error.HTTPError as e:
            if e.code not in busy or i == len(again):
                raise
            wait = _later(e, again[i])
        except (OSError, http.client.HTTPException) as e:   # (URLError is an OSError)
            if isinstance(e, ssl.SSLCertVerificationError) or isinstance(getattr(e, "reason", None), ssl.SSLCertVerificationError):
                raise
            if i == len(again):
                raise Unreachable(urllib.parse.urlsplit(req.full_url).hostname or "", e) from e
            wait = again[i]
        time.sleep(wait)


def get(url):
    data, final, _ = urlread(url)
    return data, final


def _ar5iv(pid):
    """ar5iv's page of the paper (LaTeXML too), or None: not there, out of reach, or not the paper's text."""
    try:
        html, final = get(f"https://ar5iv.labs.arxiv.org/html/{pid}")
    except (urllib.error.HTTPError, urllib.error.URLError):
        return None
    return (html, final) if b"ltx_document" in html else None


def _fetch_html(pid, first="html"):
    """The paper's HTML: arXiv's own, else ar5iv's; ar5iv's first when the reader chose so (Settings, arxiv_source).
    Neither has it: the 404 arXiv answered, and the paper is read from its PDF (server.py)."""
    if first == "ar5iv" and (got := _ar5iv(pid)):
        return got
    try:
        return get(f"https://arxiv.org/html/{pid}")
    except urllib.error.HTTPError as err:
        if err.code != 404:
            raise
        got = None if first == "ar5iv" else _ar5iv(pid)   # (asked already)
        if not got:
            raise err from None
        return got


def _ar5iv_canonical(html_text):
    for tag in re.findall(r"<link\b[^>]*>", html_text, re.I):
        if re.search(r"""\brel=["']?canonical["']?\b""", tag, re.I):
            m = re.search(r"""\bhref=["'](https?://ar5iv\.labs\.arxiv\.org/html/[^"']+)["']""", tag, re.I)
            if m:
                return m.group(1)
    return ""


def fetch(pid, root: Path, force=False, first="html"):
    ref = arxiv_ref(pid)
    d = root / "papers" / pid
    d.mkdir(parents=True, exist_ok=True)
    src, meta_f = d / "source.html", d / "meta.json"
    if src.exists() and meta_f.exists() and not force:
        return d
    if src.exists() and not force:   # its HTML came, then its metadata did not: only that is asked for again
        html = src.read_bytes()
        html_text = html.decode("utf-8", "replace")
        final = _ar5iv_canonical(html_text)
    else:
        html, final = _fetch_html(ref, first)
        html_text = html.decode("utf-8", "replace")
        tmp = src.with_name(f"source.html.{uuid.uuid4().hex[:8]}.part")   # (never half a page, if the disk fails)
        tmp.write_bytes(html)
        tmp.replace(src)
    abs_html = get(f"https://arxiv.org/abs/{ref}")[0].decode("utf-8", "replace")
    metas = re.findall(r'<meta name="citation_(\w+)" content="([^"]*)"', abs_html)
    lic = re.search(r'href="(https?://(?:arxiv\.org/licenses|creativecommons\.org)[^"]+)"', abs_html)
    version = re.search(r"/html/\d{4}\.\d{4,5}(v\d+)", final) or re.search(r'src="\d{4}\.\d{4,5}(v\d+)/', html_text)
    meta = {
        "id": pid,
        **({"label": "arXiv:" + ref} if ref != pid else {}),
        "version": version.group(1) if version else "",
        "title": unescape(next((v for k, v in metas if k == "title"), pid)),
        "authors": [unescape(v) for k, v in metas if k == "author"],
        "date": next((v for k, v in metas if k == "date"), ""),
        "abs_url": f"https://arxiv.org/abs/{ref}",
        "html_url": final or f"https://arxiv.org/html/{ref}{version.group(1) if version else ''}",
        "license": lic.group(1) if lic else "",
    }
    meta_f.write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")
    return d


def image_name(src):
    """The name a page's figure is kept under beside it (fetch_images)."""
    return re.sub(r"[^\w.\-]", "_", src.split("/")[-1])


def image_names(srcs):
    """The name each of a page's figures is kept under: image_name's, and for those of different folders that share one
    (a/plot.png, b/plot.png) each with a mark of its own address, or one would be shown in the other's place. (As
    file names are compared on a Mac or Windows: Plot.png is plot.png.)"""
    of = {s: image_name(s) for s in srcs}
    count = Counter(n.lower() for n in of.values())
    return {s: f"{hashlib.sha256(s.encode()).hexdigest()[:8]}-{n}" if count[n.lower()] > 1 else n for s, n in of.items()}


def fetch_images(srcs, base_url, out_dir: Path, download=True):
    """Download figure images next to the built page, four at a time, each kept smaller (picture.py; one kept before
    that, as it came, stays as it is); returns {original src: local path}. With download=False, reuse local files only."""
    from concurrent.futures import ThreadPoolExecutor

    from . import picture

    names = image_names(srcs)

    def cached(s):
        name = names[s]
        return next((f for f in (out_dir / name, out_dir / (name + ".webp")) if f.is_file()), None)

    if not download:
        return {s: f"{out_dir.name}/{f.name}" for s in srcs if (f := cached(s))}
    out_dir.mkdir(parents=True, exist_ok=True)

    def one(s):
        name = names[s]
        f = cached(s)
        if f is None:
            data, kept = picture.compact(get(urllib.parse.urljoin(base_url, s))[0], name)
            f = out_dir / kept
            tmp = f.with_name(f"{f.name}.{uuid.uuid4().hex[:8]}.part")   # (a page built meanwhile never finds half a picture)
            tmp.write_bytes(data)
            tmp.replace(f)
        return s, f"{out_dir.name}/{f.name}"

    with ThreadPoolExecutor(4) as ex:
        return dict(ex.map(one, srcs))

