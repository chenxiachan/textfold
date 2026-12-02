# TextFold Intelligence

Add `ios/Intelligence` as a local Swift package. Link and import `TextFoldIntelligence` in each reader app. The package targets iOS 27 and builds on macOS 27 for host tests.

## Set up the engine

Keep one `IntelligenceEngine` for the active model configuration. Store `ModelSettings` in app preferences. It defaults to `.off`. `ProviderKeychain` stores the optional bearer key under the app's service name and the configured HTTPS endpoint.

```swift
import Foundation
import TextFoldIntelligence

let keychain = ProviderKeychain(service: "org.example.reader.model-provider")
let settings = ModelSettings()  // Load the user's saved settings here.
let appSupport = try FileManager.default.url(
    for: .applicationSupportDirectory, in: .userDomainMask,
    appropriateFor: nil, create: true
)
let engine = IntelligenceEngine(
    resultsDirectory: appSupport.appending(path: "Intelligence", directoryHint: .isDirectory),
    provider: try settings.makeProvider(keychain: keychain)
)
```

Select `.apple` for the on-device Apple Foundation Models provider. `AppleModelProvider.unavailableReason` reports device eligibility, disabled Apple Intelligence, or model preparation.

Select `.https` for an OpenAI-compatible chat-completions endpoint. Supply the full URL, such as `https://models.example.org/v1/chat/completions`, and the exact model name. The provider sends a nonstreaming POST with `model` and `messages`. It expects JSON in `choices[0].message.content`. The HTTPS connection uses platform trust. Redirects are rejected. Use `saveKey(_:for:)` and `removeKey(for:)` to manage the optional token for that endpoint. Remote actions send the selected sentences and, for Ask, the supplied conversation history.

## Call from either reader

Use the document's stable storage ID. Adapt positioned source text into `SourceUnit` and `EvidenceSentence` values. Preserve the existing unit and sentence IDs, sentence order, and exact sentence text. Each sentence must occur verbatim in `full` in the supplied order. If the reader stores token ranges, build both strings from the same token projection. Pass exact formula, citation, and cross-reference strings as `protectedText` where the source has those spans.

```swift
let unit = SourceUnit(
    id: "u42", full: "The prototype passed 24 tests. All tests ran offline.",
    sentences: [
        .init(id: "u42.s0", text: "The prototype passed 24 tests."),
        .init(id: "u42.s1", text: "All tests ran offline."),
    ]
)
let units = [unit]
let folds = try await engine.fold(documentID: documentID, units: units)
let translations = try await engine.translate(
    documentID: documentID,
    units: units,
    language: "es",
    folds: Dictionary(uniqueKeysWithValues: folds.filter { $0.reason != nil }.map { ($0.id, $0) })
)
let answer = try await engine.ask(
    documentID: documentID, units: units, question: "Did the tests need a network?"
)
```

- `FoldResult` exposes `topic`, `takeaway`, `key`, `brief`, and `full`. The engine builds Brief from cited source sentences and keeps Full intact. Each `SourceCitation` carries the original unit ID, sentence ID, and quote. Topic must occur verbatim within Takeaway. Fold output with missing, repeated, or out-of-range evidence is rejected before saving. These checks establish the source anchors. Model claims still need to be read against their citations.
- When AI is off or Apple Intelligence is unavailable, the engine extracts a first-sentence fold and marks it `.firstSentence`. Keep any published model-backed fold when applying an extracted fallback. `translate` and `ask` report model availability errors. Request errors from an enabled provider are visible to the caller.
- `TranslationResult` maps each translated sentence to its original citation. The engine checks complete coverage and exact counts of protected spans. Pass a source-language model fold to translate its written lines and retain its evidence links. `brief` contains the translated evidence sentences when a fold is supplied.
- `AskAnswer` carries the question, answer, and original citations. An unanswered turn has `answered == false` and empty citations. Save the turns in the reader's conversation record and supply earlier `AskTurn` values as `history`. Give Ask the relevant passages when the entire document exceeds the model's context.

## Fold quality relative to desktop

The native unit prompt follows the unit instructions in [the desktop ladder](../../textfold/ladder.py).
Takeaway, reason, and topic are capped at 14, 22, and 3 words, or 40, 60, and 8 characters for
Han- or kana-heavy units. The desktop prompt chooses its budget from the document. The native API
receives independent units and chooses from each unit, so mixed-language sections can use different
budgets on desktop and native. Native word limits use Apple's language-aware tokenizer and native
character limits count non-whitespace graphemes. The runtime prompt stays in the Swift package
because the desktop rules are Python code with desktop metadata dependencies. The package tests
exercise the mirrored budgets through the fold entry point.

- Desktop gives the model the title, abstract, marked outline, heading, sibling units in reading order,
  caption and environment metadata, and section tables. The native reader supplies the document title and section heading with each numbered unit.
  It cannot resolve references across units, use table findings, or coordinate unit takeaways so they
  tell the section's argument in order.
- Desktop asks for each unit's rhetorical role and a section takeaway and topic. It gives a section
  takeaway 16 words or 40 characters. Sections are folded in parts of up to 40 units, with a separate
  summary pass from the part takeaways when needed. The native fold result has no role or section
  output, so this operation cannot regenerate a heading's summary or topic.
- Desktop's CJK postprocessing can suppress background runs, demote citation-first lines and takeaways
  that duplicate the section summary, and repair a passage split across pages. Native has no such
  section-wide pass. A model response that opts out of rewriting uses the native verbatim
  first-sentence fold, while Full still retains the complete unit.
- Native checks sentence count, length, the literal topic span, and evidence indices. Noun-phrase
  quality, faithfulness of the claim, essential math, and whether the cited text entails the
  takeaway remain model-dependent. Controlled-provider tests verify the contract without measuring
  real-model quality.

## Save results and resume

Folds and translations save one checked unit before invoking `onResult`. A canceled or failed run leaves earlier units on disk. Call the same action again to send only missing units. `savedFolds` and `savedTranslations` read the current provider's matching results without inference. Ask saves and reuses a completed turn for the same question, input, and history.

Cache keys include the document ID, task, provider, and input content and IDs. Fold keys also include the emitted prompt instructions and JSON reply shape, so changing those instructions invalidates older fold records. Changing a unit, the target language, or the dependent fold changes the matching key. Unchanged units can resume across document revisions. Before applying a callback result to the reader, check that the source revision is still current. Keep the reader's published layers and conversation records in its document store. The AI cache is in the caller-supplied app-private directory and contains source excerpts and generated text.

Run actions from a Swift `Task`, and call `cancel()` on that task to stop scheduling work and cancel the provider request. A response received after cancellation is discarded. The engine accepts one active action at a time per instance.

## Present the built-in views

Use `ModelSettingsView(settings:keychain:)` with a binding to the app's preferences. Recreate the engine when the saved model settings change. Cancel the previous action before switching engines.

Use `IntelligenceActionsView(engine:documentID:units:)` to present Fold, Translate, Ask, progress, and Cancel in a SwiftUI form. Supply the result closures to apply outputs to the reader and `onCitation` to navigate to the original sentence. Scope the view's identity to the selected document revision, passage selection, and engine configuration so its task and previews follow the current input.

## Run tests

```sh
swift test --package-path ios/Intelligence
TEXTFOLD_TEST_APPLE_MODEL=1 swift test --package-path ios/Intelligence --filter appleModelReadsTheFixture
```

The default suite uses controlled replies and an intercepted HTTPS transport. The opt-in test uses the local Apple Intelligence model on a supported Mac.
