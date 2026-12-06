"""Download a paper's arXiv HTML (LaTeXML) and its metadata, once; and every download of TextFold's (urlread): a
network that drops a connection now and then is asked again, rather than ending the import."""
import email.utils
import http.client
import json
import re
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from html import unescape
from pathlib import Path

from . import __version__

UA = {"User-Agent": f"TextFold/{__version__} (research prototype; github.com/chenxiachan/textfold)"}


AR5IV = re.compile(r"^https?://ar5iv(?:\.labs\.arxiv)?\.org/(?:html|abs)/(\d{4}\.\d{4,5}(?:v\d+)?)(?:[/?#].*)?$", re.I)


def ar5iv_url(ref):
    """'https://ar5iv.labs.arxiv.org/html/2610.28480' -> its normalized HTML address, else None."""
    m = AR5IV.match((ref or "").strip())
    return f"https://ar5iv.labs.arxiv.org/html/{m.group(1)}" if m else None


def paper_id(ref):
    """'https://arxiv.org/abs/2512.23916v2' -> '2512.23916' (the reader always follows the latest version)."""
    m = re.search(r"(\d{4}\.\d{4,5})(v\d+)?", ref)
    if not m:
        raise ValueError(f"not an arXiv id: {ref}")
    return m.group(1)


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


def fetch(pid, root: Path, force=False):
    d = root / "papers" / pid
    d.mkdir(parents=True, exist_ok=True)
    src, meta_f, url_f = d / "source.html", d / "meta.json", d / "url.txt"
    if src.exists() and meta_f.exists() and not force:
        return d
    saved = ar5iv_url(url_f.read_text(encoding="utf-8")) if url_f.exists() else None
    if not saved and force and meta_f.exists():
        try:
            saved = ar5iv_url(json.loads(meta_f.read_text(encoding="utf-8")).get("html_url"))
        except (OSError, ValueError):
            saved = None
    if src.exists() and not force:   # its HTML came, then its metadata did not: only that is asked for again
        html, final = src.read_bytes(), saved or ""
    else:
        html_url = saved or f"https://arxiv.org/html/{pid}"
        html, final = get(html_url)
        if saved and b"ltx_document" not in html:
            raise urllib.error.HTTPError(html_url, 404, "no-html", {}, None)
        tmp = src.with_name(f"source.html.{uuid.uuid4().hex[:8]}.part")   # (never half a page, if the disk fails)
        tmp.write_bytes(html)
        tmp.replace(src)
    abs_html = get(f"https://arxiv.org/abs/{pid}")[0].decode("utf-8", "replace")
    metas = re.findall(r'<meta name="citation_(\w+)" content="([^"]*)"', abs_html)
    lic = re.search(r'href="(https?://(?:arxiv\.org/licenses|creativecommons\.org)[^"]+)"', abs_html)
    version = re.search(r"/html/\d{4}\.\d{4,5}(v\d+)", final) or re.search(r'src="\d{4}\.\d{4,5}(v\d+)/', html.decode("utf-8", "replace"))
    meta = {
        "id": pid,
        "version": version.group(1) if version else "",
        "title": unescape(next((v for k, v in metas if k == "title"), pid)),
        "authors": [unescape(v) for k, v in metas if k == "author"],
        "date": next((v for k, v in metas if k == "date"), ""),
        "abs_url": f"https://arxiv.org/abs/{pid}",
        "html_url": final or f"https://arxiv.org/html/{pid}{version.group(1) if version else ''}",
        "license": lic.group(1) if lic else "",
    }
    meta_f.write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")
    url_f.unlink(missing_ok=True)
    return d


def image_name(src):
    """The name a page's figure is kept under beside it (fetch_images)."""
    return re.sub(r"[^\w.\-]", "_", src.split("/")[-1])


def fetch_images(srcs, base_url, out_dir: Path):
    """Download figure images next to the built page, four at a time, each kept smaller (picture.py; one kept before
    that, as it came, stays as it is); returns {original src: local path}."""
    from concurrent.futures import ThreadPoolExecutor

    from . import picture

    out_dir.mkdir(parents=True, exist_ok=True)

    def one(s):
        name = image_name(s)
        f = next((g for g in (out_dir / name, out_dir / (name + ".webp")) if g.exists()), None)
        if f is None:
            data, kept = picture.compact(get(urllib.parse.urljoin(base_url, s))[0], name)
            f = out_dir / kept
            tmp = f.with_name(f"{f.name}.{uuid.uuid4().hex[:8]}.part")   # (a page built meanwhile never finds half a picture)
            tmp.write_bytes(data)
            tmp.replace(f)
        return s, f"{out_dir.name}/{f.name}"

    with ThreadPoolExecutor(4) as ex:
        return dict(ex.map(one, srcs))

