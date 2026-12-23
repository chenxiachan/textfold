"""Portable paper archives. Version 1 stores one paper at the root; version 2
keeps one directory per paper and lists their IDs in share.json."""
import io
import json
import ntpath
import secrets
import shutil
import tempfile
import threading
import time
import zipfile
from pathlib import Path, PureWindowsPath

from . import library, store

FORMAT = "textfold/share"
VERSION = 2
LIMIT = 4_000_000_000
KEEP = ("meta.json", "source.html", "notes.json")
TREES = ("layers", "img")
_import_lock = threading.Lock()
_reserved = getattr(ntpath, "isreserved", lambda name: PureWindowsPath(name).is_reserved())


def _paper_ids(pids):
    if not isinstance(pids, list) or not pids or not all(isinstance(p, str) and store.valid_id(p) for p in pids):
        raise ValueError("请选择有效的论文。")
    return list(dict.fromkeys(pids))


_COMPRESSED_IMAGES = {".png", ".jpg", ".jpeg", ".gif", ".webp", ".avif", ".svgz"}


def write_pack(output, pids):
    pids = _paper_ids(pids)
    single = len(pids) == 1
    manifest = {"format": FORMAT, "packed": time.strftime("%Y-%m-%dT%H:%M:%S")}
    manifest.update({"version": 1, "paper": pids[0]} if single else {"version": VERSION, "papers": pids})
    expanded = 0
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
        z.writestr("share.json", json.dumps(manifest))
        for pid in pids:
            directory = store.pdir(pid)
            if not store.readable(pid) or directory.is_symlink():
                raise ValueError(f"无法打包论文 {pid}：缺少原文或元数据。")
            prefix = "" if single else f"papers/{pid}/"
            files = [directory / name for name in KEEP]
            for tree in TREES:
                if not (directory / tree).is_symlink():
                    files.extend(sorted((directory / tree).glob("*")))
            for file in files:
                if file.is_file() and not file.is_symlink():
                    expanded += file.stat().st_size
                    if expanded > LIMIT:
                        raise ValueError("分享包太大，请分批打包。")
                    method = zipfile.ZIP_STORED if file.suffix.lower() in _COMPRESSED_IMAGES else zipfile.ZIP_DEFLATED
                    z.write(file, prefix + file.relative_to(directory).as_posix(), compress_type=method)
                elif file.name in ("meta.json", "source.html") and file.parent == directory:
                    raise ValueError(f"无法打包论文 {pid}：缺少原文或元数据。")
    if output.tell() > LIMIT:
        raise ValueError("分享包太大，请分批打包。")
    return (pids[0] if single else f"TextFold-{len(pids)}篇论文") + ".textfold.zip"


class Downloads:
    """Hold anonymous temporary files briefly between preparation and native download."""
    def __init__(self):
        self._pending = {}
        self._lock = threading.Lock()
        self._slots = threading.BoundedSemaphore(4)

    def prepare(self, papers):
        if not self._slots.acquire(blocking=False):
            raise ValueError("正在准备多个分享包，请稍后再试。")
        archive = None
        try:
            archive = tempfile.TemporaryFile()
            name = write_pack(archive, papers)
            token = secrets.token_urlsafe(24)
            timer = threading.Timer(120, self._expire, args=(token,))
            timer.daemon = True
            with self._lock:
                self._pending[token] = (archive, name, timer)
                try:
                    timer.start()
                except RuntimeError:
                    del self._pending[token]
                    raise
            return token
        except BaseException:
            if archive is not None:
                archive.close()
            self._slots.release()
            raise

    def take(self, token):
        with self._lock:
            item = self._pending.pop(token, None)
        if item:
            archive, name, timer = item
            timer.cancel()
            self._slots.release()
            return archive, name

    def _expire(self, token):
        item = self.take(token)
        if item:
            item[0].close()


def pack(pid):
    buf = io.BytesIO()
    write_pack(buf, [pid])
    return buf.getvalue()


