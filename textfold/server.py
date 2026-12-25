"""The local server: python -m textfold serve  ->  http://localhost:3017  (ThoughtDAG keeps 3001)

  GET  /                      landing: paste a link, pick a language, the list of papers
  GET  /p/<id>?lang=xx        a paper in the reader
  GET  /api/papers            the papers on disk, each with when it came in and was last opened (library.py), and its
                              citekey when it was read from a Zotero item that has one (zotero.citekeys)
  GET  /api/jobs              generation jobs (queued, running, recently finished); a conversion or the engine's install
                              running: ran, the seconds since it began, and a conversion quiet, since its engine last
                              wrote a line (#113)
  POST /api/jobs/stop         {id}: stop a job: a queued one is dropped; a running one ends: an agent's calls under way
                              at once (agents.run), an API's once they return. What was answered before is kept in the
                              cache, so starting it again goes on from there
  POST /api/generate          {paper, lang, force}: queue a generation; one runs at a time. paper: an arXiv id or
                              link, a PMC or PPR id, a DOI (Europe PMC, epmc.py), or a stored document's id
  POST /api/import            {name, text, id?}: store a Markdown file as a paper (local.py); its id, to generate. With
                              id (a Markdown document stored before, md-…, or a converted PDF or file, pdf-… doc-…): its
                              text replaced by this one under the same id, its notes found again in it and its levels
                              set aside ({paper, title, replaced: true, pending: the languages they were in}; not
                              while it is being generated); then /api/generate in each folds it again, asking the model
                              only for the sections that changed
  GET  /api/text/<id>         {text, original}: a document's text as Markdown (local.text_of), for the reader to put
                              right (a PDF's OCR, a page's words) and send back to /api/import with its id; original: the text it had
                              when it was last generated, before the edits since (null: none; local.original)
  GET  /api/check/<id>        a page sent from the browser checked against its reading as the reader shows it
                              (adapt.stored: what it lacks, formulas not there, what it took from outside the
                              article, examples of each); 404: no page kept with it
  GET  /api/translation/<id>  ?lang=&unit=&sents=0,1&section=: a translation as text to put right ({text, at}: where the
                              sentences selected are in it, or the section's title; corrections.text_of)
  POST /api/translation/parts {id, lang, units, chunks}: a translation as it is made (partial), its paragraphs and
                              sections but those named (the page has them): {units, chunks, title, partial}
  POST /api/translation       {id, lang, text, relevel}: that text as the reader edited it, kept with the notes and laid
                              over the translation when it is made again (corrections.save; relevel: the paragraphs
                              changed have their levels written again at the language's next generation). 400 with
                              {error, line, want, got} when it does not read back one to one
  POST /api/places            {id, spans: [[from, to], ...]}: where each place of that text is read on the page
                              ({places: [{words: [{unit, tokens}], at: {unit, token, after}} | {section} | null]}:
                              local.places), the edit history's changes marked on it
  GET  /api/models            saved configuration and the last model discovery results (no service probes); its "lang", the
                              reader's language as the page last told it (null until it has), for other programs
  GET  /api/whatsnew          what the page says as it opens after an update: {version, updated, news, last} (news.py)
                              ·  POST {seen}: the reader told of that release
  GET  /api/langs             the languages a text can be read in: [{code, name}], each by its own name (langs.py)
  POST /api/models/refresh    refresh local model services in the background; GET /api/models reports progress/errors
  POST /api/models/select     {model, effort}: the model generations use; {task: "ask", model, effort}: the one questions
                              are answered with (none: the same) and its reasoning level (none: the default)
  POST /api/agents/scan       look for agents again (also done at startup)
  POST /api/agents/probe      {command, protocol?}: a custom agent's program, version, the agent it speaks as, its models
  POST /api/agents/save       {key?, name, command, protocol, models: [{id, name?, efforts?}]}  ·  POST /api/agents/remove {key}
  POST /api/providers/probe   {base, api_key | key, preset}: a provider's /models
  POST /api/providers/save    {key?, preset, name, base, api_key?, models}  ·  POST /api/providers/remove {key}
  POST /api/settings          {use_thoughtdag_env}, {pdf_tier}, {pdf_online}, {arxiv_source} (html, ar5iv or pdf: read from
                              first), {lang} (one of langs.py; else 400)  ·  POST /api/settings/test
                              {model?} or {task: "ask"}: one tiny call
  GET  /notes                 every note of the library on one page, to pick some and make a reading record of them (record.py)
  GET  /api/notes             every note of the library: {papers, notes (newest first), summaries, used} (record.everything)
  GET  /api/notes/<id>        the reader's notes on a paper (docs/notes-format.md)
  GET  /api/doc/<id>?lang=xx  the document in the TextFold format (docs/format.md), as `textfold get --json` writes it,
                              from its layers alone: nothing is generated, no model is called
  POST /api/files             a file dropped on the landing, its bytes (X-Name, X-Lang): a PDF (X-Refs: the papers it
                              names), or a Word, PowerPoint, Excel, EPUB, HTML file or picture: through the PDF engine
  GET  /api/pdf/<id>          the paper's original PDF (arXiv, PubMed Central, bioRxiv), fetched once and kept (pdf.py)
  POST /api/pdf/<id>          the PDF itself (the reader's copy, when the server would not give it): kept the same way
  POST /api/pdf-figures/<id>  an arXiv paper's drawings with words cut from its PDF (fetched once): {cut: how many};
                              {back: true}: as the HTML has them again
  POST /api/notes/<id>        {op: "put", note} or {op: "delete", id}
  POST /api/export            {paper, lang, langs: "current" | "all", kinds: ["hl", "note", "ask"], pdf}: the paper as one
                              HTML file: its levels, the reader's notes of the kinds chosen, and (pdf) its original PDF
                              with PDF.js, for the side-by-side view
  POST /api/ask               {paper, id, question, req, tools}: the model answers a note's question; the answer is stored in it
                              (tools: an agent on this computer looks it up on the web with its own tools: agents.py)
  POST /api/ask/stop          {req}: that question stopped: its answer, when it comes, is not stored
  POST /api/record            {items: [{paper, note}], ui, kind: "digest" | "ask", question}: a document of the library made
                              of those notes, in its folder of records, as a job (the sidebar shows it being written; its
                              pid once done): the overview the model writes of them (without a model, the notes alone), or
                              a question's answer (503 no-model at once without one)
  GET  /api/record/<id>/obsidian  the same as Markdown for Obsidian, kept as it was made ({name, text})
  POST /api/record/raw        {items, ui}: the notes themselves, as they are, Markdown for Obsidian ({name, text}); no model
  GET  /api/record/templates  ?ui=: the ways to write from notes: three built in, then the reader's own ([{id, name, prompt?, own}])
  POST /api/record/templates  {op: "put", id?, name, prompt} | {op: "delete", id}: one of the reader's own kept or taken out; the list
  POST /api/ask               {paper, id, question, req, tools}: the model answers a note's question; the answer is stored in it
                              (tools: an agent on this computer looks it up on the web with its own tools: agents.py)
  POST /api/ask/stop          {req}: that question stopped: its answer, when it comes, is not stored
  POST /api/papers/delete     {paper}: move a paper to papers/.trash, kept 30 days (not while it is being generated); the
                              list. Or {papers: [ids]}: each that can go; {papers: the list, deleted: [ids], busy: [ids]}
  POST /api/papers/restore    {papers: [ids]}: those deleted last back from papers/.trash, in their folders (the
                              reader's Undo); {papers: the list, folders, restored: [ids]}
  POST /api/papers/name       {paper, name}: what the reader calls it in the library ("": its own title again); the list
  GET  /api/folders           the reader's folders (inside one another) and which document is in which (library.py)
  POST /api/folders           {op: new | rename | delete | nest | move, ...}: one change; the folders after it
  GET  /api/bridge             the ChatGPT bridge (127.0.0.1:10531): running and its models, or what starting it needs
  POST /api/bridge/start       start it detached (bridges.py)
  POST /api/openrouter/start   {back}: the OpenRouter consent URL (OAuth PKCE); GET /oauth/openrouter is its return
  GET  /api/zotero             Zotero Desktop (its local API): running, its libraries, the one chosen (zotero.py)
  GET  /api/zotero/collections ?lib=users/0 | groups/<id>: the library's collections, each with its parent
  GET  /api/zotero/items       ?lib=…&collection=<key>&q=…: its items, each with the document it became, if any
  POST /api/zotero/library     {library}: the one to browse, kept
  POST /api/zotero/read        {item: "<lib>/<key>", lang}: an item read. {ref} for its paper online, generated as a
                               link is; else its file, taken as a file dropped on the landing is (/api/files' reply)

Loopback only, and POSTs from other origins are refused. A request addressed to any name but this computer's own
(localhost, 127.0.0.1, [::1]) is answered 421 and nothing else: a web page that points its own domain at 127.0.0.1 (DNS
rebinding) is the same origin as its requests to the browser, so only the name they carry tells them apart. Settings and
keys live in ~/.textfold/settings.json (mode 600), never in the project folder, which may be synced or shared.
"""
import base64
import gzip
import json
import math
import os
import queue
import re
import shutil
import signal
import sqlite3
import subprocess
import tempfile
import threading
import time
import traceback
import urllib.parse
import urllib.request
import uuid
from collections import OrderedDict
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, quote, unquote, urlparse

from . import bundles, identifiers, import_history
from . import __version__, adapt, agents, bridges, build, corrections, engine, fetch, fold, ids, langs, library, llm, local, models, news, notes, office, paper_chat, pdf, pdfdoc, pdffigs, pdftext, pipeline, providers, reader_cache, received, record, share, store, zotero

STATIC = {"collection-index.js": "text/javascript", "app.js": "text/javascript", "app.css": "text/css", "reader.js": "text/javascript",
          "reader.css": "text/css", "i18n.js": "text/javascript", "tutorial.js": "text/javascript", "webmcp.js": "text/javascript",
          "library.js": "text/javascript", "library.css": "text/css",
          "notes.js": "text/javascript", "notes.css": "text/css", "paper-chat.js": "text/javascript"}
# fonts and KaTeX, kept here so that no page asks another server for them (web/vendor)
IMAGE_TYPES = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif", ".webp": "image/webp",
               ".svg": "image/svg+xml"}   # (a drawing inlined in the source, served as a file: build._external_images)
VENDOR_TYPES = {".css": "text/css; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".mjs": "text/javascript; charset=utf-8", ".woff2": "font/woff2",
                ".txt": "text/plain; charset=utf-8", ".wasm": "application/wasm"}


def vendor_file(rel):
    """A file of web/vendor by its path under /static/vendor/, or None: nothing outside it, nothing but those kinds."""
    root = (build.WEB / "vendor").resolve()
    f = (root / rel).resolve()
    return f if rel and root in f.parents and f.is_file() and f.suffix in VENDOR_TYPES else None


def news_file(name):
    """A picture of What's new (whatsnew.json: an item's media) by its name under /static/news/, or None: web/news's
    own pictures, nothing else."""
    root = (build.WEB / "news").resolve()
    f = (root / name).resolve()
    return f if name and f.parent == root and f.is_file() and f.suffix in IMAGE_TYPES else None


# Only an explicit refresh contacts local services. Page rendering reads the last results,
# and a failed probe leaves that service's previous result available.
DISCOVERY = {"live": {"ollama": [], "bridge": None}, "bridge": {"running": False, "node": bool(shutil.which("npx"))},
             "refreshing": False, "ready": False, "error": ""}
DISCOVERY_LOCK = threading.Lock()


