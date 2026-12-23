"""Reader pages. The same reader in two modes:
  app     served by the local server, with the sidebar, the language menu that can generate, settings
  static  one self-contained file (python -m textfold export): CSS, JS, data and images all inside

Fonts (Inter, Source Serif 4), KaTeX and Mermaid are kept in
textfold/web/vendor: the app serves them, a gallery keeps them beside its pages (assets), and a single file carries them
inside. The app loads remote figures that are absent from its cache in the browser.
"""
import base64
import gzip
import hashlib
import io
import json
import re
import urllib.parse
from functools import lru_cache
from html import escape, unescape
from pathlib import Path

from PIL import Image

from . import langs, store
from .fetch import fetch_images

WEB = Path(__file__).resolve().parent / "web"   # the reader's pages, styles, scripts and vendor files
VENDOR = WEB / "vendor"
APP_ASSETS = "/static/vendor/"


@lru_cache(maxsize=64)
def _asset(path, revision):
    data = path.read_bytes()
    return data, hashlib.sha256(data).hexdigest()


def shared_asset(name):
    path = WEB / name
    return _asset(path, store.file_revision(path))


@lru_cache(maxsize=32)
def compressed_asset(data):
    """Compress each distinct shared JS/CSS asset once, across papers and clients."""
    return gzip.compress(data, compresslevel=3, mtime=0)


def app_assets(html):
    """Shared scripts and styles keep their URLs until their contents change."""
    def version(m):
        name = m.group(2)
        _, key = shared_asset(name)
        return f'{m.group(1)}/static/{name}?v={key}"'
    return re.sub(r'((?:src|href)=")/static/([\w.-]+\.(?:js|css))"', version, html)


def _data(f, kind):
    return f"url(data:{kind};base64,{base64.b64encode(f.read_bytes()).decode()})"


def fonts_head(base=None, math=False):
    """The fonts, from base (the app's /static/vendor/, a gallery's assets/) or, with none, inside the page: there the
    Latin faces only, the rest falling back to the system's, and the math font when the page has formulas in MathML."""
    if base:
        return f'<link rel="stylesheet" href="{base}fonts/fonts.css">'
    css = (VENDOR / "fonts" / "fonts.css").read_text(encoding="utf-8")
    faces = [m.group(0) for m in re.finditer(r"/\* latin \*/\n@font-face \{.*?\}", css, re.S)]
    if math:
        faces += re.findall(r"@font-face \{[^}]*'Latin Modern Math'.*?\}", css, re.S)
    return "<style>" + "\n".join(re.sub(r"url\(([\w.-]+\.woff2)\)", lambda u: _data(VENDOR / "fonts" / u.group(1), "font/woff2"), f)
                                 for f in faces) + "</style>"


# The scripts a page saved as one file carries inside it, each as it is written there. A page shared by a link runs
# these and nothing else (share.hashes: the share server lets a script run by its hash)
INSIDE = {
    "i18n": lambda: (WEB / "i18n.js").read_text(encoding="utf-8"),
    "reader": lambda: (WEB / "reader.js").read_text(encoding="utf-8"),
    "katex": lambda: (VENDOR / "katex" / "katex.min.js").read_text(encoding="utf-8"),
    "mermaid": lambda: (VENDOR / "mermaid" / "mermaid.min.js").read_text(encoding="utf-8").replace("</script", "<\\/script"),
}


def _katex_inside():
    css = re.sub(r"url\((fonts/[\w-]+\.woff2)\)", lambda u: _data(VENDOR / "katex" / u.group(1), "font/woff2"),
                 (VENDOR / "katex" / "katex.min.css").read_text(encoding="utf-8"))
    return f'<style id="katex-css">{css}</style><script>{INSIDE["katex"]()}</script>'


def _mermaid_inside():
    return f"<script>{INSIDE['mermaid']()}</script>"


def _has_diagram(doc):
    """A diagram written in Mermaid (semantic.py: pre.pf-mermaid): only that needs Mermaid, a few megabytes."""
    return any(b["k"] == "raw" and "pf-mermaid" in b["html"] for b in doc["blocks"])


def _has_tex(doc):
    """Math the model wrote that matches no formula of the paper ({"x": latex}): KaTeX draws it when it is shown."""
    return '"x":' in json.dumps([doc["units"], doc["chunks"]])


