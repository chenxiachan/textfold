"""The reader's own order in the library, as the sidebar shows it: folders, the names they gave documents, and when
each document came in and when it was last opened. Kept in library.json in the data folder, beside papers/, so that the
app and `textfold serve` show the same and a copy of the library carries it.

Folders: inside one another as deep as the reader makes them (a folder's parent; none: at the top), a document in one
at most (dragged into another, it moves). A document in no folder stays under its kind, or under when it came in or was
opened. Deleting a folder moves what is in it, documents and folders, up into its parent.

A name: what the reader calls a document in the library (a PDF whose title came out wrong, a file named by its
date), shown instead of its title; the title stays the document's own, and the name goes when it is cleared.

When a document came in is noted the first time the list shows it, from the oldest file in its folder (so one read
before this was kept is dated as well); when it was opened, each time the reader shows it.

    {"folders": [{"id": "f-3a9c01d2", "name": "Thesis"}, {"id": "f-77b0e415", "name": "Chapter 2", "parent": "f-3a9c01d2"}],
     "of": {"2512.24601": "f-77b0e415"}, "names": {"pdf-0123456789abcdef": "Smith 2024 review"},
     "added": {"2512.24601": 1791000000.0}, "opened": {"2512.24601": 1792000000.0}}
"""
import json
import re
import secrets
import threading
import time

from . import store

_lock = threading.RLock()
_snapshot_key = None
_snapshot_data = None


def path():
    return store.library_root() / "library.json"


def _times(d, key):
    v = d.get(key) if isinstance(d.get(key), dict) else {}
    return {p: float(t) for p, t in v.items() if store.valid_id(p) and isinstance(t, (int, float))}


def _normalise(d):
    if not isinstance(d, dict):
        d = {}
    folders = [{"id": f["id"], "name": f["name"], **({"parent": f["parent"]} if isinstance(f.get("parent"), str) else {})}
               for f in d.get("folders") or []
               if isinstance(f, dict) and isinstance(f.get("id"), str) and isinstance(f.get("name"), str)]
    ids = {f["id"] for f in folders}
    by = {f["id"]: f for f in folders}
    for f in folders:   # a parent that is gone, or a folder under itself (a loop, edited by hand): at the top
        seen, p = {f["id"]}, f.get("parent")
        while p in by and p not in seen:
            seen.add(p)
            p = by[p].get("parent")
        if f.get("parent") not in ids or p in seen:
            f.pop("parent", None)
    of = d.get("of") if isinstance(d.get("of"), dict) else {}
    names = d.get("names") if isinstance(d.get("names"), dict) else {}
    return {"folders": folders, "of": {p: f for p, f in of.items() if f in ids and store.valid_id(p)},
            "names": {p: n for p, n in names.items() if store.valid_id(p) and isinstance(n, str) and n.strip()},
            "added": _times(d, "added"), "opened": _times(d, "opened")}


def _revision(f):
    st = f.stat()
    return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns


def _snapshot():
    """Borrow the current library data under _lock. Published snapshots are never mutated."""
    global _snapshot_key, _snapshot_data
    f = path()
    try:
        revision = _revision(f)
        if (f, revision) == _snapshot_key:
            return _snapshot_data
        data = _normalise(json.loads(store.read_text(f)))
    except (OSError, ValueError):
        return _normalise({})
    _snapshot_key, _snapshot_data = (f, revision), data
    return data


def _copy_snapshot(data):
    return {**{k: data[k].copy() for k in ("of", "names", "added", "opened")},
            "folders": [f.copy() for f in data["folders"]]}


def load():
    with _lock:
        return _copy_snapshot(_snapshot())


def _save(d):
    global _snapshot_key, _snapshot_data
    f = path()
    f.parent.mkdir(parents=True, exist_ok=True)
    tmp = f.with_name(f".{f.name}.{secrets.token_hex(8)}.tmp")
    try:
        tmp.write_text(json.dumps(d, ensure_ascii=False, indent=1), encoding="utf-8")
        # Use the revision of our own write, even if a sync replaces the destination immediately afterward.
        written = _revision(tmp)
        tmp.replace(f)
    finally:
        tmp.unlink(missing_ok=True)
    # Rename can change ctime. Bind the new key only if the path still points to the file we published.
    try:
        revision = _revision(f)
    except FileNotFoundError:
        return
    if revision[:-1] == written[:-1]:
        _snapshot_key, _snapshot_data = (f, revision), _copy_snapshot(d)


def folders():
    """The folders, in the order they were made, and which folder each document is in (none: not listed)."""
    with _lock:
        d = _snapshot()
        return {"folders": [f.copy() for f in d["folders"]], "of": d["of"].copy()}


def _name(s):
    s = re.sub(r"\s+", " ", str(s or "")).strip()[:80]
    if not s:
        raise ValueError("a folder needs a name")
    return s


def _under(d, fid):
    """The folders inside folder fid, however deep, fid among them."""
    out, more = {fid}, True
    while more:
        more = False
        for f in d["folders"]:
            if f.get("parent") in out and f["id"] not in out:
                out.add(f["id"])
                more = True
    return out


