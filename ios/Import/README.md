# TextFoldImport

Add this directory as a local Swift package and depend on its `TextFoldImport` library. It uses system frameworks and a pinned ZIPFoundation dependency. Imports run offline once the app is built.

```swift
import TextFoldImport

let result = try TextFoldImporter.importFile(pickedURL)
let readerDocument = try result.assembled
let readerJSON = result.assembledJSON
let publicExport = result.projectionJSON
```

The web app wraps it with `resources.html(ReaderPage(payload: try result.assembled), mobile: true)`. The native reader can consume the same assembled data. Store `result.original` with `result.fileName` to offer access to the original. `projectionJSON` is the public `textfold/doc` v0 export. Tables, display equations, and page locations are available in the assembled value. `pdfmap` and `imagemap` use one-based page numbers and normalized boxes `[x0, y0, x1, y1]` measured from the upper left.

For Safari and other capture clients, call `TextFoldImporter.importData(snapshot, fileName: "article.html", sourceURL: pageURL)`. The caller acquires the snapshot and owns security-scoped file access. HTML parsing keeps the article's visible text, local anchors, links and embedded raster images. Online or relative images appear as their alt text when available. Run large imports off the main actor. The API throws a localized error when it cannot prepare an input.

The importer supports plain text, Markdown, HTML, CSV, TSV, DOCX, XLSX, PPTX, EPUB, PDFs, and ImageIO formats. It reads UTF-8 and BOM-tagged UTF-16 or UTF-32. Markdown footnote definitions become inline reader notes, and unresolved markers stay literal. PDFKit provides selectable text, with Vision OCR for scanned pages and images. PDF paragraph grouping and column order use geometric heuristics. PDF table and equation recognition remain outside this parser's coverage.

Office documents and EPUB retain readable source content in their document, workbook, slide, or spine order. Embedded PNG, JPEG, GIF, and WebP assets stay local. Office layouts, charts, vector artwork, advanced equations and numbering, spreadsheet formula evaluation, and fixed-layout EPUB rendering require their original viewer. XLSX uses cached formula values when available and keeps ordinary cell comments. Slide body placeholders and geometric reading order are interpreted without applying slide-master layouts.

Archive imports reject encryption, unsupported compression and multi-disk or ZIP64 archives. Limits include 48 MiB of input, 128 MiB expanded, 24 MiB per member and 8,192 ZIP entries. Image, note and table output also have limits. The importer reads parts in memory and checks the byte count and CRC of each part it consumes.

Brief and Key use the first source sentence. Takeaway and Topic use successively shorter prefixes with token indices pointing back to the original. The projection marks these levels as local. Pass `language:` when the source language is known. The package tests run with `swift test --package-path ios/Import`.

## Desktop comparison

The four synthetic archives in `Tests/TextFoldImportTests/Fixtures` were checked through the public Swift importer and the installed TextFold 0.10.58 desktop payload's offline `office.convert` path. Compare tables and figures in assembled reader blocks because the public JSON projection omits their markup.

- **DOCX** preserves the calibration paragraphs, square term, station table and merged cell, figure caption and alt text, and both note bodies. Swift attaches the notes inline and resolves the bookmark reference.
- **XLSX** preserves workbook order, shared and inline cells, an empty middle column, the cached value `24` and `True`. Swift also keeps the merge, cell link, and comment.
- **PPTX** preserves slide and reading order, both speaker-note paragraphs, and the table and picture. Swift attaches the caption to the image and keeps its alt text.
- **EPUB** preserves chapter order, the table, figure, alt text, and both note paragraphs. Swift attaches the cross-chapter note under its original mark, keeps the cross-chapter reference, and omits XHTML head titles from chapter prose.

Run the Swift test suite from the repository root.

```sh
swift test --package-path ios/Import
```

To rerun the desktop checks, substitute the installed app's payload directory. The converter writes structured content and local images under the temporary directory.

```sh
payload=/path/to/TextFold.app/Contents/Resources/payload
output=$(mktemp -d)
PYTHONPATH="$payload/app" "$payload/python/bin/python3" -P - "$output" ios/Import/Tests/TextFoldImportTests/Fixtures <<'PYTHON'
from pathlib import Path
import sys
from textfold.office import convert

output, fixtures = map(Path, sys.argv[1:])
for source in sorted(fixtures.iterdir()):
    prepared = convert(source, output / source.stem)
    print(source.name, (prepared / "structured_content.json").read_text())
PYTHON
```
