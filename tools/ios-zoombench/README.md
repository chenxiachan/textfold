# Measure zoom on a physical iPhone

Use the same phone, orientation, display settings, app configuration, and exported document on both revisions. Install the Release build of TextFold Native. The UI test runner activates that installed app by bundle ID. It reads a dedicated library item and changes its reading level.

## Prepare the dense paper

Export the public arXiv paper from the [desktop zoom benchmark](../../docs/DEVELOPMENT.md). Run this from the repository root after `python -m textfold export 2512.23916`. Import the resulting JSON using Files in the native app. Use the same JSON for every run, since generated levels can differ between exports.

```sh
uv run --no-project python - <<'PY'
import json, re
from pathlib import Path

html = Path("out/2512.23916/index.html").read_text()
payload = re.search(r'<script[^>]* id="paper-data"[^>]*>(.*?)</script>', html, re.S)[1]
paper = json.loads(payload)
paper["meta"]["title"] = "Zoom benchmark · 2512.23916"
Path("zoom-paper.json").write_text(json.dumps(paper, ensure_ascii=False))
print(paper["meta"]["version"], len(paper["units"]), len(paper["blocks"]))
PY
```

The reference fixture used version v2 with 166 units and 198 blocks. Open the paper on the phone and dismiss any system prompts before recording.

## Run the gestures

You need Xcode, XcodeGen, and a connected development device. From the repository root, copy the runner to a scratch directory and generate its project. Set `PHONE` to Xcode's device identifier and `TEAM` to your signing team. Set the Mac and iPhone to the same time zone.

```sh
scratch=$(mktemp -d)
cp -R tools/ios-zoombench/. "$scratch"
cd "$scratch"
xcodegen generate
set -o pipefail
xcodebuild -project ReaderHitches.xcodeproj -scheme ReaderHitches \
  -destination "id=$PHONE" -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM" \
  -parallel-testing-enabled NO -only-testing:ReaderHitches/ReaderHitches/testLevelChanges \
  test -resultBundlePath zoom.xcresult 2>&1 | tee zoom.log
```

Each iteration starts at Takeaway, pinches outward and checks that the selected level increased, then taps Full and Takeaway. XCTest reports application CPU and hitch metrics for the entire sequence.

## Verify direction at every level on the Duo simulator

Open the benchmark paper in the native app. With an [agent-device](https://github.com/callstack/agent-device) session bound to that simulator, choose a point in the reading pane that leaves room for both fingers above and below it. Use the same point throughout. For example, in the 678 × 466 landscape reader the run used:

```sh
uv run --no-project python direction.py "$AGENT_DEVICE" 233 270
```

The check applies two-finger transforms at that point and reads the selected level after each. It checks both attempts to go beyond a stop and all eight adjacent level transitions. A reversal within a single gesture requires the reader's gesture-state tests or a hands-on check. XCTest's element-wide inward pinch can place one finger on the navigation bar and the other on the bottom controls when a scroll view extends under both. The directional check supplies two paths within the reading pane.

## Count physical display presentations

Build the runner once before recording. Bring the reader to the foreground and find its numeric PID with `xcrun devicectl device info processes --device "$PHONE"`. Set `APP_PID` to the PID for TextFoldNative. In a second terminal, start recording, then repeat the **level changes** test with fresh output paths. Allow enough time for runner startup and the five measured iterations.

```sh
xcrun xctrace record --template 'Animation Hitches' --device "$PHONE" \
  --attach "$APP_PID" --time-limit 90s --output zoom.trace
xcrun xctrace export --input zoom.trace --toc --output toc.xml
xcrun xctrace export --input zoom.trace \
  --xpath '/trace-toc/run/data/table[@schema="displayed-surfaces-interval"]' \
  --output surfaces.xml
uv run --no-project python frames.py toc.xml surfaces.xml zoom.log
```

Pair each trace with the log recorded at the same time. The parser takes the interval from each XCTest “Pinching with rect” to the following “Wait for”, discards warm-up, and counts distinct built-in display presentation timestamps. Percentiles pool gaps between consecutive presentations **within** each of the five windows. The timing includes compositor activity and static parts of the gesture. It cannot identify whether TextFold produced a new text animation frame for each swap. Record the counts alongside percentiles, repeat both revisions, and report standalone CPU runs separately from traced ones.

Run the parser tests in this directory with `uv run --no-project python -m unittest test_frames`. Keep raw traces and phone logs local. They can contain personal device and process information.
