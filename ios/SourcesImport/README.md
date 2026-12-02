# TextFoldSourcesImport

Add `ios/SourcesImport` as a local Swift package and link its `TextFoldSourcesImport` product. It runs on iOS 16 and macOS 13 or later with Foundation and the platform libxml2.

```swift
import Foundation
import TextFoldSourcesImport

let reference = try SourceReference(pastedURLOrIdentifier)
let document = try await SourceImporter().fetch(reference)

let stableURL = document.inputURL
let original = document.pdfURL ?? document.provenance.pageURL
let source = document.provenance
```

Use `reference.url` as the stable input key before requesting anything. It matches `document.inputURL` after redirects and DOI resolution. Persist the provenance with the content so the UI can show the resolved human-facing page, the fetched response URL, the source kind, and any known revision. Explicit arXiv versions and Wikipedia revisions stay in the input identity.

Present `document.title` with the content. For `.fullText` or `.abstract`, pass `Data(document.content.utf8)` to `TextFoldImporter.importData` with a display title plus `.md` or `.txt` based on `document.format`. Use `source.linkBaseURL` for its `sourceURL` argument and `source.language` for `language`. Keep the source metadata, bibliography, figures, and coverage alongside the assembled reader bytes. Label an abstract as such. For `.pdfOnly`, open the PDF URL or download it through the app's existing file import path. `content` is empty in this case.

HTML and JATS links are already resolved. GitHub Markdown is the original README text, with relative links and inline HTML preserved. Use `source.resolveURL(_:image:)` when rendering its link and image destinations. It resolves file-relative and repository-root paths against the README's ref. Use the renderer's normal handling for untrusted Markdown.

Import runs in the calling task and propagates `CancellationError`. Call `cancel()` on the task when the import is dismissed. `SourceImportError` distinguishes timeout, public HTTP failures, unavailable full text, unsupported content, and download limits. The default timeout is 25 seconds per request and the response limit is 16 MiB. A source can require multiple requests. The session has no persistent cookies, cache, or user credential storage.

## Source behavior

- arXiv accepts modern and legacy IDs, including versions. It reads LaTeXML HTML when available and can return the abstract and PDF link when HTML is unavailable.
- PMC IDs and Europe PMC preprint IDs use public JATS endpoints. DOI input checks Europe PMC for matching open full text, then follows the DOI resolver when needed. arXiv DOIs route to arXiv.
- Wikipedia uses public Parsoid HTML and records its revision when supplied. GitHub uses the public default-branch README endpoint and records the returned blob SHA. Repository subpaths resolve to the default README.
- Generic pages use server-provided HTML or text. Static HTML extraction preserves common headings, links, code, tables, and captions. Script-rendered pages can be shared as captured HTML through the existing file importer.
- JATS figure filenames without an absolute public address are available as `assetReferences`. Figures and PDF URLs are references to source assets. The package leaves downloading them to the caller.

## Verification

From the repository root on macOS:

```sh
swift test --package-path ios/SourcesImport
TEXTFOLD_SOURCES_LIVE=1 swift test --package-path ios/SourcesImport --filter testLivePublicSources
```

The default suite uses local fixtures. The opt-in test uses public endpoints for all six input types.