def change(body):
    """One change to the folders, the folders after it: {op: "new", name, parent?: id (inside it), papers?: [ids] moved
    into it} · {op: "rename", id, name} · {op: "delete", id} (what is in it moves up into its parent) · {op: "nest", id,
    parent: id or null (to the top)} · {op: "move", papers: [ids], folder: id or null (out of any)}.
    ValueError for one that cannot be made."""
    op = body.get("op")
    with _lock:
        d = load()
        ids = {f["id"] for f in d["folders"]}
        if op == "new":
            parent = body.get("parent") or None
            if parent is not None and parent not in ids:
                raise ValueError("no such folder")
            f = {"id": f"f-{secrets.token_hex(4)}", "name": _name(body.get("name")), **({"parent": parent} if parent else {})}
            pids = _papers(body.get("papers", []))
            d["folders"].append(f)
            d["of"].update(dict.fromkeys(pids, f["id"]))
        elif op in ("rename", "delete", "nest"):
            f = next((f for f in d["folders"] if f["id"] == body.get("id")), None)
            if f is None:
                raise ValueError("no such folder")
            if op == "rename":
                f["name"] = _name(body.get("name"))
            elif op == "nest":
                to = body.get("parent") or None
                if to is not None and to not in ids:
                    raise ValueError("no such folder")
                if to in _under(d, f["id"]):
                    raise ValueError("a folder cannot go inside itself")
                if to:
                    f["parent"] = to
                else:
                    f.pop("parent", None)
            else:
                up = f.get("parent")
                d["folders"].remove(f)
                for g in d["folders"]:
                    if g.get("parent") == f["id"]:
                        if up:
                            g["parent"] = up
                        else:
                            g.pop("parent", None)
                d["of"] = {p: (up if x == f["id"] else x) for p, x in d["of"].items() if x != f["id"] or up}
        elif op == "move":
            to = body.get("folder") or None
            if to is not None and to not in ids:
                raise ValueError("no such folder")
            for p in _papers(body.get("papers")):
                if to:
                    d["of"][p] = to
                else:
                    d["of"].pop(p, None)
        else:
            raise ValueError("op: new, rename, delete, nest or move")
        _save(d)
        return {"folders": d["folders"], "of": d["of"]}


def file_import(pid, folder):
    """New imports inherit their destination. A duplicate keeps its existing collection."""
    if not folder or not store.valid_id(pid):
        return
    with _lock:
        d = load()
        if pid not in d["of"] and any(f["id"] == folder for f in d["folders"]):
            d["of"][pid] = folder
            _save(d)


def redirect_import(old, new):
    """Carry an online reference's collection over to the local PDF that replaced it."""
    with _lock:
        d = load()
        folder = d["of"].pop(old, None)
        if folder:
            d["of"].setdefault(new, folder)
            _save(d)


def name(pid, value):
    """What the reader calls a document in the library: a name ("" or None: its own title again). The names after it."""
    if not store.valid_id(pid):
        raise ValueError("no such document")
    with _lock:
        d = load()
        v = re.sub(r"\s+", " ", str(value or "")).strip()[:200]
        if v:
            d["names"][pid] = v
        else:
            d["names"].pop(pid, None)
        _save(d)
        return d["names"]


def name_of(pid):
    with _lock:
        return _snapshot()["names"].get(pid)


def _papers(pids):
    if not isinstance(pids, list) or not all(isinstance(p, str) and store.valid_id(p) for p in pids):
        raise ValueError("papers: a list of document ids")
    return pids


def _came_in(pid):
    """When a document came in, from its folder: its oldest file, or the folder itself when that is older."""
    d = store.pdir(pid)
    st = d.stat()
    times = [f.stat().st_mtime for f in d.rglob("*") if f.is_file()]
    return min(times + [getattr(st, "st_birthtime", st.st_mtime)])


def stamp(papers):
    """The documents of the list (store.papers), each with when it came in ("added") and when it was last opened
    ("opened", or None), and the name the reader gave it, if any; one listed for the first time is dated here and kept."""
    with _lock:
        d = _snapshot()
        new = {p["id"]: _came_in(p["id"]) for p in papers if p["id"] not in d["added"]}
        if new:
            d = {**d, "added": {**d["added"], **new}}
            _save(d)
    return [{**p, "added": d["added"][p["id"]], "opened": d["opened"].get(p["id"]),
             **({"name": d["names"][p["id"]]} if p["id"] in d["names"] else {})} for p in papers]


def opened(pid):
    """The reader shows a document: when."""
    if not store.valid_id(pid):
        return
    with _lock:
        d = _snapshot()
        _save({**d, "opened": {**d["opened"], pid: time.time()}})


def forget(pid):
    """A document deleted from the library: out of its folder, its dates and name gone (read again, it comes in anew).
    What it had, to remember it by: {"of": folder, "names": name, "added": time, "opened": time}, those it had."""
    with _lock:
        d = load()
        gone = {k: d[k].pop(pid) for k in ("of", "names", "added", "opened") if pid in d[k]}
        if gone:
            _save(d)
        return gone


def remember(pid, kept):
    """A deleted document back (its Undo): in its folder if that is still there, with its name and dates."""
    if not store.valid_id(pid) or not isinstance(kept, dict):
        return
    with _lock:
        d = load()
        ids = {f["id"] for f in d["folders"]}
        for k, ok in (("of", lambda v: v in ids), ("names", lambda v: isinstance(v, str) and v.strip()),
                      ("added", lambda v: isinstance(v, (int, float))), ("opened", lambda v: isinstance(v, (int, float)))):
            if k in kept and ok(kept[k]):
                d[k][pid] = kept[k]
        _save(d)
