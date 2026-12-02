# Adaptive reader layout

A closed device or narrow window shows one pane. A vertical fold offers evidence alongside the passage, and a horizontal fold puts the passage above notes and actions. A sufficiently large flat window shows the passage and evidence.

```mermaid
flowchart LR
    A[Safe window and reserved regions] --> C[Choose usable pane frames]
    B[Pane selection, preference, and text size] --> C
    C --> R[Mounted reader]
    C --> S[Evidence or notes]
```

## Use the layout

Add the local Swift package at `ios/DuoLayout` to the app target, then link its `TextFoldDuoLayout` library product. If the XcodeGen project root is `ios`, use `DuoLayout` as the local package path. Build with Xcode 27.2 to compile the Duo APIs. The package deploys to iOS 17, with the SwiftUI arrangement and reserved-region APIs enabled on iOS 27.1 and later.

Put the layout in the existing document destination of the app's `NavigationStack`, below its library route. The app owns navigation and the package contributes a **Reader panels** item to the native toolbar. Pass the reader, evidence and notes views to the layout.

```swift
import SwiftUI
import TextFoldDuoLayout

struct DocumentReader<Reader: View, Evidence: View, Notes: View>: View {
    @SceneStorage("reader.pane") private var pane: DuoReaderPane?
    @AppStorage("reader.layout") private var preference: DuoReaderPreference = .adaptive

    let reader: Reader
    let evidence: Evidence
    let notes: Notes

    var body: some View {
        DuoReaderLayout(selection: $pane, preference: preference) {
            reader
        } evidence: {
            evidence
        } notes: {
            notes
        }
    }
}
```

Keep the document model, scroll anchor, selection, language and zoom in the document session. Use the same PDFKit view as evidence across layout changes.

The layout keeps the primary SwiftUI slot mounted while resizing or showing one companion over the reader. Scope any `.id` on the shell to the opened document. Store the PDF page, citation target and note draft in the host model so they also survive changing companions or going to the library. The app should attach reader actions to the reader and evidence or editing actions to their respective views. App-wide navigation, Save, and Share belong in the native toolbar where appropriate. Let the OS position its bars on the side or top and size the layout from the remaining safe area.

The scene's pane binding is optional. `nil` means Automatic. `.reader` shows only the reader until the user chooses another destination. `.evidence` and `.notes` show the chosen companion beside or in place of the reader, depending on room. People can choose **Single Pane** through the app's own settings by setting `preference = .singlePane`. Evidence and notes are still reachable from the toolbar. Accessibility Dynamic Type also uses one pane at a time.

When the host resolves an incoming citation or note URL, update the target in the document model and set `pane = .evidence` or `.notes`. For a passage URL, set `.reader` and scroll to the anchor once the reader is ready. Resolve missing targets in the host and retain a usable reader destination. When someone starts editing in the automatic tabletop Notes pane, set `pane = .notes` on the edit action or when its field gains focus. The same editor can then stay visible when the keyboard reduces the safe size. Clear the host's field focus when the user leaves Notes. Persist drafts in the host as usual.

## Placement policy

The SwiftUI arrangement style places two views using the proxy's active division and occlusion frames, including their built-in margins. The axis and offset of the actual division determine its sides in the current window. The custom layout uses SwiftUI's mirrored coordinates for leading and trailing placement. Safe-area sizing naturally accounts for system bars and a docked keyboard. Both panes need sufficient reading and interaction space. If only one contiguous area is practical, the layout uses the largest unoccluded rectangle. On a flat wide display it favors a horizontal split and on a flat tall display a vertical one, trying the other axis if the preferred arrangement lacks room. The minimum dimensions are initial content constraints in points. Calibrate them as part of integrated device testing.

Apple guidance for this implementation includes [Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo), [Layout](https://developer.apple.com/design/human-interface-guidelines/layout), [Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars), [ArrangementView](https://developer.apple.com/documentation/swiftui/arrangementview) and [ReservedRegion](https://developer.apple.com/documentation/swiftui/reservedregion).

## Verification

Run the package tests and check the iOS compilation path from the repository root.

```sh
swift test --package-path ios/DuoLayout
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos swiftc -typecheck -warnings-as-errors \
  -target arm64-apple-ios17.0 -sdk "$sdk" -module-name TextFoldDuoLayout \
  ios/DuoLayout/Sources/TextFoldDuoLayout/*.swift
```

Run the following in the native app. Use the same long paper, citation with known PDF page, and unsaved note. Start at an interior passage at a chosen semantic zoom. Record the app commit and build, OS and device, pose, viewport, expected and observed pane, and a screenshot. For focus, touches and continuity, use a recording or an interaction trace. Repeat the hinge and keyboard rows on hardware when available.

| Mode or transition | Observe |
| --- | --- |
| Duo closed in portrait and landscape | The reader occupies the usable window. The native toolbar follows the system's side placement. Select Evidence, then Notes, then Reader. Each fills the same safe window and reopening Reader returns to the passage. |
| Vertical fold, including contrasting window aspect ratios | Reader is leading, evidence trailing, and both scroll independently. Follow a citation to the matching PDF page. Rotate or resize and check the fold stays clear and the correct PDF target survives. |
| Horizontal fold in both landscape rotations and any supported portrait/tabletop position | Reader is above the fold and Notes below it in Automatic. Open Evidence explicitly and return to Automatic. Notes controls are within the lower pane and native navigation stays reachable. |
| Fully open in portrait and landscape | Open flat from both kinds of fold. The reader and evidence use the available flat area. Note the axis in each orientation and verify that reader zoom, anchored passage and text selection remain usable. Close again without reloading the paper. |
| Near-flat and nearly closed, repeated transitions | Move repeatedly across the point where the system activates or deactivates the fold region. Check for duplicate readers, blank frames, load flashes and toolbar actions that move into the hinge. |
| Note editor with software and hardware keyboards | Start editing a character in automatic tabletop, rotate while typing, then narrow or close the display. With a docked keyboard, verify the caret remains reachable and that the same draft and editor survive a pane collapse and reopening. Verify focus and toolbar overflow with a hardware keyboard. |
| Split View or resizable windows | Drag wider and narrower on both sides of the screen. Check an off-center fold, narrow and short windows, and both outer-edge toolbar placements. Pane content stays outside the fold and active camera or window controls. |
| Deep links and preferences | From closed, book, tabletop, flat, background and cold start, open a passage, citation and note. Verify the requested pane and anchor. Try an unavailable target and return to the reader. Repeat with Single Pane selected. |
| Accessibility and internationalization | At the largest Dynamic Type setting, open each pane and check for clipping. With VoiceOver, swipe from reader to companion in split mode. Only the visible pane should receive focus in single-pane mode. Repeat with Reduce Motion, Voice Control and a right-to-left locale, including side bars that stay on their hardware side. |
| Ordinary iPhone with iOS 27 or later | Rotate a conventional phone, open both companions, type in Notes then return to the reader, and reopen after backgrounding. Verify the standard toolbar and one-pane experience. |
| No original PDF or no notes | The evidence and notes views show a readable empty state. Switching back returns to the same place in the reader. |

The package tests exercise placement and pane selection from supplied window geometry. SDK type-checking verifies the Apple API calls and the deployment fallback. Device geometry, toolbar appearance, accessibility focus and reader continuity require the integrated-app runs above.