def _drawn_tex(doc):
    """Formulas written in LaTeX (semantic.tex_math: a Markdown file's, math.pf-tex): KaTeX draws them as the page
    opens, so it is there before the reader's script."""
    return any('class="pf-tex"' in a["html"] for a in doc["atoms"].values()) or \
        any('class="pf-tex"' in b.get("html", "") for b in doc["blocks"])


def _mathml(doc):
    """Formulas the browser draws as MathML (a paper's from arXiv): the math font."""
    return any(a["kind"] == "math" and 'class="pf-tex"' not in a["html"] for a in doc["atoms"].values()) or \
        any(b["k"] == "eq" and 'class="pf-tex"' not in b["html"] for b in doc["blocks"])


def _katex_beside(base, defer=False):
    attribute = " defer" if defer else ""
    return f'<link rel="stylesheet" href="{base}katex.min.css"><script{attribute} src="{base}katex.min.js"></script>'


ANIMATED_INSIDE = 2_000_000   # a moving picture larger than this goes into a single-file page as its first frame


def data_uri(f, max_side=1600):
    if f.suffix.lower() == ".svg":  # vector stays vector: crisp at every zoom, and small for line plots
        svg = f.read_text(encoding="utf-8", errors="replace")
        # "&" escaped too: in the page's src="…" an entity of the SVG's own (&quot;) would be decoded first and break it
        return "data:image/svg+xml;charset=utf-8," + urllib.parse.quote(svg, safe=" /:=;,'()-._~!*+@?$")
    im = Image.open(f)
    if getattr(im, "is_animated", False) and f.stat().st_size <= ANIMATED_INSIDE:   # a small demo that moves, as it is
        return f"data:image/{(im.format or 'gif').lower()};base64," + base64.b64encode(f.read_bytes()).decode()
    im.thumbnail((max_side, max_side))
    if im.mode not in ("RGB", "RGBA"):
        im = im.convert("RGBA")
    buf = io.BytesIO()
    im.save(buf, "WEBP", quality=80, method=6)
    return "data:image/webp;base64," + base64.b64encode(buf.getvalue()).decode()


def inline_images(doc, app=False):
    """Figures go inside the page: one file that still works when forwarded, previewed, or opened on a phone. In the app
    a cached picture is the server's to give (/p/<id>/img/<name>): a page carrying a README's GIFs inside
    weighed ten megabytes, and the zoom copies its figures; that way they move as they should, and the page stays light."""
    meta = doc["meta"]
    cache = store.pdir(meta["id"]) / "img"
    local = fetch_images(doc["images"], meta["html_url"], cache, download=not app)
    pid = urllib.parse.quote(meta["id"])
    replacements = {}
    for src, path in local.items():
        uri = f"/p/{pid}/{path}" if app else data_uri(cache / path.split("/", 1)[1])
        replacements[src] = f'src="{escape(uri, quote=True)}"'
    if app:
        for src in doc["images"]:
            if src in replacements:
                continue
            try:
                uri = urllib.parse.urljoin(meta["html_url"], src)
                remote = urllib.parse.urlsplit(uri)
            except ValueError:
                continue
            if remote.scheme in ("http", "https") and remote.netloc:
                replacements[src] = f'src="{escape(uri, quote=True)}" loading="lazy" referrerpolicy="no-referrer"'
    for block in doc["blocks"]:
        if "html" in block:
            block["html"] = re.sub(r'(?<![\w-])src="([^"]*)"',
                                   lambda m: replacements.get(unescape(m[1]), m[0]), block["html"])
    from . import pdffigs   # an arXiv paper's drawings with words: cut from its PDF where the reader asked, else offered
    pdffigs.place(doc, cache, lambda name: f"/p/{pid}/img/{name}" if app else data_uri(cache / name))


INLINE_IMAGE = re.compile(r'src="data:image/(svg\+xml|png|jpeg|jpg|gif|webp);([^",]*),([^"]*)"')


def _external_images(html, cache, pid):
    """A picture the source inlined as a data: URI (ar5iv inlines whole drawings, megabytes each) becomes a file of the
    paper's img folder, asked for like any other picture: twelve inlined SVGs made a 27 MB page the browser could not
    draw before the reader gave up."""
    def repl(m):
        kind, params, data = m.group(1), m.group(2), m.group(3)
        ext = "svg" if kind == "svg+xml" else kind.replace("jpeg", "jpg")
        try:
            raw = (base64.b64decode(data) if params.startswith("base64")
                   else urllib.parse.unquote(data).encode("utf-8"))
        except Exception:
            return m.group(0)
        name = "inline-" + hashlib.sha1(raw).hexdigest()[:12] + "." + ext
        f = cache / name
        if not f.exists():
            cache.mkdir(parents=True, exist_ok=True)
            f.write_bytes(raw)
        return f'src="/p/{pid}/img/{name}"'
    return INLINE_IMAGE.sub(repl, html)