def refresh_models():
    with DISCOVERY_LOCK:
        if DISCOVERY["refreshing"]:
            return
        DISCOVERY["refreshing"] = True

    def refresh():
        live = dict(DISCOVERY["live"])
        status = DISCOVERY["bridge"]
        errors = []
        try:
            if not os.environ.get("TEXTFOLD_NO_MODELS"):
                try:
                    live["ollama"] = providers.ollama_models(strict=True)
                except Exception:
                    errors.append("Ollama")
                try:
                    status = bridges.bridge_status(fresh=True, strict=True)
                    live["bridge"] = bridges.bridge_provider(providers.NOT_TEXT, status)
                except Exception:
                    errors.append("ChatGPT bridge")
        finally:
            with DISCOVERY_LOCK:
                DISCOVERY.update(live=live, bridge=status, ready=DISCOVERY["ready"] or not errors,
                                 error=", ".join(errors), refreshing=False)

    threading.Thread(target=refresh, daemon=True).start()


def models_payload():
    s = models.load_settings()
    with DISCOVERY_LOCK:
        discovery = dict(DISCOVERY)
    cat, provs = models.catalog(s, discovery["live"])
    # While the agents are still being looked for, or the local services not yet asked, a saved choice missing from the
    # list is not known to be gone: it shows as saved, and the reader's choice is not switched under them. Once both are
    # known, one that is gone gives way as a generation's does (models.default_model), so the page names the model the
    # next generation uses.
    if agents.STATE["scanning"] or not agents.STATE["scanned_at"] or not discovery["ready"]:
        for mid in (s.get("model"), s.get("ask_model")):
            if mid and not any(m["id"] == mid for m in cat):
                cat.append({"id": mid, "name": mid, "kind": "api", "group": "saved", "efforts": []})
    selected = models.default_model(s, cat)
    ask, ask_effort = models.ask_choice(s, cat)
    name = lambda mid: next((m["name"] for m in cat if m["id"] == mid), mid)
    return {
        "models": cat, "selected": selected, "selectedName": name(selected),
        "askModel": ask, "askEffort": ask_effort, "askName": name(ask) if ask and ask != selected else "",
        "efforts": s.get("efforts") or {}, "bridge": discovery["bridge"],
        "discovery": {k: discovery[k] for k in ("refreshing", "ready", "error")},
        "agents": [{k: a[k] for k in ("runtime", "label", "binary", "path", "version", "runnable", "error")} | {"models": len(a["models"])}
                   for a in agents.STATE["agents"]],
        "scanning": agents.STATE["scanning"], "scannedAt": agents.STATE["scanned_at"],
        "customAgents": [{k: a.get(k) for k in ("key", "name", "command", "protocol")} | {"models": [m["id"] for m in a.get("models") or []]}
                         for a in s.get("custom_agents") or []],
        "protocols": agents.PROTOCOLS,
        "providers": [{"key": p["key"], "name": p["name"], "source": p["source"], "base": p["base"], "protocol": p["protocol"],
                       "preset": p.get("preset"), "models": [m["id"] for m in p["models"]],
                       "hasKey": bool(p["api_key"]) and p["api_key"] not in ("none", "ollama")} for p in provs],
        "presets": providers.PRESETS[:-1] + [models.ANTHROPIC_PRESET, providers.PRESETS[-1]],
        "useThoughtdagEnv": s.get("use_thoughtdag_env", True), "thoughtdagEnv": providers.THOUGHTDAG_ENV.exists(),
        "pdfTier": s.get("pdf_tier") or "fast", "pdfOnline": s.get("pdf_online") is not False, "engine": engine.status(), "storage": store.storage_status(),
        "arxivSource": s.get("arxiv_source") if s.get("arxiv_source") in models.ARXIV_SOURCES else "html",
        "lang": s.get("lang") if s.get("lang") in langs.LANGS else None,
    }