def _manifest(z):
    if z.getinfo("share.json").file_size > 12_000_000:
        raise ValueError("分享包清单太大。")
    meta = json.loads(z.read("share.json"))
    if not isinstance(meta, dict) or meta.get("format") != FORMAT:
        raise ValueError("不是 TextFold 的分享包。")
    version = meta.get("version", 1)
    if version == 1:
        # Old archives may carry a foreign ID; the receiving library assigns a local one.
        return {"": str(meta.get("paper") or "")}
    if version != VERSION:
        raise ValueError("这个分享包版本需要更新的 TextFold。")
    ids = _paper_ids(meta.get("papers"))
    if len(ids) != len(meta["papers"]):
        raise ValueError("分享包清单包含重复编号。")
    return {pid: pid for pid in ids}


def _stage(z, temp, single):
    papers = _manifest(z)
    if single and len(papers) != 1:
        raise ValueError("请选择单篇论文分享包。")
    stages = {key: temp / str(i) for i, key in enumerate(papers)}
    seen = set()
    total = 0
    for info in z.infolist():
        name = info.filename
        if name in seen:
            raise ValueError("分享包内有重复文件。")
        seen.add(name)
        if name == "share.json" or info.is_dir():
            continue
        parts = name.split("/")
        key = ""
        if "" not in stages:
            if len(parts) < 3 or parts[0] != "papers" or parts[1] not in stages:
                continue
            key, parts = parts[1], parts[2:]
        if not ((len(parts) == 1 and parts[0] in KEEP) or (len(parts) > 1 and parts[0] in TREES)):
            continue
        if any(part in ("", ".", "..") or "\\" in part or ":" in part or part.endswith((" ", "."))
               or _reserved(part) for part in parts):
            raise ValueError("分享包内的文件名无效。")
        total += info.file_size
        if total > LIMIT:
            raise ValueError("分享包解压后太大。")
        target = stages[key].joinpath(*parts)
        target.parent.mkdir(parents=True, exist_ok=True)
        with z.open(info) as source, target.open("xb") as dest:
            shutil.copyfileobj(source, dest, length=256 * 1024)
    prepared = []
    for key, original in papers.items():
        stage = stages[key]
        if not all((stage / name).is_file() for name in ("meta.json", "source.html")):
            raise ValueError(f"分享包里的论文 {original} 缺少原文或元数据。")
        meta = json.loads(store.read_text(stage / "meta.json"))
        if not isinstance(meta, dict) or not isinstance(meta.get("title"), str):
            raise ValueError(f"论文 {original} 的元数据无效。")
        prepared.append((original, stage, meta))
    return prepared


def read_pack(source, folder=None, *, single=False):
    """Validate and stage every paper before publishing any of them."""
    root = store.library_root() / "papers"
    root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".share-", dir=root) as tmp:
        try:
            with zipfile.ZipFile(source) as z:
                prepared = _stage(z, Path(tmp), single)
        except (zipfile.BadZipFile, KeyError, UnicodeError, json.JSONDecodeError, RuntimeError, EOFError,
                FileExistsError, NotADirectoryError, IsADirectoryError) as error:
            raise ValueError("分享包已损坏，或不是有效的 TextFold 分享包。") from error
        with _import_lock:
            imported = []
            try:
                for original, stage, meta in prepared:
                    pid = original
                    while not store.valid_id(pid) or store.pdir(pid).exists():
                        pid = "pdf-" + secrets.token_hex(8)
                    if meta.get("id") != pid:
                        meta["id"] = pid
                        (stage / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=1), encoding="utf-8")
                    if pid != original and (stage / "notes.json").is_file():
                        notes_file = stage / "notes.json"
                        notes = json.loads(store.read_text(notes_file))
                        if isinstance(notes, dict) and isinstance(notes.get("paper"), dict):
                            notes["paper"]["id"] = pid
                            notes_file.write_text(json.dumps(notes, ensure_ascii=False), encoding="utf-8")
                    stage.rename(store.pdir(pid))
                    imported.append(pid)
                if folder:
                    library.change({"op": "move", "folder": folder, "papers": imported})
            except Exception:
                for pid in imported:
                    store.pdir(pid).rename(Path(tmp) / pid)
                raise
            return imported


def unpack(data):
    """Compatibility entry point for callers that expect a single paper ID."""
    if len(data) > LIMIT:
        raise ValueError("分享包太大。")
    return read_pack(io.BytesIO(data), single=True)[0]
