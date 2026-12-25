"""Disposable rendered reader pages, compressed and carried across server restarts."""
import gzip
import hashlib
import os
import sys
import tempfile
import threading
from functools import lru_cache
from pathlib import Path

from bs4 import __version__ as bs4_version
from lxml.etree import LXML_VERSION

from . import store

DISK_BYTES = 144 * 1024 * 1024
DISK_PAGES = 128
_lock = threading.Lock()


@lru_cache(maxsize=1)
def code_version():
    # Local builds can have different rendering code while carrying the same version number.
    digest = hashlib.sha256(repr((sys.version_info[:3], bs4_version, LXML_VERSION)).encode())
    for unit in sorted(Path(__file__).parent.glob("*.py")):
        digest.update(unit.name.encode())
        digest.update(unit.read_bytes())
    return digest.hexdigest()


def _file(pid, revision):
    key = hashlib.sha256(repr(revision).encode("utf-8")).hexdigest()
    return store.DATA / ".reader-cache" / f"{pid}.{key}.html.gz"


def get(pid, revision):
    if not store.valid_id(pid):
        return None
    try:
        data = _file(pid, revision).read_bytes()
    except OSError:
        return None
    return data if data.startswith(b"\x1f\x8b\x08") else None


def _prune(current, pid):
    entries = []
    for file in current.parent.glob("*.html.gz"):
        if file != current and file.name.startswith(pid + ".") and len(file.name) == len(current.name):
            file.unlink(missing_ok=True)
            continue
        try:
            stat = file.stat()
        except FileNotFoundError:
            continue
        entries.append((file == current, stat.st_mtime_ns, stat.st_size, file))
    used = 0
    for rank, (_, _, size, file) in enumerate(sorted(entries, reverse=True), 1):
        used += size
        if rank > DISK_PAGES or used > DISK_BYTES:
            file.unlink(missing_ok=True)


def put(pid, revision, compressed):
    if not store.valid_id(pid) or len(compressed) > DISK_BYTES:
        return
    file = _file(pid, revision)
    try:
        with _lock:
            file.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            with tempfile.NamedTemporaryFile(dir=file.parent, prefix=".write-", delete=False) as handle:
                temp = Path(handle.name)
                try:
                    handle.write(compressed)
                    handle.close()
                    os.replace(temp, file)
                finally:
                    temp.unlink(missing_ok=True)
            _prune(file, pid)
    except OSError:
        pass  # A full or read-only disk should not stop a paper from opening.


def clear(pid):
    if not store.valid_id(pid):
        return
    try:
        with _lock:
            for file in (store.DATA / ".reader-cache").glob(f"{pid}.*.html.gz"):
                # A document id can itself be a dotted prefix of another.
                suffix = file.name[len(pid) + 1:].split(".")
                if len(suffix) == 3 and len(suffix[0]) == 64:
                    file.unlink(missing_ok=True)
    except OSError:
        pass


def encode(page):
    return gzip.compress(page.encode("utf-8"), compresslevel=2, mtime=0)
