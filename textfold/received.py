"""A text someone shared, come into this library: the page Download makes (share.py: the one a link holds, or the
file downloaded from it), read back into a paper of its own, shared-<the page's own id>. It comes as the sender's
TextFold made it: its text as that TextFold read it (store.KEPT, there being no source to read again), its levels and
translations as layers, the notes the sender chose to send, and its PDF when one came with it. No model is asked; its
levels can be written again here, with this computer's model, as any paper's are.

A page is anyone's to make, so what it brings is checked as it comes in: the reader draws its HTML on the same origin
as the local API, so every piece of HTML in it goes through what an arXiv page goes through (latexml_safe), and an
address in it that is to be opened (the paper's own, its licence's) must be a web address.

The same page twice is the same paper: it opens what came the first time.
"""
import base64
import json
import re

from bs4 import BeautifulSoup

from . import library, pdf, share, store
from .latexml_safe import make_safe

DATA = re.compile(r'<script type="application/json" id="paper-data">(.*?)</script>', re.S)
TAG = re.compile(r"<[A-Za-z!/?]")
WEB = re.compile(r"https?://\S+", re.I)
PICTURE = re.compile(r"data:image/(?:png|jpe?g|gif|webp|svg\+xml)[;,]", re.I)
# the fields whose value is an address the reader opens or loads (the paper's own, its licence's, a link's, a picture's)
ADDRESS = {"abs_url", "html_url", "pdf_url", "url", "license", "href", "src", "link", "open", "pdfOpen"}
# what store.assemble and the server add to a paper's meta as it is read: made again here from the layers
MADE = {"langs", "stale", "versions", "translated", "lang", "pending", "history", "cjk", "gaps", "name", "titles"}
KEYS = ("atoms", "units", "chunks", "blocks", "bib", "edges", "alias")


class NotShared(ValueError):
    """Not a page TextFold made (no paper in it, or one in a shape it never writes)."""


def data_of(html):
    """The paper a page carries (#paper-data), its shape checked; NotShared when there is none."""
    m = DATA.search(html if isinstance(html, str) else html.decode("utf-8", "replace"))
    if not m:
        raise NotShared("not-shared")
    try:
        data = json.loads(m.group(1))   # ("<\/", as build.payload writes "</", is JSON's own escape of "/")
    except ValueError:
        raise NotShared("not-shared") from None
    meta = data.get("meta") if isinstance(data, dict) else None
    if not (isinstance(meta, dict) and isinstance(meta.get("title"), str) and isinstance(meta.get("id"), str)
            and isinstance(data.get("units"), dict) and isinstance(data.get("atoms"), dict)
            and isinstance(data.get("chunks"), list) and isinstance(data.get("blocks"), list)
            and isinstance(data.get("edges", []), list) and isinstance(data.get("alias", {}), dict)
            and all(isinstance(u, dict) for u in data["units"].values())
            and all(isinstance(c, dict) and isinstance(c.get("id"), str) for c in data["chunks"])
            and re.fullmatch(r"[0-9a-f]{12}", str(data.get("saved") or ""))):
        raise NotShared("not-shared")
    return data


def safe(x, key=""):
    """x with its HTML stripped of what could run (latexml_safe), and an address under a key that names one kept only
    when it is a web address (a picture's src: a picture's data too). A string no rule touches stays as it was."""
    if isinstance(x, dict):
        return {k: safe(v, k) for k, v in x.items()}
    if isinstance(x, list):
        return [safe(v, key) for v in x]
    if not isinstance(x, str):
        return x
    if key in ADDRESS and x and not (WEB.fullmatch(x.strip()) or (key == "src" and PICTURE.match(x.strip()))):
        return ""
    if TAG.search(x):
        soup = BeautifulSoup(x, "html.parser")
        before = str(soup)
        make_safe(soup)
        if str(soup) != before:
            return str(soup)
    return x