class Jobs:
    """Resolve batch identifiers separately from paper generation and local PDF conversion."""

    def __init__(self):
        self.items, self.q, self.eq = {}, queue.Queue(), queue.Queue()
        self.batch_queue = queue.Queue()
        self.history = import_history.ImportHistory(store.DATA)
        self.batch_watch = {}
        self.watch_lock = threading.Lock()
        self.document_locks = [threading.Lock() for _ in range(32)]
        self.submissions = threading.Lock()
        self.stops = {}   # job id -> threading.Event, set when the reader stops it (kept out of the job: it is sent as JSON)
        self.pending = {}  # files that wait for the engine to be installed: pid -> (file, name, lang)
        for side in (store.DATA / "uploads").glob("*.json"):   # (kept beside each, so a restart forgets none)
            try:
                w = json.loads(store.read_text(side))
                f = side.parent / Path(w.get("file") or side.stem + ".pdf").name
                if f.exists() and not (store.pdir(f.stem) / "meta.json").exists():
                    self.pending[f.stem] = (str(f), w["name"], w["lang"])
            except (OSError, ValueError, KeyError, AttributeError):
                pass
        for _ in range(2):
            threading.Thread(target=self.work, daemon=True).start()
        threading.Thread(target=self.work_engine, daemon=True).start()
        threading.Thread(target=self.work_batches, daemon=True).start()

    def _new(self, q, **kw):
        job = {"id": uuid.uuid4().hex[:10], "kind": "generate", "pid": "", "lang": "", "force": False, "status": "queued",
               "stage": "queued", "done": 0, "total": 0, "error": "", "log": [], "created": time.time(), "finished": None, **kw}
        if job["kind"] == "batch":
            self.history.start(job)
        self.items[job["id"]] = job
        self.stops[job["id"]] = threading.Event()
        q.put(job["id"])
        return job

    def _same(self, **kw):   # the same request already waiting or running (and not being stopped) is that job
        return next((j for j in list(self.items.values()) if j["status"] in ("queued", "running") and not j.get("stopping")
                     and all(j.get(k) == v for k, v in kw.items())), None)

    def submit(self, ref, lang, force, attach=None, folder=None):
        pid = store.resolve(ref)
        with self.submissions:
            same = self._same(kind="generate", pid=pid, lang=lang, force=bool(force), attach=attach)
            if same:
                if folder and not same.get("folder"):
                    same["folder"] = folder
                return same
            return self._new(self.q, pid=pid, lang=lang, force=bool(force), attach=attach, folder=folder)

    def batch_import(self, text, lang, parent, name):
        refs, duplicates, unmatched = identifiers.extract(text)
        if not refs:
            raise ValueError("没有识别到 DOI、arXiv、PMID、PMC 或 PPR 编号。")
        if parent and not any(f["id"] == parent for f in library.folders()["folders"]):
            raise ValueError("目标集合已删除，请重新选择。")
        folder = parent
        if name is not None:
            created = library.change({"op": "new", "name": name, "parent": parent})["folders"][-1]
            folder = created["id"]
        with self.submissions:
            return self._new(self.batch_queue, kind="batch", title=name or "批量导入", folder=folder,
                             refs=refs, total=len(refs), duplicates=duplicates, unmatched=unmatched,
                             entries=[], lang=lang)

    def work_batches(self):
        while True:
            job = self.items[self.batch_queue.get()]
            if job["status"] == "stopped":
                continue
            stop = self.stops[job["id"]]
            job["status"] = "running"
            try:
                self._dispatch_batch(job, stop)
            except Exception as error:
                self._end(job, error, stop)
                self._finish_batch(job)

    def _dispatch_batch(self, job, stop):
        seen = set()
        for ref in job["refs"]:
            if stop.is_set():
                raise llm.Stopped()
            entry = {"ref": ref}
            pid = None
            try:
                pid = store.resolve(ref)
                if stop.is_set():
                    raise llm.Stopped()
                if pid in seen or store.readable(pid):
                    entry["state"] = "existing"
                else:
                    child = self.submit(pid, job["lang"], False, folder=job["folder"])
                    entry["job"] = child["id"]
                seen.add(pid)
            except llm.Stopped:
                raise
            except Exception as error:
                entry["error"] = str(error)[:240]
            if "job" in entry:
                with self.watch_lock:
                    self._track_import(job["id"], ref, child)
            else:
                self.history.entry(job["id"], ref, pid, entry.get("state", "error"), entry.get("error", ""))
            job["entries"].append(entry)
            job["done"] += 1
        job.update(status="done", stage="done", finished=time.time())
        self._finish_batch(job)

    def convert(self, pid, file, name, lang, tier=None, replace=False):
        """A file through the engine (then generated): file is on disk; replace converts a stored one again."""
        tier = engine.tier_for(file, tier or models.load_settings().get("pdf_tier") or "fast")
        with self.submissions:
            return self._same(kind="convert", pid=pid) or self._new(self.eq, kind="convert", pid=pid, lang=lang,
                    file=str(file), name=name, title=name, tier=tier, replace=bool(replace))

    def wait_for_engine(self, pid, file, name, lang):
        """A file kept until the engine is installed (then converted), with a note of its name and language beside it."""
        self.pending[pid] = (str(file), name, lang)
        Path(file).with_suffix(".json").write_text(json.dumps({"name": name, "lang": lang, "file": Path(file).name}, ensure_ascii=False), encoding="utf-8")

    def read_pdf(self, pid, file, name, lang):
        """A PDF that has its words in it, read by TextFold itself while the engine is not installed (pdftext.py), the
        file gone from uploads/ once it is stored: its levels' job, or None when it needs the engine (a scan)."""
        if not pdftext.save(pid, file, name):
            return None
        Path(file).unlink(missing_ok=True)
        return self.submit(pid, lang, False)

    def record(self, items, ui, kind, question, title, template=""):
        """A document made of notes picked (record.make), on a thread of its own: its model's call waits on the
        network beside any generation. Listed with the jobs, so the sidebar shows it being written; stopped, nothing
        is kept."""
        job = {"id": uuid.uuid4().hex[:10], "kind": "record", "pid": "", "lang": "", "force": False, "status": "running",
               "stage": "write", "done": 0, "total": 0, "error": "", "log": [], "created": time.time(), "finished": None, "title": title}
        self.items[job["id"]] = job
        self.stops[job["id"]] = stop = threading.Event()

        def run():
            try:
                try:
                    spec = models.ask_spec()
                except RuntimeError:   # none: the notes alone
                    spec = None
                pid, name = record.make(items, ui, kind, question, spec, stop=stop, template=template)
                job.update(pid=pid, title=name, status="done", stage="done")
            except llm.Stopped:
                job.update(status="stopped")
            except record.NoModel:
                job.update(status="error", error="no-model")
            except Exception as e:   # the model failed: nothing is kept, the reader can ask again
                job.update(status="error", error=str(e)[:600])
                job["log"].append(traceback.format_exc()[-2000:])
            job["finished"] = time.time()
        threading.Thread(target=run, daemon=True).start()
        return job

    def install_engine(self):
        with self.submissions:
            return self._same(kind="install") or self._new(self.eq, kind="install", title="PDF engine")

    def superseded(self, pid):
        """A document about to be converted again: the languages it has, is being generated in, and its edited text
        waits to be generated again in (store.pending), the generations of its old text stopped (what they would write
        belongs to that text: a translation of another text's paragraphs, laid on the new ones by their places)."""
        en = store.read(pid, "en")
        langs = ([store.text_lang(pid, en)] if en else []) + store.languages(pid)
        langs += store.pending(pid, json.loads(store.read_text(store.pdir(pid) / "meta.json")), en)
        for j in list(self.items.values()):
            if j["kind"] == "generate" and j["pid"] == pid and j["status"] in ("queued", "running"):
                langs.append(j["lang"])
                self.stop(j["id"])
        return list(dict.fromkeys(langs))

    def stop(self, job_id):
        job = self.items.get(job_id)
        if not job or job["status"] not in ("queued", "running"):
            return job
        self.stops[job_id].set()
        if job["status"] == "queued":   # never started: off the queue (work() skips it)
            job.update(status="stopped", finished=time.time())
            if job["kind"] == "batch":
                self._finish_batch(job)
            else:
                self._checkpoint_import(job)
        else:
            job["stopping"] = True
        return job

    def _progress(self, job, stop):
        def progress(stage, done, total):
            if stop.is_set() and stage != "done":   # a fetch that reports (bioRxiv's paced figures) ends here too
                raise llm.Stopped()
            job.update(stage=stage, done=done, total=total, said=time.time())
            if stage in ("ladder", "links", "translate", "done"):   # parsed: the reader can open it (in its own words)
                job["readable"] = True
            if job["kind"] == "generate" and stage not in ("queued", "fetch") and (store.pdir(job["pid"]) / "meta.json").exists():
                library.file_import(job["pid"], job.pop("folder", None))
                if not job.get("title"):   # a new paper's title, once it is parsed
                    try:
                        job["title"] = json.loads(store.read_text(store.pdir(job["pid"]) / "meta.json"))["title"]
                    except (OSError, ValueError, KeyError):
                        pass
                if job.get("attach") and not job.get("attached"):   # the reader's own copy of an online paper's PDF
                    job["attached"] = True
                    try:
                        if not (store.pdir(job["pid"]) / "source.pdf").exists():
                            pdf.keep(job["pid"], Path(job["attach"]).read_bytes())
                        Path(job["attach"]).unlink()
                    except OSError:
                        pass
        return progress

    def _log(self, job):
        """The job's last 40 lines. A line the same as the one before it but for its numbers (an address, a count) is
        that line again, counted: forty copies of one warning no longer push out what came before them (#113)."""
        def log(line):
            job["said"] = time.time()
            kept = job["log"]
            if kept and isinstance(line, str):
                m = AGAIN.search(kept[-1])
                was = kept[-1][:m.start()] if m else kept[-1]
                if NUMBERS.sub("#", was) == NUMBERS.sub("#", line):
                    job["log"] = kept[:-1] + [f"{line} (\u00d7{int(m.group(1)) + 1 if m else 2})"]
                    return
            job["log"] = (kept + [line])[-40:]
        return log

    def _end(self, job, e, stop):
        if job["pid"] and store.readable(job["pid"]):
            library.file_import(job["pid"], job.pop("folder", None))
            job["readable"] = True   # what failed was its levels: it reads as written (an arXiv page without its
            # metadata yet does not)
        if isinstance(e, (llm.Stopped, engine.Stopped)) or stop.is_set():
            job.update(status="stopped", stopping=False)
        else:
            job.update(status="error", error="no-model" if str(e).startswith("No model is available") else str(e))
            self._log(job)(traceback.format_exc()[-4000:])   # (enough to keep the calls that led there)
            print(f"job {job['id']} {job['pid']} {job['lang']} failed:\n" + "\n".join(job["log"][-12:]), flush=True)
        job["finished"] = time.time()
        if job["pid"]:
            invalidate_page(job["pid"], None)

    def work(self):
        while True:
            job = self.items[self.q.get()]
            if job["status"] == "stopped":
                continue
            job.update(status="running", started=time.time())
            stop = self.stops[job["id"]]
            if self._pdf_first(job):
                try:
                    self._arxiv_pdf(job)
                    continue
                except Exception:   # its PDF out of reach: its HTML, as for every reader
                    pass
            try:
                try:
                    spec = models.resolve(None)  # the model chosen in the settings, resolved once per job
                    job["model"] = spec["id"]
                except RuntimeError:   # none: the paper is still fetched and parsed, to be read as written
                    spec = None
                with self.document_locks[hash(job["pid"]) % len(self.document_locks)]:
                    if stop.is_set():
                        raise llm.Stopped()
                    pipeline.generate(job["pid"], job["lang"], spec, force=job["force"],
                                      progress=self._progress(job, stop), log=self._log(job), stop=stop,
                                      shown=lambda n: job.update(shown=n))
                job["status"] = "done"
            except Exception as e:  # shown in the app; the traceback stays in the job log
                if str(e) == "no-html" and not stop.is_set():
                    try:   # an arXiv paper without its HTML version, on arXiv or ar5iv: its PDF
                        self._arxiv_pdf(job)
                        continue
                    except Exception:   # arXiv's PDF out of reach too: the app's own sentence for no HTML
                        pass
                if str(e) == "web-pdf" and not stop.is_set():
                    try:
                        self._pdf_link(job)   # a link to a PDF: the file, as if it had been dropped on the landing
                        continue
                    except Exception as e2:
                        e = e2
                self._end(job, e, stop)
                continue
            finally:
                self._checkpoint_import(job)
            job["finished"] = time.time()
            invalidate_page(job["pid"], None)

    def _pdf_link(self, job, url=None):
        url = url or store.read_text(store.pdir(job["pid"]) / "url.txt").strip()
        data = fetch.urlread(urllib.request.Request(url, headers=fetch.UA), 90, pdf.LIMIT + 1)[0]
        if data[:5] != b"%PDF-" or len(data) > pdf.LIMIT:
            raise ValueError("not-pdf")
        shutil.rmtree(store.pdir(job["pid"]), ignore_errors=True)   # (only its address was there)
        pid = pdfdoc.pid_of(data)
        zotero.relink(job["pid"], pid)
        library.redirect_import(job["pid"], pid)
        library.file_import(pid, job.get("folder"))
        name = Path(urllib.parse.urlparse(url).path).name or "document.pdf"
        f = store.DATA / "uploads" / f"{pid}.pdf"
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_bytes(data)
        job["finished"] = time.time()
        if (store.pdir(pid) / "meta.json").exists():   # read before
            f.unlink()
            job.update(status="moved", next=self.submit(pid, job["lang"], False)["id"])
        elif engine.where():
            job.update(status="moved", next=self.convert(pid, f, name, job["lang"])["id"])
        elif nxt := self.read_pdf(pid, f, name, job["lang"]):
            job.update(status="moved", next=nxt["id"])
        else:
            self.wait_for_engine(pid, f, name, job["lang"])
            job.update(status="error", error="needs-engine", upload=pid)

    @staticmethod
    def _pdf_first(job):
        """A paper new to the library, for a reader who reads arXiv papers from their PDF first (Settings, arxiv_source)."""
        d = store.pdir(job["pid"])
        return (store.ARXIV_ID.fullmatch(job["pid"]) is not None and not (d / "meta.json").exists()
                and not (d / "source.html").exists() and models.load_settings().get("arxiv_source") == "pdf")

    def _arxiv_pdf(self, job):
        """An arXiv paper read here from its PDF: the reader's own copy, else arXiv's."""
        if job.get("attach"):
            self._fallback(job)
        else:
            self._pdf_link(job, f"https://arxiv.org/pdf/{fetch.arxiv_ref(job['pid'])}")

    def _fallback(self, job):
        file = Path(job["attach"])
        pid = file.stem
        zotero.relink(job["pid"], pid)
        library.redirect_import(job["pid"], pid)
        library.file_import(pid, job.get("folder"))
        job.update(finished=time.time())
        if engine.where():
            nxt = self.convert(pid, file, job.get("name") or file.name, job["lang"])
            job.update(status="moved", next=nxt["id"])
        elif nxt := self.read_pdf(pid, file, job.get("name") or file.name, job["lang"]):
            job.update(status="moved", next=nxt["id"])
        else:
            self.wait_for_engine(pid, file, job.get("name") or file.name, job["lang"])
            job.update(status="error", error="needs-engine", upload=pid)

    def work_engine(self):
        while True:
            job = self.items[self.eq.get()]
            if job["status"] == "stopped":
                continue
            job.update(status="running", started=time.time(), said=time.time())
            stop = self.stops[job["id"]]
            progress, log = self._progress(job, stop), self._log(job)
            try:
                if job["kind"] == "install":
                    engine.install(progress, log, stop)
                    waiting, self.pending = self.pending, {}
                    for pid, (file, name, lang) in waiting.items():
                        self.convert(pid, file, name, lang)
                else:
                    out = store.DATA / "uploads" / f"{job['pid']}-{job['tier']}"
                    try:
                        engine.convert(job["file"], out, job["tier"], progress, log, stop)
                    except Exception:   # a file the engine could not read: TextFold's own reader, if it has one
                        if stop.is_set() or not office.reads(engine.kind_of(job["file"])):
                            raise
                        log("the engine could not read this file: TextFold reads it itself")
                        office.convert(job["file"], out)
                    langs = self.superseded(job["pid"]) if job["replace"] else []
                    with self.document_locks[hash(job["pid"]) % len(self.document_locks)]:
                        if stop.is_set():
                            raise llm.Stopped()
                        pdfdoc.store_pdf(job["pid"], out, pdfdoc.read_output(out), job["name"], job["tier"], replace=job["replace"])
                    src = store.pdir(job["pid"]) / pdfdoc.kept_name(job["pid"], job["file"])   # the file itself, kept
                    if not src.exists():
                        src.write_bytes(Path(job["file"]).read_bytes())
                    shutil.rmtree(out, ignore_errors=True)
                    if Path(job["file"]).parent == store.DATA / "uploads":
                        Path(job["file"]).unlink(missing_ok=True)
                        Path(job["file"]).with_suffix(".json").unlink(missing_ok=True)
                    invalidate_page(job["pid"], None)
                    job["readable"] = True
                    job["next"] = self.submit(job["pid"], job["lang"] or None, False)["id"]   # its levels, in the other queue
                    base = store.text_lang(job["pid"])
                    for lang in langs:   # converted again: its other languages made again of the new text (its own first)
                        if lang not in (base, job["lang"] or base):
                            self.submit(job["pid"], lang, False)
                job.update(status="done", finished=time.time())
            except Exception as e:
                if job["kind"] == "convert":   # what the engine wrote before it failed
                    shutil.rmtree(store.DATA / "uploads" / f"{job['pid']}-{job['tier']}", ignore_errors=True)
                self._end(job, e, stop)
            finally:
                self._checkpoint_import(job)

    def recent_batches(self, limit=30):
        with self.submissions:
            return self.history.recent(limit)

    def _finish_batch(self, job):
        try:
            self.history.finish(job["id"], job["status"])
        except sqlite3.Error as error:
            self._log(job)(f"Could not save import status: {error}")

    def _current_child(self, child):
        while child:
            snapshot = child.copy()
            if snapshot.get("next") and snapshot["status"] in ("moved", "done"):
                child = self.items[snapshot["next"]]
            else:
                return snapshot

    def _track_import(self, batch, ref, child):
        # The successor can already have finished by the time its parent announces the handoff.
        child = self._current_child(child)
        self.history.entry(batch, ref, child["pid"], child["status"], child.get("error", ""), child.get("readable", False))
        if child["status"] in ("queued", "running"):
            self.batch_watch.setdefault(child["id"], []).append((batch, ref))

    def _checkpoint_import(self, child):
        with self.watch_lock:
            for batch, ref in self.batch_watch.pop(child["id"], ()):
                try:
                    self._track_import(batch, ref, child)
                except sqlite3.Error as error:
                    self._log(child)(f"Could not save import result: {error}")

    def batch_report(self, batch_id):
        job = self.items.get(batch_id)
        if not job or job["kind"] != "batch":
            return self.history.report(batch_id)
        rows = []
        for entry in job["entries"]:
            child = self._current_child(self.items.get(entry.get("job")))
            if child:
                rows.append({"ref": entry["ref"], "state": child["status"], "error": child.get("error"),
                             "readable": child.get("readable", False)})
            else:
                rows.append({"state": "error", **entry})
        return {"folder": job["folder"], "lang": job["lang"], "status": job["status"], "total": job["total"], "duplicates": job["duplicates"],
                "unmatched": job["unmatched"], "entries": rows}

    def list(self):
        now = time.time()

        def shown(j):   # how long the engine has been at it, and since it last wrote a line (#113: 0/0 for 14 minutes)
            if j.get("kind") == "batch":
                return {k: v for k, v in j.items() if k not in ("refs", "entries", "unmatched")}
            if j["status"] != "running" or j["kind"] not in ("convert", "install") or not j.get("started"):
                return j
            ran = {"ran": int(now - j["started"])}
            return {**j, **ran, **({"quiet": int(now - j.get("said", j["started"]))} if j["kind"] == "convert" else {})}
        return [shown(j) for j in list(self.items.values()) if j["status"] in ("queued", "running") or now - (j["finished"] or now) < 600]


