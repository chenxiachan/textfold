# TextFold Native

Open [TextFoldNative.xcodeproj](TextFoldNative.xcodeproj), select the **TextFoldNative** scheme and build for iOS 27 or later. The bundle identifier is `app.textfold.native`. Select a signing team in Xcode for a physical iPhone.

From the repository root, regenerate the project and run the app-hosted tests with:

```sh
xcodegen generate --spec ios/NativeApp/project.yml --project ios/NativeApp
xcodebuild -project ios/NativeApp/TextFoldNative.xcodeproj -scheme TextFoldNative \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=27.2' \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test
```

## Open a desktop document

Run `python3 -m textfold get <link-or-file> --json > document.json` on the desktop and copy the result to Files on the phone. In the library, choose **Import → Import files or transfer folder**, then select the JSON file. The reader accepts the [public document format](../../docs/format.md) and standalone TextFold HTML exports. To try the app offline, open the bundled Markdown example from the library.

## Reader and library

- Use **Import** for Files, an expanded desktop transfer folder, a public link or Zotero. The library keeps each imported revision and its notes in the native app’s sandbox. Open the original from the reader menu. A PDF with location data follows the selected passage.
- Use the level bar or pinch to move among Topic, Takeaway, Key, Brief and Full. Pinch over the passage you want to keep in place. Open Aa for text size, margins and line spacing. Colored badges identify passage roles at Brief, Key and Takeaway. Tap a passage or choose a search result to move the selection. The app saves the unit, level, text size and reading language per document.
- Open Evidence to select and quote a source sentence. Annotations can be created from a passage or a selected sentence, edited later, and reopened from their anchors. The panel menu makes the reader, evidence and annotations reachable on compact and folded layouts. Choose Original in Reader actions to open the original file in the source panel.
- The reader menu exports the assembled JSON with its annotations, portable notes, Obsidian Markdown, original file and, for a desktop transfer, revision-checked annotation edits. Open **Import annotations** in that menu to merge a notes JSON file into the current document.
- Local folds work offline. Translation and Ask use the Apple Intelligence or HTTPS provider selected in **Settings → AI settings**. The app saves generated layers and Ask threads on the device. The provider starts off.

Swipe left on a library item or hold it and choose **Move to Trash**. Open **Trash** in the library toolbar to restore it with its notes.

## Current limits

Pinch to move shared words between their layouts or tap a level to animate directly to it. Releasing a pinch settles the passage at the nearest level. Rich passages with visible highlights, inline math or styled tokens keep their formatting through a crossfade. Reduce Motion switches levels immediately. Arbitrary text selection can be copied, while new annotations attach to a passage or a source sentence. Passage marks can reopen their notes. Use “Fold or translate entire document” in Reader actions to process every readable passage in order. Cancel and resume with the same provider and language to reuse completed model results. Passage tools remain available separately. Notes and document JSON are portable, and desktop transfer folders carry originals and their existing assets. Rich JSON export carries generated reading levels and translations. External attachments still require separate transfer. Zotero and link import require network access.
