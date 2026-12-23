import io
import json
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from textfold import bundles, library, local, store


class ShareBundle(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        data = patch.object(store, "DATA", self.root / "sender")
        data.start()
        self.addCleanup(data.stop)
        self.pids = [local.import_text("# " + name + "\n\nSome text.") for name in ("Alpha", "Beta")]
        for pid in self.pids:
            d = store.pdir(pid)
            (d / "layers").mkdir(exist_ok=True)
            (d / "layers/tr-zh.json").write_text(json.dumps({"title": pid}))
            (d / "img").mkdir(exist_ok=True)
            (d / "img/fig.png").write_bytes(pid.encode())
            (d / "notes.json").write_text(json.dumps({"paper": {"id": pid}, "notes": []}))

    def bundle(self):
        stream = io.BytesIO()
        bundles.write_pack(stream, self.pids)
        return stream

    def test_round_trip_and_collision(self):
        archive = self.bundle()
        with zipfile.ZipFile(archive) as z:
            self.assertEqual(json.loads(z.read("share.json"))["papers"], self.pids)
            for pid in self.pids:
                self.assertEqual(z.getinfo(f"papers/{pid}/img/fig.png").compress_type, zipfile.ZIP_STORED)
                self.assertEqual(z.getinfo(f"papers/{pid}/source.html").compress_type, zipfile.ZIP_DEFLATED)
        with patch.object(store, "DATA", self.root / "receiver"):
            folder = library.change({"op": "new", "name": "Reading"})["folders"][0]["id"]
            self.assertEqual(bundles.read_pack(archive, folder), self.pids)
            self.assertEqual(library.folders()["of"], dict.fromkeys(self.pids, folder))
            copies = bundles.read_pack(archive)
            self.assertTrue(set(self.pids).isdisjoint(copies))
            for original, copy in zip(self.pids, copies):
                d = store.pdir(copy)
                self.assertEqual((d / "source.html").read_bytes(), (store.pdir(original) / "source.html").read_bytes())
                self.assertEqual((d / "img/fig.png").read_bytes(), original.encode())
                self.assertEqual(json.loads((d / "layers/tr-zh.json").read_text())["title"], original)
                self.assertEqual(json.loads((d / "meta.json").read_text())["id"], copy)
                self.assertEqual(json.loads((d / "notes.json").read_text())["paper"]["id"], copy)

    def test_single_paper_old_format(self):
        data = bundles.pack(self.pids[0])
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            self.assertEqual(json.loads(z.read("share.json"))["version"], 1)
            self.assertIn("source.html", z.namelist())
        with patch.object(store, "DATA", self.root / "receiver"):
            self.assertEqual(bundles.unpack(data), self.pids[0])

    def test_broken_second_paper_or_missing_folder_leaves_no_imports(self):
        full = self.bundle()
        bad = io.BytesIO()
        with zipfile.ZipFile(full) as src, zipfile.ZipFile(bad, "w") as dest:
            for name in src.namelist():
                if name != f"papers/{self.pids[1]}/source.html":
                    dest.writestr(name, src.read(name))
        with patch.object(store, "DATA", self.root / "receiver"):
            for archive, folder in [(bad, None), (full, "missing-folder")]:
                with self.assertRaises(ValueError):
                    bundles.read_pack(archive, folder)
                self.assertEqual(list((store.library_root() / "papers").iterdir()), [])

    def test_download_is_claimed_once_or_released_after_expiry(self):
        pending = bundles.Downloads()
        with self.assertRaises(ValueError):
            pending.prepare([])
        tokens = [pending.prepare(self.pids) for _ in range(4)]
        with self.assertRaises(ValueError):
            pending.prepare(self.pids)
        archive, name = pending.take(tokens[0])
        with archive, zipfile.ZipFile(archive) as z:
            self.assertEqual(name, "TextFold-2篇论文.textfold.zip")
            self.assertEqual(json.loads(z.read("share.json"))["papers"], self.pids)
        self.assertIsNone(pending.take(tokens[0]))
        tokens.append(pending.prepare(self.pids[:1]))
        for token in tokens[1:]:
            pending._expire(token)
            self.assertIsNone(pending.take(token))
