"""The browser's button end to end (extension/, textfold/capture.py): the extension loaded in Playwright's Chromium, or
(--firefox) in a Firefox, pages served here; before TextFold's native host is registered, the page that says what to do
(setup.html), opened once the extension is installed and again by a click; then the host registered where that browser
looks, as the app registers it, the page saying it answers, six pages sent and read (a publisher's article by the
reading views of reader.js), and the levels of one asked of a TextFold standing in as running. Nothing here touches the
reader's own browser, settings or library, but for one case: Firefox on macOS and Windows looks for the host only where
this user's own is (a folder of their Library; a key of their registry), so there --this-user is asked for, and what
was there is put back at the end.

    python3 tools/capture_e2e.py <repo> <a scratch folder>                       (playwright installed)
    python3 tools/capture_e2e.py <repo> <a scratch folder> --firefox [binary]    (selenium installed, geckodriver on the
                                                                                 path; on macOS and Windows, --this-user)

In Firefox the button itself is pressed (as a click grants the tab); what it then says is read from its badge and title,
and the setup page is pictured in the scratch folder, before TextFold is registered and after.
"""
import argparse, base64, contextlib, json, os, shutil, sys, tempfile, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ap = argparse.ArgumentParser(description="TextFold's button end to end, in Chromium or Firefox.")
ap.add_argument("repo", type=Path)
ap.add_argument("work", type=Path)
ap.add_argument("--firefox", nargs="?", const="", metavar="binary", help="in Firefox (the one installed, or this one)")
ap.add_argument("--this-user", action="store_true", help="Firefox on macOS and Windows: register the host for this user while it runs")
A = ap.parse_args()
REPO, WORK = A.repo.resolve(), A.work.resolve()
FIREFOX = A.firefox is not None
if FIREFOX and sys.platform in ("darwin", "win32") and not A.this_user:
    ap.error("on macOS and Windows Firefox finds only this user's own host: --this-user registers it while this runs")
WORDS = ("The river office kept the gauges for a century, and its records show how the spring floods rose and fell "
         "with the snow on the hills, year after year, in the same slow rhythm the town still lives by. ")