NUMBERS = re.compile(r"0x[0-9a-fA-F]+|\d+")   # (what differs between two copies of one warning: an object's address)
AGAIN = re.compile(r" \(\u00d7(\d+)\)$")   # a line counted: "... (×41)"


def _named(headers):
    """A dropped file's name and the language to read it in, from the request's headers."""
    lang = headers.get("X-Lang")   # (none: the language it is written in)
    return Path(unquote(headers.get("X-Name") or "document.pdf")).name[:200] or "document.pdf", lang if lang in langs.LANGS else None


def take_file(jobs, data, headers):
    """A file from the landing, as (reply, status): a PDF (take_pdf), or another the engine reads (a Word, PowerPoint
    or Excel file, an e-book, a saved web page, a picture: engine.FILES). With the engine installed, it reads them all
    (most completely); without it, TextFold reads the ones it can itself, at once (office.py), and keeps the others
    (a picture, an old PowerPoint) until the engine is installed."""
    name, lang = _named(headers)
    ext = engine.kind_of(name)
    if data[:5] == b"%PDF-" or ext == "pdf":
        return take_pdf(jobs, data, headers)
    if not ext:
        return {"error": "not-supported"}, 400
    if ext in ("html", "htm") and b'id="paper-data"' in data:   # a page TextFold saved (Download, a link's file)
        try:
            return {"paper": received.add(data.decode("utf-8", "replace")), "via": "file"}, 200
        except received.NotShared:
            pass   # (a page of the web that names it: read as any saved page is)
    pid = pdfdoc.pid_of(data, ext)
    library.file_import(pid, headers.get("X-Folder"))
    f = store.DATA / "uploads" / f"{pid}.{ext}"
    f.parent.mkdir(parents=True, exist_ok=True)
    if (store.pdir(pid) / "meta.json").exists():   # this file, converted before
        return {"job": jobs.submit(pid, lang, False), "via": "file"}, 200
    if not f.exists():
        f.write_bytes(data)
    if engine.where():
        return {"job": jobs.convert(pid, f, name, lang), "via": "file"}, 200
    if office.reads(ext):
        try:
            office.save(pid, f, name)
        except ValueError:
            return {"error": "bad-file"}, 400
        finally:
            f.unlink(missing_ok=True)
        # read: it opens now, as a converted PDF does, while its levels are written (no model is needed to read it)
        return {"job": jobs.submit(pid, lang, False), "paper": pid, "via": "file"}, 200
    jobs.wait_for_engine(pid, f, name, lang)
    return {"needs": "engine", "upload": pid, "name": name, "engine": engine.status()}, 200


def take_pdf(jobs, data, headers):
    """A PDF from the landing, as (reply, status). The paper online when the page found one it names (an arXiv id, a
    DOI) and it can be read there: faster and truer than a conversion, and the file is kept as its original; not when
    the reader chose in Settings to read a PDF itself (pdf_online). Else the file through the PDF engine (TextFold's own
    reading without one); a scan without one waits for the reader to install it."""
    if data[:5] != b"%PDF-":
        return {"error": "not-pdf"}, 400
    name, lang = _named(headers)
    try:
        refs = [r for r in json.loads(unquote(headers.get("X-Refs") or "[]")) if isinstance(r, str)][:6]
    except ValueError:
        refs = []
    if models.load_settings().get("pdf_online") is False:
        refs = []
    pid = pdfdoc.pid_of(data)
    f = store.DATA / "uploads" / f"{pid}.pdf"
    f.parent.mkdir(parents=True, exist_ok=True)
    if not f.exists():
        f.write_bytes(data)
    if (store.pdir(pid) / "meta.json").exists():   # this file, converted before
        f.unlink()
        library.file_import(pid, headers.get("X-Folder"))
        return {"job": jobs.submit(pid, lang, False), "via": "pdf"}, 200
    for ref in refs:
        try:
            options = {"folder": headers["X-Folder"]} if headers.get("X-Folder") else {}
            job = jobs.submit(ref, lang, False, attach=str(f), **options)
        except Exception:   # not a paper online (ValueError), or its server out of reach
            continue
        job.setdefault("name", name)
        return {"job": job, "via": "online", "ref": ref}, 200
    library.file_import(pid, headers.get("X-Folder"))
    if engine.where():
        return {"job": jobs.convert(pid, f, name, lang), "via": "pdf"}, 200
    job = jobs.read_pdf(pid, f, name, lang)
    if job:   # read: it opens now, as a converted PDF does, while its levels are written
        return {"job": job, "paper": pid, "via": "pdf"}, 200
    jobs.wait_for_engine(pid, f, name, lang)
    return {"needs": "engine", "upload": pid, "name": name, "engine": engine.status()}, 200


PAGES = OrderedDict()  # pid -> (source and asset revision, compressed reader page)
PAGES_LOCK = threading.Lock()
PAGE_BUILD_LOCKS = [threading.Lock() for _ in range(16)]
PAGE_CACHE_BYTES = 32 * 1024 * 1024
RELAYOUT = threading.Lock()


def assembled(pid, only=None):
    """The paper as the reader needs it (store.assemble), under the name the reader gave it in the library, if any."""
    doc = store.assemble(pid, only)
    name = library.name_of(pid)
    if name:
        doc["meta"]["name"] = name
    gone = ids.load(pid)   # (a link to a paragraph or section no longer in the text opens where it went)
    if gone["units"] or gone["sections"]:
        doc["gone"] = gone
    return doc


def pdf_online(pid):
    """Where the paper's PDF can be had on its site (arXiv, PubMed Central, a preprint server); None for a PDF read
    from this computer, which is nowhere else."""
    return pdf.where(pid) if pdf.has_source(pid) and not pid.startswith("pdf-") else None


def mb(size):
    """Megabytes as the share dialog says them: a tenth, rounded up (10.03 MB is over 10, and says so)."""
    return math.ceil(size * 10 / 2**20) / 10


def pdf_size(pid):
    """The PDF the app keeps of the paper, for the share dialog: {mb, over (10 MB), open}; mb None when not fetched
    yet. None for a paper that has none."""
    if not pdf.has_source(pid):
        return None
    f = store.pdir(pid) / "source.pdf"
    size = f.stat().st_size if f.exists() else None
    return {"mb": mb(size) if size else None, "over": bool(size and size > share.MAX_PDF), "open": pdf_online(pid)}


def saved_page(pid, lang, kinds, current, with_pdf):
    """The paper as one file (Download, a link): its levels (in lang alone when current), the reader's notes of the kinds
    chosen (hl, note, ask), its PDF and PDF.js to show it when with_pdf; without it, where its site has it, for the
    reader's Original button. (html, the title it goes by)."""
    kinds = {k for k in kinds if k in ("hl", "note", "ask")}
    doc = assembled(pid, only=[lang] if current else None)
    chosen = [n for n in notes.read(pid)["notes"] if notes.kind(n) in kinds]
    saved = {"notes": chosen, "saved": uuid.uuid4().hex[:12], "lang": lang}
    f = pdf.path(pid) if with_pdf else None
    if f:   # the original beside it: the file, and PDF.js to show it
        saved["pdf"] = base64.b64encode(f.read_bytes()).decode()
        saved["pdfjs"] = {"lib": (build.VENDOR / "pdfjs" / "pdf.min.mjs").read_text(encoding="utf-8"),
                          "worker": (build.VENDOR / "pdfjs" / "pdf.worker.min.mjs").read_text(encoding="utf-8"),
                          # its decoders (a scanned page's pictures), by the names PDF.js asks for
                          "wasm": {w.name: base64.b64encode(w.read_bytes()).decode()
                                   for w in sorted((build.VENDOR / "pdfjs" / "wasm").glob("*.wasm"))}}
        if pid.startswith("pdf-"):   # a converted PDF: its paragraphs' places on the pages
            with RELAYOUT:
                try:
                    pdfdoc.relayout(pid)
                except Exception:
                    pass
            saved["pdfmap"] = pdfdoc.place(pid)
        elif (store.pdir(pid) / "pdfmap.json").exists():   # a converted PDF that came by a link: its places as they came
            saved["pdfmap"] = json.loads(store.read_text(store.pdir(pid) / "pdfmap.json"))
    elif pdf_online(pid):
        saved["pdfOpen"] = pdf_online(pid)
    return build.page(doc, app=False, saved=saved), doc["meta"].get("name") or doc["meta"]["title"]


def invalidate_page(pid, default=None):
    with PAGES_LOCK:
        PAGES.pop(pid, default)
    reader_cache.clear(pid)


def page_revision(pid):
    d = store.pdir(pid)
    reader_assets = ("template.html", "reader.js", "reader.css", "i18n.js", "collection-index.js", "app.js", "app.css", "tutorial.js", "webmcp.js")
    files = [d / name for name in ("source.html", "meta.json", ids.FILE, "history/source.md", "img/pdf-figures.json")]
    files.extend(sorted((d / "layers").glob("*.json")))
    files.extend(build.WEB / name for name in reader_assets)
    return reader_cache.code_version(), library.name_of(pid), tuple((f, store.file_revision(f)) for f in files)


def _memory_page(pid, revision):
    with PAGES_LOCK:
        hit = PAGES.get(pid)
        if hit and hit[0] == revision:
            PAGES.move_to_end(pid)
            return hit[1]


def reader_page_gzip(pid):
    if store._nonlocal():
        return reader_cache.encode(build.page(assembled(pid), app=True))
    revision = page_revision(pid)
    cached = _memory_page(pid, revision)
    if cached is not None:
        return cached
    # A hot tab never queues behind a different paper rendering in this lock stripe.
    with PAGE_BUILD_LOCKS[hash(pid) % len(PAGE_BUILD_LOCKS)]:
        revision = page_revision(pid)
        cached = _memory_page(pid, revision)
        if cached is not None:
            return cached
        data = reader_cache.get(pid, revision)
        if data is None:
            data = reader_cache.encode(build.page(assembled(pid), app=True))
            if page_revision(pid) != revision:
                return data  # A layer changed during rendering. The next open will use the new revision.
            reader_cache.put(pid, revision, data)
        with PAGES_LOCK:
            if len(data) <= PAGE_CACHE_BYTES:
                PAGES[pid] = (revision, data)
                PAGES.move_to_end(pid)
                used = sum(len(entry[1]) for entry in PAGES.values())
                while used > PAGE_CACHE_BYTES or len(PAGES) > 64:
                    _, (_, old) = PAGES.popitem(last=False)
                    used -= len(old)
        return data


def reader_page(pid):
    return gzip.decompress(reader_page_gzip(pid)).decode("utf-8")


