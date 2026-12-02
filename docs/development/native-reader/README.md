# Reading the River on iPhone

Both screenshots show the bundled synthetic document at Full, scrolled to its first passage. The existing reader opened the desktop HTML export of the same assembled JSON in Chromium. The native reader opened the example from its library on an iPhone 17e simulator running iOS 27.2. Both viewports measure 390 × 844 points at 3×. The native capture includes system and navigation bars.

| Existing HTML reader | SwiftUI reader |
| --- | --- |
| ![Existing reader showing the first paragraph and highlighted river gauge](upstream-full.png) | ![Native reader showing the same paragraph, highlight and five reading levels](native-full.png) |

The simulator check opened the example, selected Full and verified that the first passage was visible. For frame timing on physical hardware, follow the [native zoom benchmark](../../../tools/ios-zoombench/README.md).

The same check on an 11-inch iPad Air captures the automatic layout at 820 × 1180 points and 2×. The reader puts evidence alongside the passage when space permits.

| Existing HTML reader on tablet | SwiftUI reader on tablet |
| --- | --- |
| ![Desktop export at tablet width](upstream-tablet-full.png) | ![Native reader and its companion pane at tablet width](native-tablet-full.png) |