def add(html, link=None):
    """The paper a shared page carries, in the library: its id (the same page brought again: the one it made then)."""
    data = data_of(html)
    pid = f"shared-{data['saved']}"
    d = store.pdir(pid)
    if (d / "meta.json").exists():
        return pid
    data = {k: safe(data.get(k)) for k in ("meta", *KEYS, "notes", "gone")} | {k: data.get(k) for k in ("pdf", "pdfmap")}
    sent = data["meta"]
    base = sent.get("lang") if isinstance(sent.get("lang"), str) else "en"
    versions = sent.get("versions") if isinstance(sent.get("versions"), dict) else {}
    titles = sent.get("titles") if isinstance(sent.get("titles"), dict) else {}
    langs = [x for x in sent.get("langs") or [] if isinstance(x, str)]
    stale = set(x for x in sent.get("stale") or [] if isinstance(x, str))
    meta = {k: v for k, v in sent.items() if k not in MADE}
    was = sent.get("shared") if isinstance(sent.get("shared"), dict) else {}   # (a text shared on: the paper it first was)
    came = was["id"] if sent["id"].startswith("shared-") and isinstance(was.get("id"), str) and store.valid_id(was["id"]) else sent["id"]
    meta.update(id=pid, lang=base, shared={"id": came, "link": link if link and WEB.fullmatch(link) else None,
                                           "received": store.stamp()})
    if not meta.get("label") and store.ARXIV_ID.fullmatch(came):   # (an arXiv paper is named by its id, not this one)
        meta["label"] = f"arXiv:{came}{meta.get('version') or ''}"
    units, chunks = data["units"], data["chunks"]
    edges = [e for e in data["edges"] or [] if isinstance(e, dict)]
    kept = {"atoms": data["atoms"], "units": {uid: {k: v for k, v in u.items() if k not in ("lad", "tr")} for uid, u in units.items()},
            "chunks": [{k: v for k, v in c.items() if k not in ("lad", "tr")} for c in chunks],
            "blocks": data["blocks"], "bib": data["bib"] or "", "images": [], "alias": data["alias"] or {},
            "edges": [e for e in edges if e.get("rel") == "ref"]}   # (the text's own; the rest are its levels', below)
    d.mkdir(parents=True, exist_ok=True)
    try:
        _write(d / store.KEPT, kept)
        if base in langs:   # its levels were written (else the reader's own, made as it opens)
            en = versions.get(base) or store.stamp()
            store.write(pid, "en", {"version": en, "model": None, "lang": base,
                                    "units": {uid: u["lad"] for uid, u in units.items() if "lad" in u},
                                    "chunks": {c["id"]: c.get("lad") for c in chunks},
                                    "edges": [e for e in edges if e.get("rel") != "ref"]})
            for lang in langs:
                if lang == base:
                    continue
                store.write(pid, f"tr-{lang}", {
                    "version": versions.get(lang) or store.stamp(), "base": "" if lang in stale else en, "model": None,
                    "units": {uid: u["tr"][lang] for uid, u in units.items() if isinstance(u.get("tr"), dict) and lang in u["tr"]},
                    "chunks": {c["id"]: c["tr"][lang] for c in chunks if isinstance(c.get("tr"), dict) and lang in c["tr"]},
                    "title": titles.get(lang)})
        if isinstance(data["gone"], dict):   # paragraphs and sections gone from its text: where a link to one opens
            _write(d / "ids.json", {"format": "textfold/ids", "version": 1, "units": data["gone"].get("units") or {},
                                    "sections": data["gone"].get("sections") or {}})
        sent_notes = [n for n in data["notes"] or [] if isinstance(n, dict) and str(n.get("id", "")).startswith("n-")
                      and isinstance(n.get("anchor"), dict)]
        if sent_notes:
            _write(d / "notes.json", {"format": "textfold/notes", "version": 1,
                                      "paper": {"id": pid, "version": meta.get("version"), "title": meta["title"],
                                                "url": meta.get("abs_url")}, "notes": sent_notes})
        original = _pdf(data["pdf"])
        if original:
            pdf.keep(pid, original)
            meta["shared"]["pdf"] = True
            if isinstance(data["pdfmap"], dict) and came.startswith("pdf-"):   # its paragraphs' places on the pages
                _write(d / "pdfmap.json", data["pdfmap"])
                meta["shared"]["pdfmap"] = True
        _write(d / "meta.json", meta)   # last: a paper is in the library once its meta is
    except BaseException:
        import shutil
        shutil.rmtree(d, ignore_errors=True)
        raise
    if isinstance(sent.get("name"), str) and sent["name"].strip():   # the name its sender gave it
        library.name(pid, sent["name"])
    return pid


def receive(link):
    """The paper a share link holds, brought into the library: (its id, its title)."""
    return _titled(add(share.received(link), share.link_of(link)))


def _titled(pid):
    return pid, json.loads(store.read_text(store.pdir(pid) / "meta.json")).get("title", "")


def _pdf(b64):
    """The PDF a page brought (base64), when it is one; else None."""
    if not isinstance(b64, str) or len(b64) > (share.MAX_FILE * 4) // 3 + 4:
        return None
    try:
        raw = base64.b64decode(b64, validate=True)
    except ValueError:
        return None
    return raw if raw.startswith(b"%PDF-") else None


def _write(f, data):
    tmp = f.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    tmp.replace(f)