ARTICLE_FULL = "".join(f"<p>Paragraph {k}. {WORDS}</p>" for k in range(1, 7))
PAGES = {
    "/article": lambda cookie: ("<html><head><title>Rivers, for subscribers</title>"
        '<meta property="og:type" content="article"></head><body><nav>Home World</nav><article><h1>Rivers</h1>'
        + (ARTICLE_FULL if "session=reader" in cookie else f"<p>Paragraph 1. {WORDS}</p><div class=paywall>Subscribe to continue reading.</div>")
        + "</article></body></html>"),
    "/drawn": lambda c: ("<html><head><title>Drawn by its script</title></head><body><main id=m></main><script>"
        f"document.getElementById('m').innerHTML = {json.dumps(ARTICLE_FULL)};</script></body></html>"),
    "/shadow": lambda c: ("<html><head><title>In shadow roots</title></head><body><article><h1>Shadows</h1>"
        f"<p>Paragraph 0. {WORDS}</p><open-box></open-box><closed-box></closed-box>"
        '<p>A gauge is read every hour<span class="mark">*</span><span style="display:none">Since the telemetry of 2019.</span>, and the town listens.</p>'
        "</article><script>"
        "customElements.define('open-box', class extends HTMLElement { constructor() { super(); this.attachShadow({mode: 'open'}).innerHTML = "
        f"{json.dumps('<p>Open shadow. ' + WORDS + '</p>')}; }} }});"
        "customElements.define('closed-box', class extends HTMLElement { constructor() { super(); this.attachShadow({mode: 'closed'}).innerHTML = "
        f"{json.dumps('<p>Closed shadow. ' + WORDS + '</p>')}; }} }});"
        "</script></body></html>"),
    "/framed": lambda c: ("<html><head><title>In a frame</title></head><body><article><h1>Framed</h1>"
        f"<p>Paragraph 0. {WORDS}</p><iframe src='/inner' width=600 height=400></iframe></article></body></html>"),
    "/inner": lambda c: f"<html><body><p>Inside the frame. {WORDS}</p><p>The frame again. {WORDS}</p></body></html>",
    # a publisher's article as Elsevier draws one: its abstract called "abstract author", its citations links called
    # "anchor", its figures holding their download links before their captions, its references a list of its own
    "/press": lambda c: ("<html><head><title>Rivers | Example Press</title></head><body><header><nav>Journals Books</nav></header>"
        "<main><div class=publisher><h2>Published by: Example Press</h2></div><h1>Rivers</h1>"
        "<div class=buttons><a href=/pdf>View PDF</a></div>"
        f"<div class='abstract author'><h2>Abstract</h2><div class='abstract author'><p>Abstract. {WORDS}</p></div></div>"
        f"<section><h2>1. Introduction</h2><p>Paragraph 1. {WORDS} As the gauges show "
        "<a class='anchor anchor-primary' href='#b0010'><span class='anchor-text'>[2]</span></a>.</p>"
        "<figure id=f1><span><img src=/fig1.png height=40><ol><li><a class='anchor download-link' href=/fig1.png download>"
        "<span class='anchor-text'>Download: Download high-res image (12KB)</span></a></li></ol></span>"
        "<span class=captions><p><span class=label>Fig. 1</span>. The gauges at the river office.</p></span></figure>"
        f"<p>Paragraph 2. {WORDS}</p><p>Paragraph 3. {WORDS}</p></section>"
        "<section><h2>References</h2><ol class=references><li id=ref-b0010>Gauge, A. (2020). Spring floods.</li></ol></section>"
        "</main><footer>About Example Press</footer></body></html>"),
    # formulas MathJax 4 drew, with no MathML left in the page: their sources asked of its startup.document.math (a
    # stand-in here: TeX inline, Elsevier's MathML with its mml: prefix on display)
    "/mathjax": lambda c: ("<html><head><title>Gauges by formula</title></head><body><article><h1>Gauges by formula</h1>"
        f"<p>Paragraph 1. {WORDS}</p><p>With <mjx-container class=MathJax jax=CHTML><mjx-math aria-hidden=true><mjx-msub>"
        "<mjx-mi><mjx-c>𝑦</mjx-c></mjx-mi><mjx-script><mjx-mi><mjx-c>𝑖</mjx-c></mjx-mi></mjx-script></mjx-msub></mjx-math>"
        "</mjx-container> the reading of each gauge, the mean is</p><mjx-container class=MathJax jax=CHTML display=true>"
        f"<mjx-math aria-hidden=true><mjx-mi><mjx-c>𝑚</mjx-c></mjx-mi></mjx-math></mjx-container><p>Paragraph 2. {WORDS}</p>"
        "</article><script>const drawn = document.querySelectorAll('mjx-container'); window.MathJax = {startup: {document: {math: ["
        "{typesetRoot: drawn[0], math: 'y_i', display: false, inputJax: {name: 'TeX'}},"
        "{typesetRoot: drawn[1], math: '<mml:math xmlns:mml=\"http://www.w3.org/1998/Math/MathML\"><mml:mi>m</mml:mi><mml:mo>=</mml:mo>"
        "<mml:mfrac><mml:mn>1</mml:mn><mml:mi>n</mml:mi></mml:mfrac></mml:math>', display: true, inputJax: {name: 'MathML'}}]}}};"
        "</script></body></html>"),
}
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")
asked = []   # (what the TextFold standing in as running was asked)

