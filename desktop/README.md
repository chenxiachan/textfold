# TextFold as an app

The same local server and reader in one window, with its own Python, so a reader needs nothing installed. Agents
on the computer (Claude Code, Codex, Pi, WorkBuddy, Antigravity), the ChatGPT bridge and API providers work as they do in the browser.
The app and the CLI use the same library roots. The app connects to a compatible server already using that library.
Otherwise it starts a private backend on an OS-assigned loopback port and shuts it down when the app quits.
An active incompatible server is reported rather than sharing writes with it.

| System | Default library |
|---|---|
| Linux | `$XDG_DATA_HOME/textfold`, or `~/.local/share/textfold` |
| macOS | `~/Library/Application Support/TextFold` |
| Windows | `%LOCALAPPDATA%\TextFold` |

`TEXTFOLD_DATA` overrides the library root. Browser state sits under `.desktop`, settings and API keys stay in
`~/.textfold`, and optional rendering-audit reports go under `render-audit`. The build ships no model credentials.
Set up the official DeepSeek API in Settings or provide `DEEPSEEK_API_KEY` in the application environment.

| System | File | Signed |
|---|---|---|
| Linux, x86-64 | `TextFold-<version>-linux-x86_64.AppImage` | unsigned |
| macOS, Apple silicon | `TextFold-mac-arm64.dmg` | yes, and notarized |
| macOS, Intel | `TextFold-mac-x64.dmg` | yes, and notarized |
| Windows, 64-bit | `TextFold-win-x64-setup.exe` | not yet: SmartScreen asks once, More info › Run anyway |

## Linux

Make the AppImage executable and launch it from a desktop session:

```bash
chmod +x TextFold-0.10.63-linux-x86_64.AppImage
./TextFold-0.10.63-linux-x86_64.AppImage
```

If the system does not provide FUSE 2, launch with `--appimage-extract-and-run`. The base app includes
its own Python and can read local documents offline. API providers and optional PDF OCR are separate integrations.

## Updates

The app asks GitHub for the newest release a few seconds after it starts and every four hours: it reads the
release's public `latest-mac.yml` or `latest.yml`, and sends nothing of the reader's. A newer version shows as a note
at the bottom right of the page, in the reader's language. Nothing downloads until they click Download (only what
changed, when the blockmap allows), and the new version installs when they click Restart, or the next time they quit.
Settings shows the version and checks by hand. A copy run from the code (`npm start`) does not update itself.
`TEXTFOLD_UPDATES=<url>` points the app at another folder of release files, for a test.

## Links

`textfold://open?paper=<document id>[&u=<paragraph id>[&to=<paragraph id>]][&s=<section id>][&eq=<equation id>][&n=<note id>[&t=<turn>]][&level=<full|brief|key|takeaway|topic>][&lang=<code>]`,
its values URL-encoded, opens a document of the library in the window, at a paragraph (or the run of them from u to
to) or a section and a level, or at a note (a conversation at one of its turns, counted from 0), in a language: another program (an editor's plugin) links to it so. A link with any part wrong is not followed;
one to a document not in the library says so, with its id, and opens the library (`links.js`; `npm test` runs its tests, and `tests/test_desktop_links.py`
keeps its ids, levels and languages the server's). Only the installed app claims the scheme: declared for macOS in
`package.json` (`build.protocols`), and claimed when it starts, which Windows needs, since its installer registers none.
A development copy or portable Linux AppImage does not register the system handler automatically; a link on its command line still opens (`npm start -- "textfold://open?paper=2512.23916"`).

## Build

```bash
cd desktop
npm ci
npm run dist:linux    # x86-64 AppImage on x86-64 Linux
npm run dist:linux:arm64 # arm64 AppImage on arm64 Linux
npm run pack:mac      # unsigned, out/mac-<arch>/TextFold.app: to try it
npm run dist:mac      # Apple silicon: signed and notarized .dmg and .zip (needs the signing environment below)
npm run dist:mac:x64  # Intel, on an Intel Mac or on Apple silicon (its Python runs under Rosetta)
npm run dist:win      # Windows, on Windows: the setup .exe
```

`npm run payload` (run by each) downloads a standalone CPython 3.12 for the system (python-build-standalone),
installs `requirements.txt` into it and copies `textfold/` (the reader's pages inside it) beside it, in
`desktop/payload/`. The downloaded runtime is checked against its upstream SHA-256 digest. Use
`PBS_PREFIX` to reuse a trusted local CPython 3.12 installation from python-build-standalone, or set
`PBS_URL` with `PBS_SHA256` to use a specific archive. The payload records its Python dependency versions in
`python-packages.txt`. Build outside a synced folder (Dropbox, iCloud Drive), or have it skip `desktop/node_modules`,
`desktop/payload` and `desktop/out` (several hundred MB).

Before it ships, that Python runs TextFold's tests, reads a Markdown, an HTML and a CSV file without a model, and
serves the reader with them listed:

```bash
payload/python/bin/python3 scripts/smoke.py      # payload\python\python.exe scripts\smoke.py on Windows
```

## Releases

`.github/workflows/desktop.yml` builds the three on their own systems (macos-15, macos-15-intel, windows-latest) when a
version is tagged, as `publish.yml` sends the package to PyPI. They go into a draft release, published once all three
have succeeded, with the files the apps update from: `latest.yml`, and one `latest-mac.yml` for both Macs
(`scripts/latest-mac.py`, since each Mac's build writes its own). The tag, `textfold/__init__.py` and this folder's
`package.json` name the same version, or nothing is built. Run by hand (Actions › desktop › Run workflow), the files
are the run's artifacts, and a version may be given to the app alone: two such builds, an older and a newer, try an
update from one to the other.

## Signing and notarization

The Developer ID certificate and the Apple account are the ones ThoughtDAG's desktop build uses; nothing is tied
to one app. The repository's secrets:

| Secret | What |
|---|---|
| `MAC_CERT_P12_BASE64` | the Developer ID Application certificate, exported as .p12, in base64 |
| `MAC_CERT_PASSWORD` | the .p12's password |
| `APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD`, `APPLE_TEAM_ID` | for notarization |

On a computer, the same names without the prefix: `CSC_LINK` (the .p12's path or its base64) and `CSC_KEY_PASSWORD`,
then the three Apple ones. The app id is `io.github.chenxiachan.textfold`. electron-builder signs every Mach-O file
in the bundle, the bundled Python and its compiled modules included, with the hardened runtime and
`build/entitlements.mac.plist`.

## Windows

The server runs with no console window of its own, and the programs it starts (agents, MinerU, npx) start without
one either (`server._quiet_children`). An agent installed by npm is a `.cmd` shim, which would pass its arguments
through cmd.exe; the script it names is run by node instead (`agents.argv`). The installer is per user, in
`%LOCALAPPDATA%\Programs\TextFold`.