def supports_gzip(header):
    wildcard = False
    for part in header.lower().split(","):
        encoding, _, parameter = part.strip().partition(";")
        if encoding.strip() not in ("gzip", "*"):
            continue
        try:
            accepted = not parameter or float(parameter.strip().removeprefix("q=")) > 0
        except ValueError:
            accepted = False
        if encoding.strip() == "gzip":
            return accepted
        wildcard = accepted
    return wildcard


def listed():
    """The papers for the list: those on disk, with when each came in and was last opened, and the citekey of each one
    read from a Zotero item that has one."""
    rows = library.stamp(store.papers())
    keys = zotero.citekeys()
    for p in rows:
        if keys.get(p["id"]):
            p["citekey"] = keys[p["id"]]
    return rows


def app_boot(jobs):
    """What the app around the reader starts with (app.js): the library, its folders, the jobs, the models."""
    # The agents on this computer are looked for as the server starts, in a second or two: the first page waits that
    # long for them, so it names the model in use rather than asking for one to be connected
    agents.wait_scanned(2)
    data = models_payload()
    return {"papers": listed(), "folders": library.folders(), "jobs": jobs.list(), "model": data["selectedName"] or "",
            "askName": data["askName"], "modelData": data,
            "bridge": data["bridge"], "langs": langs.natives()}


def landing_page(jobs):
    boot = app_boot(jobs)
    t = build.app_assets((build.WEB / "app.html").read_text(encoding="utf-8"))
    return t.replace("{{HEAD}}", build.fonts_head(build.APP_ASSETS)).replace("{{BOOT}}", json.dumps(boot, ensure_ascii=False).replace("</", "<\\/"))


def notes_page(jobs):
    """The notes page, in the app as the landing is: the sidebar beside it, the language at the top."""
    t = build.app_assets((build.WEB / "notes.html").read_text(encoding="utf-8"))
    boot = app_boot(jobs)
    return t.replace("{{HEAD}}", build.fonts_head(build.APP_ASSETS)).replace("{{BOOT}}", json.dumps(boot, ensure_ascii=False).replace("</", "<\\/"))


LOCAL_NAMES = ("localhost", "127.0.0.1", "[::1]")


def addressed_here(host):
    """Whether a request's Host header names this computer (any port): what a page on another site cannot make its
    browser send, even once its domain points at 127.0.0.1."""
    m = re.fullmatch(r"(\[[0-9a-f:.]+\]|[^:\[\]]+)(?::\d{1,5})?", (host or "").strip().lower())
    return bool(m) and m.group(1) in LOCAL_NAMES