def payload(doc, app, katex=None, saved=None, pdf=None, mermaid=None):
    data = {k: doc[k] for k in ("meta", "atoms", "units", "chunks", "blocks", "bib", "edges", "alias")}
    if app:   # the page carries no picture inside it: the server gives it (a copy per block, the paper's own stays)
        pid = urllib.parse.quote(doc["meta"]["id"])
        cache = store.pdir(doc["meta"]["id"]) / "img"
        data["blocks"] = [{**b, "html": _external_images(b["html"], cache, pid)} if "html" in b else b
                          for b in data["blocks"]]
    if doc.get("gone"):   # the paragraphs and sections no longer in the text, by their ids (ids.py): where a link to one opens
        data["gone"] = doc["gone"]
    data["app"] = app
    data["langs"] = langs.natives()   # every language the text could be read in, by its own name (the menus)
    data["katex"] = katex   # where the reader finds KaTeX: a folder, "inside" the page, or nowhere (math stays as written)
    data["mermaid"] = mermaid   # and Mermaid, the same way (a diagram stays as its source)
    if pdf:   # a gallery's page: its PDF and PDF.js beside it ({"file", "pdfjs"}, relative to the page)
        data["pdfAt"] = pdf
    if saved:   # saved from the reader: its notes (kept apart from any other page's in the viewer's browser), its language
        data.update(saved)
    return json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")


def page(doc, app=False, assets=None, saved=None, pdf=None):
    """assets: for a static page published beside a folder holding web/vendor's fonts/ and katex/ (a gallery). saved:
    a page the reader saved for themself ({"notes", "saved", "lang"}: the notes chosen, an id of the file, its language).
    pdf: the paper's PDF beside a gallery's page, for the original pages next to the text ({"file", "pdfjs"})."""
    inline_images(doc, app)
    t = (WEB / "template.html").read_text(encoding="utf-8")
    if app:
        head = fonts_head(APP_ASSETS) + '<link rel="stylesheet" href="/static/reader.css"><link rel="stylesheet" href="/static/app.css">'
        # Discover scripts before the large inline document, execute them in order after it has been parsed.
        scripts = ""
        side, cls, katex = '<aside id="sidebar" class="collapsed"></aside>', "app", APP_ASSETS + "katex/"
        mermaid = APP_ASSETS + "mermaid/"
        if _drawn_tex(doc):
            head += _katex_beside(katex, defer=True)
        for script in ("i18n.js", "tutorial.js", "reader.js", "collection-index.js", "app.js", "webmcp.js"):
            head += f'<script defer src="/static/{script}"></script>'
        head = app_assets(head)
    else:
        head = fonts_head(assets, _mathml(doc)) + f"<style>{(WEB / 'reader.css').read_text(encoding='utf-8')}</style>"
        scripts = f"<script>{INSIDE['i18n']()}</script><script>{INSIDE['reader']()}</script>"
        side, cls, katex = "", "static", (assets + "katex/") if assets else None
        mermaid = (assets + "mermaid/") if assets else None
        if not assets and (_has_tex(doc) or _drawn_tex(doc) or (saved and saved.get("notes"))):   # (an answer's formulas need it too)
            head += _katex_inside()
            katex = "inside"
        elif assets and _drawn_tex(doc):
            head += _katex_beside(katex)
        if not assets and _has_diagram(doc):
            head += _mermaid_inside()
            mermaid = "inside"
    return (t.replace("{{TITLE}}", escape(doc["meta"].get("name") or doc["meta"]["title"])).replace("{{HEAD}}", head).replace("{{CLASS}}", cls)
             .replace("{{SIDEBAR}}", side).replace("{{SCRIPTS}}", scripts).replace("{{DATA}}", payload(doc, app, katex, saved, pdf, mermaid)))


def export(pid):
    doc = store.assemble(pid)
    out = store.DATA / "out" / pid
    out.mkdir(parents=True, exist_ok=True)
    f = out / "index.html"
    f.write_text(page(doc, app=False), encoding="utf-8")
    return f
