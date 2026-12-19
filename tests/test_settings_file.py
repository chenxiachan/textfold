"""The settings' file, which holds the keys (models.save_settings): readable by its owner alone from its first byte, put in
place whole, and kept as it was when a write fails.

Run from the repo root:
    python3 -m unittest discover tests
"""
import json
import os
import stat
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

from textfold import models


class SettingsFile(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.file = self.root / "home" / "settings.json"
        for target, value in (("SETTINGS", self.file), ("OLD_HOMES", ())):
            p = mock.patch.object(models, target, value)
            p.start()
            self.addCleanup(p.stop)

    def saved(self, **kw):
        models.save_settings({**models.load_settings(), "use_thoughtdag_env": False, **kw})

    def only_file(self):
        self.assertEqual([f.name for f in self.file.parent.iterdir()], ["settings.json"])

    def test_written_and_read_back(self):
        self.saved(model="a", lang="zh")
        self.saved(model="读者")
        self.assertEqual((models.load_settings()["model"], models.load_settings()["lang"]), ("读者", "zh"))
        self.only_file()

    @unittest.skipIf(os.name == "nt", "modes are POSIX's")
    def test_never_readable_by_others(self):
        seen, replace = [], os.replace

        def watched(src, dst):
            seen.append(stat.S_IMODE(os.stat(src).st_mode))
            return replace(src, dst)
        old = os.umask(0)
        self.addCleanup(os.umask, old)
        with mock.patch("os.replace", watched):
            self.saved(model="a")
        self.assertEqual(seen, [0o600])
        self.assertEqual(stat.S_IMODE(self.file.stat().st_mode), 0o600)

    def test_a_write_that_fails_keeps_what_was_there(self):
        self.saved(model="kept")
        with mock.patch("os.fsync", side_effect=OSError("disk full")), self.assertRaises(OSError):
            self.saved(model="lost")
        self.assertEqual(models.load_settings()["model"], "kept")
        self.only_file()

    def test_read_while_it_is_written(self):
        self.saved(model="a" * 200_000)
        stop, bad = threading.Event(), []

        def read():
            while not stop.is_set():
                try:
                    models.load_settings()
                except ValueError as e:
                    bad.append(e)
        t = threading.Thread(target=read)
        t.start()
        try:
            for k in range(60):
                self.saved(model=str(k % 10) * 200_000)
        finally:
            stop.set()
            t.join()
        self.assertEqual(bad, [])

    def test_a_link_stays_a_link(self):
        real = self.root / "dotfiles" / "textfold.json"
        real.parent.mkdir()
        real.write_text("{}", encoding="utf-8")
        self.file.parent.mkdir()
        try:
            self.file.symlink_to(real)
        except OSError:
            self.skipTest("no links here")
        self.saved(model="a")
        self.assertTrue(self.file.is_symlink())
        self.assertEqual(json.loads(real.read_text(encoding="utf-8"))["model"], "a")

    def test_the_settings_of_an_older_name_are_copied(self):
        old = self.root / "old"
        old.mkdir()
        (old / "settings.json").write_text(json.dumps({"model": "b", "use_thoughtdag_env": False}), encoding="utf-8")
        with mock.patch.object(models, "OLD_HOMES", (old,)):
            self.assertEqual(models.load_settings()["model"], "b")
        self.assertTrue(self.file.exists() and (old / "settings.json").exists())
        if os.name != "nt":
            self.assertEqual(stat.S_IMODE(self.file.stat().st_mode), 0o600)


if __name__ == "__main__":
    unittest.main()