def make_handler(jobs):
    downloads = bundles.Downloads()

    class Handler(BaseHTTPRequestHandler):
        def send(self, code, body, ctype="application/json; charset=utf-8", cache="no-store", headers=()):
            data = body if isinstance(body, bytes) else body.encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", cache)
            for key, value in headers:
                self.send_header(key, value)
            self.end_headers()
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass   # (the reader stopped waiting: a question stopped, a page left)

        def json(self, obj, code=200):
            self.send(code, json.dumps(obj, ensure_ascii=False))

        def send_zip(self, archive, name=None):
            length = archive.tell()
            archive.seek(0)
            self.send_response(200)
            self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Length", str(length))
            self.send_header("Cache-Control", "no-store")
            if name:
                fallback = name if name.isascii() else "TextFold-papers.textfold.zip"
                self.send_header("Content-Disposition", f"attachment; filename=\"{fallback}\"; filename*=UTF-8''{quote(name)}")
            self.end_headers()
            try:
                shutil.copyfileobj(archive, self.wfile, length=256 * 1024)
            except (BrokenPipeError, ConnectionResetError):
                pass

        def do_GET(self):
            if not addressed_here(self.headers.get("Host")):   # (DNS rebinding: the module's docstring)
                return self.json({"error": "misdirected"}, 421)
            u = urlparse(self.path)
            try:
                if u.path == "/":
                    return self.send(200, landing_page(jobs), "text/html; charset=utf-8")
                if u.path == "/notes":
                    return self.send(200, notes_page(jobs), "text/html; charset=utf-8")
                if u.path == "/api/notes":
                    return self.json(record.everything(listed()))
                if u.path == "/api/shares":   # the links made here that still open, of one text (?paper=) or all
                    pid = (parse_qs(u.query).get("paper") or [""])[0]
                    return self.json({"links": share.links(pid or None), "pdf": pdf_size(pid) if store.valid_id(pid) and (store.pdir(pid) / "meta.json").exists() else None})
                if u.path == "/api/bridge":
                    return self.json(bridges.bridge_status(fresh=True))
                if u.path == "/api/openrouter/minted":   # the app, waiting while the system browser authorises
                    return self.json({"minted": bool(bridges.minted())})
                if u.path == "/oauth/openrouter":   # OpenRouter sends the reader back here with a code
                    code = (parse_qs(u.query).get("code") or [""])[0]
                    desktop = bridges.for_desktop()
                    key, err, back = bridges.openrouter_finish(code)
                    back = back if back.startswith("/") else "/"
                    to = f"{back}#or-minted" if key else f"{back}#or-failed={quote(err or '')}"
                    if desktop:   # this tab is the system browser's: the app, waiting for the key, takes it from here
                        page = (f'<!doctype html><meta charset="utf-8"><title>TextFold</title><body style="font-family:system-ui;'
                                f'display:grid;place-items:center;height:100vh;margin:0;background:#FAF9F7;color:#1f1d1a">'
                                f'<div style="text-align:center;line-height:1.7"><h2>{"✓" if key else "✕"} OpenRouter</h2>'
                                f'<p style="color:#6b6558">{"回到 TextFold 即可，本页可以关闭。<br>Return to TextFold; this tab can be closed." if key else (err or "")}</p></div>')
                        return self.send(200, page, "text/html; charset=utf-8")
                    page = (f'<!doctype html><meta charset="utf-8"><title>TextFold</title><body style="font-family:system-ui;'
                            f'display:grid;place-items:center;height:100vh;margin:0;background:#FAF9F7;color:#1f1d1a">'
                            f'<div style="text-align:center"><h2>{"✓ OpenRouter" if key else "OpenRouter ✕"}</h2></div>'
                            f'<script>location.replace({json.dumps(to)})</script>')
                    return self.send(200, page, "text/html; charset=utf-8")
                m = re.fullmatch(r"/p/([\w.-]+)/img/([\w.-]+)", u.path)   # a paper's picture (a drawing stays inside its page)
                if m and store.valid_id(m.group(1)):
                    f = store.pdir(m.group(1)) / "img" / m.group(2)
                    kind = IMAGE_TYPES.get(f.suffix.lower())
                    if kind and f.is_file():
                        return self.send(200, f.read_bytes(), kind, cache="max-age=86400")
                    return self.json({"error": "no such picture"}, 404)
                m = re.fullmatch(r"/p/([\w.-]+)", u.path)
                if m and store.valid_id(m.group(1)):
                    if not store.has_text(m.group(1)):
                        self.send_response(302)
                        self.send_header("Location", "/")
                        self.end_headers()
                        return
                    pid = m.group(1)
                    compressed = supports_gzip(self.headers.get("Accept-Encoding", ""))
                    data = reader_page_gzip(pid)
                    headers = [("Vary", "Accept-Encoding")]
                    if compressed:
                        headers.append(("Content-Encoding", "gzip"))
                    else:
                        data = gzip.decompress(data)
                    self.send(200, data, "text/html; charset=utf-8", headers=headers)
                    try:
                        library.opened(pid)
                    except (OSError, ValueError):
                        pass  # The page is already sent; a read-only library can still be read.
                    return
                if u.path.startswith("/static/") and u.path[8:] in STATIC:
                    data, version = build.shared_asset(u.path[8:])
                    cache = "private, max-age=31536000, immutable" if parse_qs(u.query).get("v") == [version] else "no-store"
                    headers = [("Vary", "Accept-Encoding")]
                    if supports_gzip(self.headers.get("Accept-Encoding", "")):
                        data = build.compressed_asset(data)
                        headers.append(("Content-Encoding", "gzip"))
                    return self.send(200, data, STATIC[u.path[8:]] + "; charset=utf-8", cache=cache, headers=headers)
                if u.path.startswith("/static/vendor/"):
                    f = vendor_file(unquote(u.path[len("/static/vendor/"):]))
                    if f:
                        return self.send(200, f.read_bytes(), VENDOR_TYPES[f.suffix], cache="max-age=86400")
                if u.path.startswith("/static/news/"):
                    f = news_file(unquote(u.path[len("/static/news/"):]))
                    if f:
                        return self.send(200, f.read_bytes(), IMAGE_TYPES[f.suffix], cache="max-age=86400")
                if u.path == "/api/papers":
                    return self.json(listed())
                if u.path == "/api/folders":
                    return self.json(library.folders())
                if u.path == "/api/langs":
                    return self.json([{"code": code, "name": name} for code, name in langs.natives().items()])
                if u.path == "/api/import-identifiers":
                    return self.json(jobs.recent_batches())
                if m := re.fullmatch(r"/api/import-identifiers/([0-9a-f]{10})", u.path):
                    report = jobs.batch_report(m[1])
                    return self.json(report) if report else self.json({"error": "找不到这次导入记录。"}, 404)
                if u.path == "/api/jobs":
                    return self.json(jobs.list())
                if u.path == "/api/storage":
                    return self.json(store.storage_status())
                if u.path in ("/api/models", "/api/settings"):
                    return self.json(models_payload())
                m = re.fullmatch(r"/api/pdfmap/([\w.-]+)", u.path)   # a converted PDF's paragraphs on its pages
                if m and m.group(1).startswith("shared-") and store.valid_id(m.group(1)) and (store.pdir(m.group(1)) / "pdfmap.json").exists():
                    return self.send(200, (store.pdir(m.group(1)) / "pdfmap.json").read_bytes(), "application/json")   # (as it came)
                if m and m.group(1).startswith("pdf-") and store.valid_id(m.group(1)) and (store.pdir(m.group(1)) / "meta.json").exists():
                    with RELAYOUT:   # (converted before the layout was kept: found again once, in seconds)
                        try:
                            pdfdoc.relayout(m.group(1))
                        except Exception:
                            pass
                    return self.json(pdfdoc.place(m.group(1)))
                if u.path == "/api/engine":
                    return self.json({**engine.status(), "pending": sorted(jobs.pending)})
                if u.path.startswith("/api/zotero"):
                    q = {k: v[0] for k, v in parse_qs(u.query).items()}
                    try:
                        if u.path == "/api/zotero":
                            return self.json(zotero.status())
                        if u.path == "/api/zotero/collections":
                            return self.json(zotero.collections(q.get("lib", "")))
                        if u.path == "/api/zotero/items":
                            return self.json(zotero.items(q.get("lib", ""), q.get("collection", ""), q.get("q", "")[:200]))
                    except zotero.Off as e:   # Zotero closed, or its local API off: the app says which
                        return self.json({"error": str(e)}, 503)
                    except ValueError as e:
                        return self.json({"error": str(e)}, 400)
                m = re.fullmatch(r"/api/notes/([\w.-]+)", u.path)
                if m and store.valid_id(m.group(1)) and (store.pdir(m.group(1)) / "meta.json").exists():
                    return self.json(notes.read(m.group(1)))
                if u.path == "/api/record/templates":
                    return self.json(record.templates((parse_qs(u.query).get("ui") or ["en"])[0]))
                m = re.fullmatch(r"/api/record/([\w.-]+)/obsidian", u.path)
                if m and store.valid_id(m.group(1)) and (store.pdir(m.group(1)) / "meta.json").exists():
                    try:
                        name, text = record.obsidian_of(m.group(1))
                    except (LookupError, OSError):
                        return self.json({"error": "no such record"}, 404)
                    return self.json({"name": name, "text": text})
                if u.path == "/api/whatsnew":
                    return self.json(news.state())
                m = re.fullmatch(r"/api/text/([\w.-]+)", u.path)
                if m:
                    pid = m.group(1)
                    text = local.text_of(pid) if store.valid_id(pid) else None
                    if text is None:
                        return self.json({"error": "no text to edit"}, 404)
                    return self.json({"text": text, "original": local.original(pid)})
                m = re.fullmatch(r"/api/check/([\w.-]+)", u.path)   # (a page from the browser against its reading)
                if m:
                    got = adapt.stored(m.group(1))
                    return self.json(got) if got is not None else self.json({"error": "no page to check against"}, 404)
                m = re.fullmatch(r"/api/translation/([\w.-]+)", u.path)   # (a translation's sentences, to put right)
                if m:
                    q = parse_qs(u.query)
                    pid, lang, unit = m.group(1), (q.get("lang") or [""])[0], (q.get("unit") or [""])[0]
                    sents = [int(x) for x in (q.get("sents") or [""])[0].split(",") if x.strip().isdigit()]
                    if not store.valid_id(pid) or not (store.pdir(pid) / "meta.json").exists():
                        return self.json({"error": "no such paper"}, 404)
                    try:
                        return self.json(corrections.text_of(pid, lang, unit, sents, (q.get("section") or [""])[0]))
                    except ValueError as e:
                        return self.json({"error": str(e)}, 404)
                m = re.fullmatch(r"/api/doc/([\w.-]+)", u.path)   # (a document not folded yet: its local levels, said so)
                if m:
                    pid, lang = m.group(1), (parse_qs(u.query).get("lang") or [None])[0]   # (none: the text's own)
                    if not (store.valid_id(pid) and (store.pdir(pid) / "meta.json").exists() and (store.pdir(pid) / "source.html").exists()):
                        return self.json({"error": "no such paper"}, 404)
                    if lang is not None and lang not in langs.LANGS:
                        return self.json({"error": f"unknown language {lang}"}, 400)
                    return self.json(fold.document(pid, lang))
                m = re.fullmatch(r"/api/ids/([\w.-]+)", u.path)   # what paragraphs' and sections' ids name now (ids.py)
                if m:
                    pid, q = m.group(1), parse_qs(u.query)
                    if not (store.valid_id(pid) and (store.pdir(pid) / "meta.json").exists() and (store.pdir(pid) / "source.html").exists()):
                        return self.json({"error": "no such paper"}, 404)
                    asked = lambda k: [x for v in q.get(k, []) for x in v.split(",") if x][:1000]
                    return self.json(ids.lookup(pid, store.parsed(pid), asked("u"), asked("s")))
                if m := re.fullmatch(r"/api/share/download/([A-Za-z0-9_-]{32})", u.path):
                    item = downloads.take(m[1])
                    if not item:
                        return self.json({"error": "下载已过期，请重新打包。"}, 410)
                    archive, name = item
                    with archive:
                        return self.send_zip(archive, name)
                m = re.fullmatch(r"/api/share/([\w.-]+)", u.path)   # a paper packed for someone else: text, layers, pictures
                if m and store.valid_id(m.group(1)):
                    try:
                        with tempfile.TemporaryFile() as archive:
                            bundles.write_pack(archive, [m.group(1)])
                            return self.send_zip(archive)
                    except ValueError as e:
                        return self.json({"error": str(e)}, 404)
                m = re.fullmatch(r"/api/pdf/([\w.-]+)", u.path)
                if m and store.valid_id(m.group(1)) and (store.pdir(m.group(1)) / "meta.json").exists():
                    f = pdf.path(m.group(1)) if pdf.has_source(m.group(1)) else None
                    if not f:   # with where the reader may open it, to drop it on the pane
                        return self.json({"error": "no-pdf", "open": pdf.where(m.group(1)) if pdf.has_source(m.group(1)) else None}, 404)
                    return self.send(200, f.read_bytes(), "application/pdf", cache="max-age=86400")
                if u.path == "/favicon.ico":
                    return self.send(204, b"", "image/x-icon")
                self.json({"error": "not found"}, 404)
            except Exception as e:
                self.json({"error": str(e)}, 500)

        def chat_with_papers(self, size, origin):
            if origin and urlparse(origin).netloc.lower() != self.headers.get("Host", "").lower():
                return self.json({"error": "forbidden"}, 403)
            if self.headers.get_content_type() != "application/json":
                return self.json({"error": "需要 JSON 请求。"}, 415)
            if not 0 < size <= 300_000:
                return self.json({"error": "请求为空或过大。"}, 413)
            try:
                ids, question, history = paper_chat.validate(json.loads(self.rfile.read(size)))
            except paper_chat.ChatError as error:
                return self.json({"error": str(error)}, error.status)
            except ValueError:
                return self.json({"error": "请求格式无效。"}, 400)
            settings = models.load_settings()
            key = paper_chat.api_key(settings)
            if not key:
                return self.json({"error": "请在 TextFold 设置中添加官方 DeepSeek API，或设置 DEEPSEEK_API_KEY。"}, 503)
            if not paper_chat.SLOTS.acquire(blocking=False):
                return self.json({"error": "已有问答正在生成，请稍后重试。"}, 429)

            def emit(event):
                self.wfile.write((json.dumps(event, ensure_ascii=False) + "\n").encode())
                self.wfile.flush()

            try:
                try:
                    context, source_event = paper_chat.prepare(ids, question)
                except paper_chat.ChatError as error:
                    return self.json({"error": str(error)}, error.status)
                self.close_connection = True
                self.send_response(200)
                self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Connection", "close")
                self.end_headers()
                emit(source_event)
                events = paper_chat.stream(key, context, question, history)
                try:
                    for event in events:
                        emit(event)
                except paper_chat.ChatError as error:
                    emit({"type": "error", "error": str(error)})
                except (TimeoutError, ValueError, OSError) as error:
                    if isinstance(error, (BrokenPipeError, ConnectionResetError)):
                        raise
                    emit({"type": "error", "error": "DeepSeek 连接中断，可以重试。"})
                finally:
                    events.close()
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                paper_chat.SLOTS.release()

        def do_POST(self):
            if not addressed_here(self.headers.get("Host")):
                return self.json({"error": "misdirected"}, 421)
            u = urlparse(self.path)
            origin = self.headers.get("Origin")
            if origin and urlparse(origin).hostname not in ("localhost", "127.0.0.1"):
                return self.json({"error": "forbidden"}, 403)  # another site may not drive this server
            try:
                size = int(self.headers.get("Content-Length") or 0)
                if u.path == "/api/paper-chat":
                    return self.chat_with_papers(size, origin)
                m = re.fullmatch(r"/api/pdf/([\w.-]+)", u.path)
                if m:   # a paper's PDF, dropped on the reader's pane: the file's bytes, not JSON
                    if not (store.valid_id(m.group(1)) and (store.pdir(m.group(1)) / "meta.json").exists()):
                        return self.json({"error": "no such paper"}, 404)
                    if size > pdf.LIMIT:
                        return self.json({"error": "too-large"}, 413)
                    return self.json({"ok": True}) if pdf.keep(m.group(1), self.rfile.read(size)) else self.json({"error": "not-pdf"}, 400)
                if u.path in ("/api/files", "/api/pdfs"):   # a file dropped on the landing: its bytes (a PDF's X-Refs: what the page found in it)
                    if size > pdf.LIMIT:
                        return self.json({"error": "too-large"}, 413)
                    return self.json(*take_file(jobs, self.rfile.read(size), self.headers))
                if u.path == "/api/share/import":
                    if not 0 < size <= bundles.LIMIT:
                        return self.json({"error": "分享包为空或太大。"}, 413)
                    try:
                        with tempfile.TemporaryFile() as upload:
                            remaining = size
                            while remaining:
                                chunk = self.rfile.read(min(remaining, 256 * 1024))
                                if not chunk:
                                    raise ValueError("分享包上传不完整。")
                                upload.write(chunk)
                                remaining -= len(chunk)
                            papers = bundles.read_pack(upload, self.headers.get("X-Folder"))
                    except ValueError as e:
                        return self.json({"error": str(e)}, 400)
                    for pid in papers:
                        invalidate_page(pid, None)
                    return self.json({"papers": papers, **({"paper": papers[0]} if len(papers) == 1 else {})})
                if size > 12_000_000:   # a Markdown file is far smaller; this is a request gone wrong
                    return self.json({"error": "too-large"}, 413)
                body = json.loads(self.rfile.read(size) or b"{}")
                if u.path in ("/api/share/export", "/api/share/prepare"):
                    papers = body.get("papers") if isinstance(body, dict) else None
                    try:
                        if u.path == "/api/share/prepare":
                            token = downloads.prepare(papers)
                            return self.json({"download": "/api/share/download/" + token})
                        with tempfile.TemporaryFile() as archive:
                            bundles.write_pack(archive, papers)
                            return self.send_zip(archive)
                    except ValueError as e:
                        return self.json({"error": str(e)}, 400)
                s = models.load_settings()
                if u.path == "/api/storage":
                    try:
                        return self.json(store.schedule_storage(body.get("path"), bool(body.get("cancel")), body.get("mode", "copy")))
                    except (OSError, ValueError) as error:   # (why, in the reader's language: its code)
                        return self.json({"error": str(error), "code": getattr(error, "code", "")}, 400)

                if u.path == "/api/import-identifiers":
                    try:
                        text = body.get("text", "")
                        lang = body.get("lang") or None
                        if not isinstance(text, str) or (lang and lang not in langs.LANGS):
                            raise ValueError("无效的编号列表或阅读语言。")
                        job = jobs.batch_import(text, lang, body.get("folder"), body.get("name"))
                        return self.json({"id": job["id"], "folder": job["folder"]}, 202)
                    except ValueError as error:
                        return self.json({"error": str(error)}, 400)
                if u.path == "/api/generate":
                    lang = body.get("lang") or None   # (none: the language it is written in, its own levels)
                    if lang is not None and lang not in langs.LANGS:
                        return self.json({"error": f"unknown language {lang}"}, 400)
                    try:
                        ref = body.get("paper", "")
                        options = {"folder": body["folder"]} if body.get("folder") else {}
                        job = jobs.submit(ref, lang, body.get("force"), **options)
                    except ValueError as e:   # not a paper's reference, or (a DOI) none Europe PMC can read in full
                        return self.json({"error": str(e) if str(e) in ("no-fulltext", "no-article") else "bad-ref"}, 400)
                    return self.json(job)
                if u.path == "/api/zotero/library":
                    try:
                        zotero.choose(str(body.get("library") or ""))
                    except ValueError as e:
                        return self.json({"error": str(e)}, 400)
                    return self.json(zotero.status())
                if u.path == "/api/zotero/read":   # an item of the Zotero library: its paper online, or its file as a dropped one
                    lib, _, key = str(body.get("item") or "").rpartition("/")
                    lang = body.get("lang") if body.get("lang") in langs.LANGS else None
                    try:
                        got = zotero.read(lib, key, online=models.load_settings().get("pdf_online") is not False)
                        if "ref" in got:   # generated as a pasted link is (from the page, which asks for a model first)
                            pid = store.resolve(got["ref"])
                            zotero.link(lib, key, pid, got["title"], got["record"])
                            return self.json({"ref": pid, "title": got["title"]})
                    except zotero.Off as e:
                        return self.json({"error": str(e)}, 503)
                    except ValueError as e:   # no file and no paper online; not a library or item
                        return self.json({"error": str(e) if str(e) in ("no-file", "no-fulltext", "bad-library", "bad-item") else "bad-ref"}, 400)
                    named = {"X-Name": quote(got["name"]), "X-Lang": lang or "", "X-Folder": body.get("folder"), "X-Refs": quote(json.dumps(got["refs"]))}
                    reply, code = take_file(jobs, got["data"], named)
                    pid = reply.get("paper") or reply.get("upload") or (reply.get("job") or {}).get("pid")
                    if code == 200 and pid:
                        zotero.link(lib, key, pid, got["title"], got["record"])
                        zotero.apply(pid)   # (read at once, or read before: its record now; else once converted)
                    return self.json({**reply, "name": got["name"]}, code)
                if u.path == "/api/engine/install":   # (with a path: into that folder, chosen in Settings)
                    if body.get("path"):
                        if jobs._same(kind="install") or engine.where():
                            return self.json({"error": "busy"}, 409)
                        try:
                            engine.choose(body["path"])
                        except ValueError as error:   # (why, in the reader's language: its code)
                            return self.json({"error": str(error), "code": getattr(error, "code", "")}, 400)
                    return self.json(jobs.install_engine())
                if u.path == "/api/engine/remove":
                    if any(j["kind"] in ("install", "convert") and j["status"] in ("queued", "running") for j in jobs.items.values()):
                        return self.json({"error": "busy"}, 409)
                    return self.json(engine.uninstall())
                if u.path == "/api/convert":   # a stored PDF (or picture) converted again, at another tier (its levels follow)
                    pid, tier = str(body.get("paper") or ""), str(body.get("tier") or "accurate")
                    src = pdfdoc.source_of(pid) if pid.startswith(("pdf-", "doc-")) and store.valid_id(pid) else None
                    if not src or tier not in engine.TIERS or engine.tier_for(src, tier) != tier:
                        return self.json({"error": "no such PDF"}, 404)
                    if not engine.where():
                        return self.json({"error": "needs-engine"}, 409)
                    name = json.loads(store.read_text(store.pdir(pid) / "meta.json")).get("source", {}).get("name") or "document.pdf"
                    return self.json(jobs.convert(pid, src, name, body.get("lang") or None, tier, replace=True))
                if u.path == "/api/jobs/stop":
                    job = jobs.stop(body.get("id", ""))
                    return self.json(job) if job else self.json({"error": "no such job"}, 404)
                if u.path == "/api/whatsnew":   # the page told the reader of a release
                    news.told(str(body.get("seen") or __version__)[:40])
                    return self.json({"ok": True})
                if u.path == "/api/places":   # the edit history's places, shown on the page (app.js, review)
                    pid, spans = str(body.get("id") or ""), body.get("spans")
                    if not (isinstance(spans, list) and all(isinstance(x, list) and len(x) == 2 and all(isinstance(n, int) for n in x) for x in spans)):
                        return self.json({"error": "spans: [[from, to], ...]"}, 400)
                    try:
                        return self.json({"places": local.places(pid, spans)})   # (text_of: an id of no such document, none)
                    except LookupError:
                        return self.json({"error": "no text"}, 404)
                if u.path == "/api/import":
                    text, name = str(body.get("text") or ""), str(body.get("name") or "document.md")[:200]
                    if not text.strip():
                        return self.json({"error": "empty"}, 400)
                    if body.get("id"):   # an edited text in place of the one stored (a note folded again where it is written, a PDF's OCR put right)
                        pid = str(body["id"])
                        if any(j["pid"] == pid and j["status"] in ("queued", "running") for j in jobs.list()):
                            return self.json({"error": "busy"}, 409)
                        try:
                            title = local.replace_text(pid, text, name if body.get("name") else None)
                        except LookupError:
                            return self.json({"error": "no such document"}, 404)
                        except ValueError:
                            return self.json({"error": "not-markdown"}, 400)
                        invalidate_page(pid, None)
                        return self.json({"paper": pid, "title": title, "replaced": True,   # (its levels set aside: none yet)
                                          "pending": store.pending(pid, json.loads(store.read_text(store.pdir(pid) / "meta.json")), None)})
                    try:
                        pid = local.import_text(text, name)
                        library.file_import(pid, body.get("folder"))
                    except ValueError:
                        return self.json({"error": "not-markdown"}, 400)
                    return self.json({"paper": pid, "title": json.loads(store.read_text(store.pdir(pid) / "meta.json"))["title"]})
                if u.path == "/api/translation/parts":   # a translation as it is made: the parts the page has not got yet
                    pid, lang = str(body.get("id") or ""), str(body.get("lang") or "")
                    if not store.valid_id(pid) or not (store.pdir(pid) / "meta.json").exists() or not re.fullmatch(r"[\w-]{2,12}", lang):
                        return self.json({"error": "no such paper"}, 404)
                    tr = store.read(pid, f"tr-{lang}")
                    if tr is None:
                        return self.json({"units": {}, "chunks": {}, "title": None, "partial": True})
                    have_u, have_c = set(body.get("units") or []), set(body.get("chunks") or [])
                    return self.json({"units": {k: v for k, v in tr["units"].items() if k not in have_u},
                                      "chunks": {k: v for k, v in tr["chunks"].items() if k not in have_c},
                                      "title": tr.get("title"), "partial": bool(tr.get("partial")), "version": tr.get("version")})
                if u.path == "/api/translation":   # a translation put right where it is read
                    pid, lang = str(body.get("id") or ""), str(body.get("lang") or "")
                    if not store.valid_id(pid) or not (store.pdir(pid) / "meta.json").exists():
                        return self.json({"error": "no such paper"}, 404)
                    if any(j["pid"] == pid and j["status"] in ("queued", "running") for j in jobs.list()):
                        return self.json({"error": "busy"}, 409)
                    try:
                        got = corrections.save(pid, lang, str(body.get("text") or ""), bool(body.get("relevel")))
                    except corrections.Shape as e:
                        return self.json({"error": e.what, "line": e.line, "want": e.want, "got": e.got}, 400)
                    except ValueError as e:
                        return self.json({"error": str(e)}, 400)
                    invalidate_page(pid, None)
                    return self.json(got)
                if u.path in ("/api/export", "/api/share"):   # the paper as one file: saved by the reader, or shared by a link
                    pid, lang = str(body.get("paper") or ""), str(body.get("lang") or "")
                    if not store.valid_id(pid) or not (store.pdir(pid) / "meta.json").exists():
                        return self.json({"error": "no such paper"}, 404)
                    with_pdf, left = bool(body.get("pdf")) and pdf.has_source(pid), None
                    if u.path == "/api/share":   # a PDF over 10 MB stays out; the page says where its site has it
                        f = pdf.path(pid) if with_pdf else None
                        if f and f.stat().st_size > share.MAX_PDF:
                            with_pdf, left = False, {"mb": mb(f.stat().st_size), "open": pdf_online(pid)}
                    html, title = saved_page(pid, lang or store.text_lang(pid), body.get("kinds") or [], body.get("langs") == "current", with_pdf)
                    if u.path == "/api/export":
                        return self.send(200, html, "text/html; charset=utf-8")
                    name = re.sub(r'[\\/:*?"<>|\x00-\x1f]+', " ", str(body.get("name") or title)).strip()[:120] or pid
                    try:
                        made = share.create(pid, html, name, title)
                    except share.Refused as e:
                        return self.json({"error": e.what}, e.status)
                    return self.json({**made, "pdf_left_out": left} if left else made)
                if u.path == "/api/receive":   # a text shared by a link, into the library (received.py)
                    try:
                        pid, title = received.receive(str(body.get("link") or ""))
                    except share.Refused as e:
                        return self.json({"error": e.what}, e.status)
                    except received.NotShared:
                        return self.json({"error": "not-shared"}, 400)
                    return self.json({"paper": pid, "title": title})
                if u.path == "/api/share/revoke":
                    try:
                        return self.json(share.revoke(str(body.get("id") or "")))
                    except share.Refused as e:
                        return self.json({"error": e.what}, e.status)
                m = re.fullmatch(r"/api/pdf-figures/([\w.-]+)", u.path)   # the button under a drawing set out of place
                if m and store.valid_id(m.group(1)) and (store.pdir(m.group(1)) / "meta.json").exists():
                    if body.get("back"):
                        pdffigs.back(m.group(1))
                        invalidate_page(m.group(1), None)
                        return self.json({"cut": 0})
                    try:
                        n = pdffigs.from_pdf(m.group(1))
                    except LookupError:
                        return self.json({"error": "no-pdf"}, 502)
                    invalidate_page(m.group(1), None)
                    return self.json({"cut": n})
                m = re.fullmatch(r"/api/notes/([\w.-]+)", u.path)
                if m and store.valid_id(m.group(1)) and (store.pdir(m.group(1)) / "meta.json").exists():
                    try:
                        if body.get("op") == "delete":
                            return self.json(notes.delete(m.group(1), str(body.get("id", ""))))
                        return self.json(notes.put(m.group(1), body.get("note")))
                    except ValueError as e:
                        return self.json({"error": str(e)}, 400)
                if u.path == "/api/bridge/start":
                    try:
                        return self.json(bridges.bridge_start())
                    except RuntimeError as e:
                        return self.json({"error": str(e)}, 400)
                if u.path == "/api/openrouter/start":
                    callback = f"http://{self.headers.get('Host') or 'localhost:3017'}/oauth/openrouter"
                    return self.json({"url": bridges.openrouter_start(callback, str(body.get("back") or "/"), bool(body.get("desktop")))})
                if u.path == "/api/papers/delete":
                    many = isinstance(body.get("papers"), list)
                    pids = [str(p) for p in body["papers"]] if many else [str(body.get("paper", ""))]
                    there = [p for p in dict.fromkeys(pids) if store.valid_id(p) and (store.pdir(p) / "meta.json").exists()]
                    live = {j["pid"] for j in jobs.list() if j["status"] in ("queued", "running")}
                    if not many and not there:
                        return self.json({"error": "no such paper"}, 404)
                    if not many and there[0] in live:
                        return self.json({"error": "busy"}, 409)
                    deleted = [p for p in there if p not in live]
                    for pid in deleted:   # (its place in the library goes with it, for an Undo)
                        store.trash(pid, library.forget(pid))
                        invalidate_page(pid, None)
                    if not many:
                        return self.json(listed())
                    return self.json({"papers": listed(), "deleted": deleted, "busy": [p for p in there if p in live]})
                if u.path == "/api/papers/restore":
                    pids = body.get("papers") if isinstance(body.get("papers"), list) else []
                    restored = []
                    for pid in dict.fromkeys(str(p) for p in pids):
                        kept = store.untrash(pid)
                        if kept is not None:
                            library.remember(pid, kept)
                            restored.append(pid)
                    return self.json({"papers": listed(), "folders": library.folders(), "restored": restored})
                if u.path == "/api/papers/name":
                    pid = str(body.get("paper", ""))
                    if not store.valid_id(pid) or not (store.pdir(pid) / "meta.json").exists():
                        return self.json({"error": "no such paper"}, 404)
                    library.name(pid, body.get("name"))
                    return self.json(listed())
                if u.path == "/api/folders":
                    try:
                        return self.json(library.change(body))
                    except ValueError as e:
                        return self.json({"error": str(e)}, 400)
                if u.path == "/api/record/templates":
                    try:
                        record.save_template(str(body.get("op") or "put"), str(body.get("id") or ""), body.get("name"), body.get("prompt"))
                    except ValueError as e:
                        return self.json({"error": str(e)}, 400)
                    return self.json(record.templates(str(body.get("ui") or "en")))
                if u.path == "/api/record/raw":
                    try:
                        name, text = record.raw(body.get("items"), str(body.get("ui") or "en"))
                    except ValueError as e:
                        return self.json({"error": str(e)}, 400)
                    return self.json({"name": name, "text": text})
                if u.path == "/api/record":
                    kind, question, ui = body.get("kind") if body.get("kind") in ("ask", "template") else "digest", str(body.get("question") or ""), str(body.get("ui") or "en")
                    template = str(body.get("template") or "")
                    if kind == "template" and template == "recap":   # (the recap is the overview)
                        kind = "digest"
                    try:
                        title = record.planned(body.get("items"), ui, kind, question, template)
                    except (ValueError, LookupError) as e:
                        return self.json({"error": str(e)}, 400)
                    if kind in ("ask", "template"):
                        try:
                            models.ask_spec()
                        except RuntimeError:   # a question, and no model to answer it: said at once
                            return self.json({"error": "no-model"}, 503)
                    return self.json(jobs.record(body.get("items"), ui, kind, question, title, template))
                if u.path == "/api/ask/stop":
                    notes.stop(str(body.get("req") or "")[:40])
                    return self.json({"ok": True})
                if u.path == "/api/ask":
                    pid = str(body.get("paper", ""))
                    if not store.valid_id(pid) or not (store.pdir(pid) / "meta.json").exists():
                        return self.json({"error": "no such paper"}, 404)
                    try:
                        return self.json(notes.ask(pid, str(body.get("id", "")), str(body.get("question", "")).strip()[:2000],
                                                   models.ask_spec(tools=bool(body.get("tools"))), ui=str(body.get("ui") or ""),
                                                   req=str(body.get("req") or "")[:40] or None))
                    except notes.Stopped:
                        return self.json({"error": "stopped"}, 409)
                    except ValueError as e:
                        return self.json({"error": str(e)}, 400)
                    except Exception as e:  # the model failed: the note keeps its question, the reader can ask again
                        return self.json({"error": str(e)[:600]}, 502)
                if u.path == "/api/models/select" and body.get("task") == "ask":
                    s["ask_model"] = body.get("model") or None
                    s["ask_effort"] = body.get("effort") or None
                    models.save_settings(s)
                    return self.json(models_payload())
                if u.path == "/api/models/select":
                    s["model"] = body.get("model") or None
                    if "effort" in body and s["model"]:
                        if body["effort"]:
                            s["efforts"][s["model"]] = body["effort"]
                        else:
                            s["efforts"].pop(s["model"], None)
                    models.save_settings(s)
                    return self.json(models_payload())
                if u.path == "/api/models/refresh":
                    refresh_models()
                    return self.json(models_payload())
                if u.path == "/api/agents/scan":
                    try:
                        agents.scan()
                    finally:
                        agents.STATE["scanning"] = False
                    return self.json(models_payload())
                if u.path == "/api/agents/probe":
                    try:
                        return self.json(agents.probe_custom(body.get("command", ""), body.get("protocol")))
                    except Exception as e:
                        return self.json({"error": str(e)[:600]}, 400)
                if u.path == "/api/agents/save":
                    command, protocol = (body.get("command") or "").strip(), body.get("protocol")
                    if not command or protocol not in agents.PROTOCOLS:
                        return self.json({"error": "a custom agent needs a command and the agent it speaks as"}, 400)
                    name = (body.get("name") or "").strip() or command.split()[0].split("/")[-1].split("\\")[-1]
                    have = s.get("custom_agents") or []
                    key = body.get("key") if any(a.get("key") == body.get("key") for a in have) else None
                    if not key:   # (a new one: a key from its name, unlike any other's; it stays when it is edited)
                        base = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-") or "agent"
                        key, n = base, 2
                        while any(a.get("key") == key for a in have):
                            key, n = f"{base}-{n}", n + 1
                    seen, rows = set(), []
                    for m in body.get("models") or []:   # [{id, name?, efforts?}] or ids alone (written in by hand)
                        m = m if isinstance(m, dict) else {"id": m}
                        mid = str(m.get("id") or "").strip()
                        if mid and mid not in seen:
                            seen.add(mid)
                            rows.append({"id": mid, "name": str(m.get("name") or mid), "efforts": [str(e) for e in m.get("efforts") or []]})
                    row = {"key": key, "name": name, "command": command, "protocol": protocol, "models": rows[:providers.MAX_MODELS]}
                    s["custom_agents"] = [a for a in have if a.get("key") != key] + [row]
                    models.save_settings(s)
                    return self.json(models_payload())
                if u.path == "/api/agents/remove":
                    s["custom_agents"] = [a for a in s.get("custom_agents") or [] if a.get("key") != body.get("key")]
                    models.save_settings(s)
                    return self.json(models_payload())
                if u.path == "/api/providers/probe":
                    key = (bridges.minted() if body.get("minted") else None) or body.get("api_key") or \
                        next((p.get("api_key") for p in s["providers"] if p["key"] == body.get("key")), "")
                    preset = next((p for p in providers.PRESETS + [models.ANTHROPIC_PRESET] if p["id"] == body.get("preset")), None)
                    if preset and preset.get("fixed"):  # MiniMax and Anthropic have no /models a key can list
                        found = [{"id": i} for i in preset["fixed"]]
                    else:
                        try:
                            found = providers.probe(body.get("base", ""), key)
                        except Exception as e:
                            return self.json({"error": str(e)}, 400)
                    for rid in (preset or {}).get("recommend", []):  # recommended ids the probe left out
                        if rid not in {m["id"] for m in found}:
                            found.append({"id": rid, "recommended": True})
                    current = next((p.get("models") for p in s["providers"] if p["key"] == body.get("key")), None)
                    picked = providers.preselect(found, preset, [m["id"] for m in current] if current else None,
                                                 free_first=(preset or {}).get("id") == "openrouter")
                    return self.json({"models": found, "picked": picked, "recommend": (preset or {}).get("recommend", [])})
                if u.path == "/api/providers/save":
                    preset = body.get("preset") or "custom"
                    known = providers.PRESETS + [models.ANTHROPIC_PRESET]
                    name = (body.get("name") or "").strip() or next((p["name"] for p in known if p["id"] == preset), "") or \
                        providers.name_of((body.get("base") or "").strip())
                    key = body.get("key") or re.sub(r"[^a-z0-9]+", "-", f"{preset}-{name}".lower()).strip("-")
                    old = next((p for p in s["providers"] if p["key"] == key), {})
                    row = {"key": key, "preset": preset, "name": name, "base": (body.get("base") or "").strip().rstrip("/"),
                           "api_key": (bridges.take_minted() if body.get("minted") else None) or body.get("api_key") or old.get("api_key", ""),
                           "models": [{"id": i} for i in (body.get("models") or [])][:providers.MAX_MODELS]}
                    if preset == "anthropic":
                        row["protocol"] = "anthropic"
                    s["providers"] = ([p for p in s["providers"] if p["key"] != key] + [row])[-providers.MAX_PROVIDERS:]
                    models.save_settings(s)
                    return self.json(models_payload())
                if u.path == "/api/providers/remove":
                    s["providers"] = [p for p in s["providers"] if p["key"] != body.get("key")]
                    models.save_settings(s)
                    return self.json(models_payload())
                if u.path == "/api/settings":
                    if "lang" in body:   # the reader's language, which the page keeps itself: for other programs to read
                        if body["lang"] not in langs.LANGS:
                            return self.json({"error": f"unknown language {body['lang']}"}, 400)
                        s["lang"] = body["lang"]
                    if "use_thoughtdag_env" in body:
                        s["use_thoughtdag_env"] = bool(body["use_thoughtdag_env"])
                    if body.get("pdf_tier") in engine.TIERS:
                        s["pdf_tier"] = body["pdf_tier"]
                    if "pdf_online" in body:   # (off: a PDF is read from itself, not from the paper online it names: #89)
                        s["pdf_online"] = bool(body["pdf_online"])
                    if body.get("arxiv_source") in models.ARXIV_SOURCES:
                        s["arxiv_source"] = body["arxiv_source"]
                    models.save_settings(s)
                    return self.json(models_payload())
                if u.path == "/api/settings/test":
                    schema = {"type": "object", "properties": {"ok": {"type": "boolean"}}, "required": ["ok"]}
                    try:
                        spec = models.ask_spec() if body.get("task") == "ask" else models.resolve(body.get("model"))   # (questions: their model, reasoning as set)
                        t0 = time.time()
                        with tempfile.TemporaryDirectory() as tmp:
                            rec, _ = llm.call('Return JSON {"ok": true}.', schema, spec, Path(tmp), force=True, timeout=180)
                        return self.json({"ok": bool(rec["out"].get("ok")), "model": spec["id"], "seconds": round(time.time() - t0, 1)})
                    except Exception as e:
                        return self.json({"ok": False, "error": str(e)[:600]})
                self.json({"error": "not found"}, 404)
            except Exception as e:
                self.json({"error": str(e)}, 500)

        def log_message(self, *args):
            pass

    return Handler