class Pages(BaseHTTPRequestHandler):
    def do_POST(self):
        asked.append((self.path, json.loads(self.rfile.read(int(self.headers["Content-Length"])))))
        body = b'{"id": "job-e2e"}'
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        if self.path == "/fig1.png":
            self.send_response(200); self.send_header("Content-Type", "image/png"); self.send_header("Content-Length", str(len(PNG)))
            self.end_headers(); self.wfile.write(PNG); return
        page = PAGES.get(self.path.split("?")[0])
        body = (page(self.headers.get("Cookie") or "") if page else "no").encode()
        self.send_response(200 if page else 404); self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass

srv = ThreadingHTTPServer(("127.0.0.1", 0), Pages); threading.Thread(target=srv.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{srv.server_address[1]}"
ext = WORK / "ext"; shutil.rmtree(ext, ignore_errors=True); shutil.copytree(REPO / "extension", ext)
if not FIREFOX:
    m = json.loads((ext / "manifest.json").read_text()); m["host_permissions"] = ["http://127.0.0.1/*"]   # (a test's stand-in for the click)
    (ext / "manifest.json").write_text(json.dumps(m))
home, data, prof = WORK / "home", WORK / "data", WORK / "profile"
for p in (home, data, prof): shutil.rmtree(p, ignore_errors=True); p.mkdir(parents=True)
os.environ.update(TEXTFOLD_DATA=str(data), PYTHONPATH=str(REPO))   # (the host's settings: these)
if not (FIREFOX and sys.platform in ("darwin", "win32")):
    os.environ["HOME"] = str(home)
sys.path.insert(0, str(REPO))
from textfold import capture, webpage


class Chromium:
    def __enter__(self):
        from playwright.sync_api import sync_playwright
        self.p = sync_playwright().start()
        self.ctx = self.p.chromium.launch_persistent_context(str(prof), channel="chromium", headless=True,
                                                             args=[f"--disable-extensions-except={ext}", f"--load-extension={ext}"])
        self.sw = self.ctx.service_workers[0] if self.ctx.service_workers else self.ctx.wait_for_event("serviceworker")
        self.ext_id = self.sw.url.split("/")[2]
        return self

    def __exit__(self, *exc):
        self.ctx.close()
        self.p.stop()

    def tabs(self):
        return [x.url for x in self.ctx.pages]

    def wait_installed(self):
        for _ in range(40):   # (installed, no TextFold yet: the page that says what to do opens by itself)
            if any("setup.html" in u for u in self.tabs()): break
            self.sw.evaluate("() => new Promise((r) => setTimeout(r, 250))")   # (a wait in which Playwright hears of new pages)

    def send(self, path):
        pg = self.ctx.new_page(); pg.goto(base + path); pg.wait_for_timeout(600); pg.bring_to_front()
        reply = self.sw.evaluate("async () => { const [tab] = await chrome.tabs.query({active: true, lastFocusedWindow: true}); return await self.capture(tab); }")
        self.last = pg
        return reply

    def wait(self, ms):
        self.last.wait_for_timeout(ms)

    def open_setup(self):
        self.setup = self.ctx.pages[-1]; self.setup.wait_for_timeout(600)

    def on_setup(self, expression):
        return self.setup.eval_on_selector("#state", f"e => {expression}")

    def check_again(self):
        self.setup.click("#check"); self.setup.wait_for_timeout(1500)

    def register(self):
        return capture.install([self.ext_id], dirs={"chromium": prof / "NativeMessagingHosts"}, home=home, app=True)

    def sign_in(self):
        self.ctx.add_cookies([{"name": "session", "value": "reader", "url": base}])

    def sign_out(self):
        self.ctx.clear_cookies()

    def picture(self, name):
        pass


class Firefox:
    # the toolbar button of the extension, reached from Firefox's own side
    BUTTON = """const { ExtensionParent } = ChromeUtils.importESModule("resource://gre/modules/ExtensionParent.sys.mjs");
        const win = Services.wm.getMostRecentWindow("navigator:browser");
        const button = ExtensionParent.apiManager.global.browserActionFor(WebExtensionPolicy.getByID(arguments[0]).extension);
    """

    def __enter__(self):
        from selenium import webdriver
        from selenium.webdriver.firefox.options import Options
        from selenium.webdriver.firefox.service import Service
        o = Options(); o.add_argument("-headless"); o.add_argument("-profile"); o.add_argument(str(prof))
        if A.firefox:
            o.binary_location = str(Path(A.firefox).resolve())
        service = Service(executable_path=shutil.which("geckodriver"), service_args=["--allow-system-access"])
        self.d = webdriver.Firefox(options=o, service=service)
        print("firefox:", self.d.capabilities.get("browserVersion"))
        # the folder itself, as about:debugging loads it (selenium's install_addon sends a packed copy, which Firefox
        # 140 cannot then load scripts from)
        self.ext_id = self.d.execute("INSTALL_ADDON", {"path": str(ext), "temporary": True})["value"]
        return self

    def __exit__(self, *exc):
        self.d.quit()

    def inside(self, script):
        self.d.set_context("chrome")
        try:
            return self.d.execute_script(self.BUTTON + script, self.ext_id)
        finally:
            self.d.set_context("content")

    def tabs(self):
        here, urls = self.d.current_window_handle, []
        for h in self.d.window_handles:
            self.d.switch_to.window(h); urls.append(self.d.current_url)
        self.d.switch_to.window(here)
        return urls

    def wait_installed(self):
        for _ in range(40):
            if any("setup.html" in u for u in self.tabs()): break
            time.sleep(0.25)

    def send(self, path):
        self.d.switch_to.new_window("tab"); self.d.get(base + path); time.sleep(0.6)
        pid = webpage.pid_of(base + path)
        there = (data / "papers" / pid).exists()
        opened = len(self.d.window_handles)
        self.inside("win.tfSent = win.gBrowser.selectedTab; button.triggerAction(win);")
        said = "return ['badgeText', 'title'].map((k) => button.action.getProperty(win.tfSent, k));"
        for _ in range(120):
            if self.inside(said)[0] in ("✓", "!"): break
            time.sleep(0.25)
        time.sleep(0.5)
        badge, title = self.inside(said)   # (the title is set after the badge)
        kept = {"paper": pid, "new": not there, "tabs_opened": len(self.d.window_handles) - opened} if badge == "✓" else {}
        return {"ok": badge == "✓", **kept, "badge": badge, "says": title}

    def wait(self, ms):
        time.sleep(ms / 1000)

    def open_setup(self):
        for h in reversed(self.d.window_handles):
            self.d.switch_to.window(h)
            if "setup.html" in self.d.current_url: break
        self.setup = self.d.current_window_handle; time.sleep(0.6)

    def on_setup(self, expression):
        self.d.switch_to.window(self.setup)
        return self.d.execute_script(f"const e = document.getElementById('state'); return {expression};")

    def check_again(self):
        self.d.switch_to.window(self.setup); self.d.find_element("id", "check").click(); time.sleep(1.5)

    def register(self):
        return capture.install(browsers=["firefox"], home=home, app=True)

    def sign_in(self):
        self.d.switch_to.new_window("tab"); self.d.get(base + "/")
        self.d.add_cookie({"name": "session", "value": "reader", "path": "/"})

    def sign_out(self):
        self.d.switch_to.new_window("tab"); self.d.get(base + "/"); self.d.delete_all_cookies()

    def picture(self, name):
        self.d.switch_to.window(self.setup); self.d.save_screenshot(str(WORK / f"{name}.png"))


@contextlib.contextmanager
def as_it_was():
    """This user's own registration for Firefox on macOS and Windows, put back as it was before."""
    if not FIREFOX or sys.platform not in ("darwin", "win32"):
        yield
    elif sys.platform == "darwin":
        f = Path.home() / capture.DIRS["darwin"]["firefox"] / f"{capture.HOST}.json"
        before = f.read_bytes() if f.exists() else None
        try:
            yield
        finally:
            if before is None:
                f.unlink(missing_ok=True)
            else:
                f.write_bytes(before)
    else:
        import winreg
        key = f"{capture.KEYS['firefox']}\\{capture.HOST}"
        try:
            before = winreg.QueryValue(winreg.HKEY_CURRENT_USER, key)
        except FileNotFoundError:
            before = None
        try:
            yield
        finally:
            if before is not None:
                capture._name_in_registry(key, before)
            else:
                with contextlib.suppress(FileNotFoundError):
                    winreg.DeleteKey(winreg.HKEY_CURRENT_USER, key)


with as_it_was(), (Firefox() if FIREFOX else Chromium()) as browser:
    print("extension:", browser.ext_id)
    browser.wait_installed()
    print("installed, no TextFold ->", [u.split("/")[-1] for u in browser.tabs() if "setup.html" in u])
    reply = browser.send("/article?before=install")
    browser.wait(400)
    print("clicked, no TextFold ->", reply, "| tabs:", [u.split("/")[-1] for u in browser.tabs() if "setup.html" in u])
    browser.open_setup()
    print("  the page says:", browser.on_setup("[e.dataset.state, document.getElementById('title').textContent, document.getElementById('steps').children.length]"))
    browser.picture("setup-missing")
    print("host manifest:", browser.register())
    browser.check_again()
    print("  checked again:", browser.on_setup("[e.dataset.state, document.getElementById('text').textContent]"))
    browser.picture("setup-ok")
    browser.sign_in()
    results = {}
    for path in ("/article", "/drawn", "/shadow", "/framed", "/press", "/mathjax"):
        reply = browser.send(path)
        results[path] = reply
        print(path, "->", reply)
    browser.sign_out()
    reply = browser.send("/article?as=visitor")
    results["/article?as=visitor"] = reply; print("/article?as=visitor ->", reply)
    reply = browser.send("/article")
    print("/article again ->", reply)
    (data / "server.json").write_text(json.dumps({"format": "textfold/server", "url": base, "pid": os.getpid()}))   # (TextFold running)
    reply = browser.send("/drawn?while=running")
    browser.wait(800)
    print("while TextFold runs ->", reply, "| tabs:", [u.replace(base, "") for u in browser.tabs()][-2:], "| asked:", asked)
srv.shutdown()

for path, r in results.items():
    if not r.get("ok"):
        continue
    d = data / "papers" / r["paper"]
    html = (d / "source.html").read_text(encoding="utf-8")
    meta = json.loads((d / "meta.json").read_text(encoding="utf-8"))
    import re
    text = re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", html))
    print(f"{path:22} title={meta['title']!r} via={meta['source'].get('via')} kind={meta.get('snapshot_kind')} reader={meta.get('reader')} "
          f"paragraphs={html.count('<p class=\"ltx_p\"')} notes={html.count('ltx_role_footnote')} "
          f"snapshot={'snapshot.html' in os.listdir(d)} | " +
          " ".join(f"{w}:{w in text}" for w in ("Paragraph 6.", "Subscribe to continue", "Open shadow.", "Closed shadow.", "Inside the frame.", "Since the telemetry")))
    if path == "/mathjax":
        print(" " * 23 + f"tex_inline={'alttext=\"y_i\"' in html} mathml_display={'<mfrac><mn>1</mn> <mi>n</mi></mfrac>' in html} "
              f"its_latex={'alttext=\"m = \\frac{1}{n}\"' in html} "
              f"equations={html.count('ltx_equation ltx_eqn_table')} drawing_left={'mjx-' in html or '𝑦' in html}")
    if path == "/press":
        print(" " * 23 + " ".join(f"{w}:{w in text}" for w in ("Abstract.", "[2]", "Fig. 1", "The gauges at the river office.",
              "Download high-res", "Published by", "View PDF", "Spring floods.", "About Example Press", "Journals Books"))
              + f" figure_img={'<img' in html and 'img/' in html} sections={html.count('ltx_title_section')}")
