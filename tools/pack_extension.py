"""The browser's button (extension/) as a store takes it: one zip of the folder, without what only the folder needs
(README.md), and without the manifest's key, which gives a copy loaded unpacked the store's id and which a store does
not take. The folder's one manifest serves Chrome and Firefox, so each zip leaves out what only the other reads: the
Chrome Web Store's and Edge's Add-ons', Firefox's background scripts and settings; Firefox Add-ons' (--firefox),
Chrome's service worker and minimum version. Every file the manifest names is checked to be there; a zip is the same
for the same files (their dates fixed), so that two builds of one version can be compared.

    python3 tools/pack_extension.py [folder]             ->  <folder>/textfold-extension-<version>.zip (default: dist/)
    python3 tools/pack_extension.py --firefox [folder]   ->  <folder>/textfold-extension-firefox-<version>.zip
"""
import json
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "extension"
LEAVE = {"README.md"}


def named(m):
    """The files the manifest names."""
    bg = m["background"]
    background = [bg["service_worker"]] if "service_worker" in bg else []
    return {*background, *bg.get("scripts", []), m["options_ui"]["page"], *m["icons"].values(),
            *m["action"]["default_icon"].values(), f"_locales/{m['default_locale']}/messages.json"}


def pack(out_dir, browser="chrome"):
    m = json.loads((SRC / "manifest.json").read_text(encoding="utf-8"))
    m.pop("key", None)
    if browser == "firefox":
        m["background"].pop("service_worker", None)
        m.pop("minimum_chrome_version", None)
    else:
        m["background"].pop("scripts", None)
        m.pop("browser_specific_settings", None)
    files = sorted(p for p in SRC.rglob("*") if p.is_file() and not p.name.startswith(".") and p.name not in LEAVE)
    rels = {p.relative_to(SRC).as_posix() for p in files}
    missing = sorted(named(m) - rels)
    if missing:
        raise SystemExit(f"the manifest names what is not there: {', '.join(missing)}")
    out = Path(out_dir) / f"textfold-extension-{'firefox-' if browser == 'firefox' else ''}{m['version']}.zip"
    out.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for p in files:
            rel = p.relative_to(SRC).as_posix()
            info = zipfile.ZipInfo(rel, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            z.writestr(info, (json.dumps(m, indent=2, ensure_ascii=False) + "\n").encode("utf-8") if rel == "manifest.json" else p.read_bytes())
    return out, len(files)


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if a != "--firefox"]
    out, n = pack(args[0] if args else ROOT / "dist", "firefox" if "--firefox" in sys.argv else "chrome")
    print(f"{out}  ({n} files, {out.stat().st_size // 1024} KB)")