def _quiet_children():
    """Windows: the app starts the server without a console, and every console program it starts in turn (an agent,
    MinerU, npx) would open a window of its own for as long as it runs. They start without one."""
    init = subprocess.Popen.__init__

    def quiet(self, *a, **kw):
        kw["creationflags"] = kw.get("creationflags", 0) | subprocess.CREATE_NO_WINDOW
        init(self, *a, **kw)
    subprocess.Popen.__init__ = quiet


def announce(port):
    """server.json in the data folder: where this server is, for the programs that work with it (an editor's plugin, a
    script), which could not tell the desktop app's free port from a server run by hand on 3017. Replaced whole, so a
    program reading it never sees half of it. A server ended outright (on Windows, the app's server.kill(), which sends
    no signal) leaves it behind: its url then answers nothing."""
    f = store.DATA / "server.json"
    f.parent.mkdir(parents=True, exist_ok=True)
    tmp = f.with_name(f"server.json.{os.getpid()}.tmp")
    tmp.write_text(json.dumps({"format": "textfold/server", "version": 1, "url": f"http://127.0.0.1:{port}", "port": port,
                               "pid": os.getpid(), "textfold": __version__,
                               "started": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}, indent=2), encoding="utf-8")
    os.replace(tmp, f)
    return f


def withdraw(f):
    """server.json removed when this server stops, if it is still this one's: a server started since on the same
    data folder has written its own, and that one stays."""
    try:
        if json.loads(f.read_text(encoding="utf-8")).get("pid") == os.getpid():
            f.unlink()
    except (OSError, ValueError):
        pass


