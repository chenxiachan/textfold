"""Durable results for the last thirty identifier imports on this device."""
import contextlib
import json
import sqlite3

from . import store


class ImportHistory:
    def __init__(self, runtime):
        self.path = runtime / "import-history.sqlite3"

    @contextlib.contextmanager
    def connect(self):
        with contextlib.closing(sqlite3.connect(self.path)) as db, db:
            db.row_factory = sqlite3.Row
            yield db

    def start(self, job):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with self.connect() as db:
            db.execute("PRAGMA foreign_keys = ON")
            db.execute("""CREATE TABLE IF NOT EXISTS batches (
                id TEXT PRIMARY KEY, title TEXT, created REAL, total INTEGER, folder TEXT, lang TEXT,
                duplicates INTEGER, unmatched TEXT, status TEXT)""")
            db.execute("""CREATE TABLE IF NOT EXISTS entries (
                batch TEXT REFERENCES batches(id) ON DELETE CASCADE, ref TEXT, pid TEXT,
                state TEXT, error TEXT, readable INTEGER DEFAULT 0, PRIMARY KEY(batch, ref))""")
            db.execute("INSERT INTO batches VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'queued')",
                       (job["id"], job["title"], job["created"], job["total"], job["folder"], job["lang"],
                        job["duplicates"], json.dumps(job["unmatched"], ensure_ascii=False)))
            db.executemany("INSERT INTO entries(batch, ref) VALUES (?, ?)", ((job["id"], ref) for ref in job["refs"]))
            db.execute("DELETE FROM batches WHERE id IN (SELECT id FROM batches ORDER BY created DESC LIMIT -1 OFFSET 30)")

    def entry(self, batch, ref, pid, state, error="", readable=False):
        with self.connect() as db:
            db.execute("UPDATE entries SET pid=?, state=?, error=?, readable=? WHERE batch=? AND ref=?",
                       (pid, state, error, readable, batch, ref))

    def finish(self, batch, status):
        with self.connect() as db:
            db.execute("UPDATE batches SET status=? WHERE id=?", (status, batch))

    def recent(self, limit):
        if not self.path.exists():
            return []
        with self.connect() as db:
            return [dict(row) for row in db.execute(
                "SELECT id, title, created, total, folder FROM batches ORDER BY created DESC LIMIT ?", (limit,))]

    def report(self, batch):
        if not self.path.exists():
            return None
        with self.connect() as db:
            job = db.execute("SELECT * FROM batches WHERE id=?", (batch,)).fetchone()
            if not job:
                return None
            rows = []
            for item in db.execute("SELECT * FROM entries WHERE batch=? ORDER BY rowid", (batch,)):
                state = item["state"]
                readable = bool(item["readable"])
                if state in (None, "running", "queued"):
                    state = "stopped" if state is None and job["status"] == "stopped" else "interrupted"
                    if item["pid"] and store.valid_id(item["pid"]):
                        readable = store.readable(item["pid"])
                rows.append({"ref": item["ref"], "state": state, "error": item["error"], "readable": readable})
            status = job["status"]
            if status == "queued" or (status == "done" and any(r["state"] == "interrupted" for r in rows)):
                status = "interrupted"
            return {"status": status, "folder": job["folder"], "lang": job["lang"], "total": job["total"],
                    "duplicates": job["duplicates"], "unmatched": json.loads(job["unmatched"]), "entries": rows}