def serve(port=3017):
    if os.name == "nt":
        _quiet_children()
    store.initialize_storage(log=lambda line: print(line, flush=True))   # (a library moved in Settings: copied now, once)
    jobs = Jobs()
    # look for the agents on this computer while the server comes up, and erase what was deleted 30 days ago
    threading.Thread(target=agents.scan, kwargs={"log": print}, daemon=True).start()
    threading.Thread(target=store.empty_trash, daemon=True).start()
    httpd = ThreadingHTTPServer(("127.0.0.1", port), make_handler(jobs))
    port = httpd.server_address[1]   # (the one given, or the free one the system chose for 0)

    def killed(signum, frame):
        # the desktop app's server.kill(): server.json goes, then the server, at once as before (stopping as ^C does
        # would wait for an API's calls under way, since Python's exit waits for a thread pool's work)
        withdraw(f)
        signal.signal(signum, signal.SIG_DFL)
        os.kill(os.getpid(), signum)
    f = announce(port)
    try:
        if threading.current_thread() is threading.main_thread():
            signal.signal(signal.SIGTERM, killed)
        print(f"TextFold on http://localhost:{port}")
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        withdraw(f)
        for stop in list(jobs.stops.values()):   # (^C: the agents' calls under way end too, and Python's exit need not wait for them)
            stop.set()
