import ImageIO
import SwiftUI

public struct TextFoldNativeBlocksView: View {
    private let document: TextFoldNativeDocument
    private let asset: (String) -> Data?

    public init(document: TextFoldNativeDocument, asset: @escaping (String) -> Data? = { _ in nil }) {
        self.document = document
        self.asset = asset
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if !document.title.isEmpty {
                        Text(verbatim: document.title).font(.largeTitle).accessibilityAddTraits(.isHeader)
                    }
                    ForEach(document.blocks) { block in
                        TextFoldNativeBlockView(block: block, document: document, asset: asset) { anchor in
                            proxy.scrollTo(anchor, anchor: .top)
                        }
                        .id(block.anchor ?? "block-\(block.id)")
                    }
                }
                .padding()
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
            }
        }
    }
}

public struct TextFoldNativeBlockView: View {
    private let block: TextFoldNativeDocument.Block
    private let document: TextFoldNativeDocument
    private let tokens: [TextFoldNativeDocument.Token]?
    private let highlights: [(range: ClosedRange<Int>, style: TextFoldHighlight)]
    private let textSize: CGFloat?
    private let asset: (String) -> Data?
    private let onNavigate: (String) -> Void

    public init(
        block: TextFoldNativeDocument.Block, document: TextFoldNativeDocument,
        tokens: [TextFoldNativeDocument.Token]? = nil, highlights: [(range: ClosedRange<Int>, style: TextFoldHighlight)] = [],
        textSize: CGFloat? = nil, asset: @escaping (String) -> Data? = { _ in nil }, onNavigate: @escaping (String) -> Void = { _ in }
    ) {
        self.block = block
        self.document = document
        self.tokens = tokens
        self.highlights = highlights
        self.textSize = textSize
        self.asset = asset
        self.onNavigate = onNavigate
    }

    public var body: some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                if let anchor = TextFoldNativeDocument.anchor(from: url) {
                    onNavigate(anchor)
                    return .handled
                }
                return .systemAction
            })
            .accessibilityIdentifier(block.anchor ?? "block-\(block.id)")
    }

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case "h":
            if let section = block.sectionID.flatMap({ document.chunks[$0] }) {
                let number = Markup.parse(section.num ?? "").map(\.text).joined()
                let markup = section.html.flatMap { $0.isEmpty ? nil : $0 }.map(Markup.parse)
                    ?? [.text(section.title ?? "")]
                let title = document.inline(markup)
                let runs = number.isEmpty ? title : [InlineRun(value: .text(number + " "))] + title
                if !runs.isEmpty {
                    NativeInlineText(runs: runs)
                        .font((section.level ?? 2) <= 2 ? .title2 : .headline)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        case "u":
            if let unitID = block.unitID, let unit = document.units[unitID] {
                let marker = Markup.parse(unit.marker ?? "").map(\.text).joined()
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if !marker.isEmpty { Text(verbatim: marker).foregroundStyle(.secondary) }
                    NativeInlineText(runs: document.inline(tokens: tokens ?? unit.toks, unit: unitID, highlights: highlights),
                                     textSize: textSize)
                }
                .padding(.leading, CGFloat(min(8, max(0, unit.depth ?? 0))) * 12)
            }
        case "box":
            let title = block.record.title?.isEmpty == false ? block.record.title : block.record.kind?.capitalized
            NativeInlineText(runs: document.inline(Markup.parse(title ?? "")))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        case "box_end":
            EmptyView()
        default:
            VStack(alignment: .leading, spacing: 8) {
                if block.kind == "bib" {
                    Text("References").font(.headline).accessibilityAddTraits(.isHeader)
                }
                let parts = BlockContent.blocks(block.markup, document: document, displayEquations: block.kind == "eq")
                ForEach(parts.indices, id: \.self) { index in
                    NativeContentView(content: parts[index], document: document, asset: asset)
                }
                if parts.isEmpty, let fallback = block.record.text ?? block.record.title {
                    Text(verbatim: fallback)
                }
                if let captionID = block.record.cap, let caption = document.units[captionID] {
                    let label = block.record.label.flatMap { $0.isEmpty ? nil : $0 + " " }
                    let prefix = label.map { [InlineRun(value: .text($0), style: .bold)] } ?? []
                    NativeInlineText(runs: prefix + document.inline(tokens: caption.toks, unit: captionID))
                        .font(.subheadline)
                } else if let label = block.record.label, !label.isEmpty {
                    Text(verbatim: label).font(.subheadline.bold())
                }
            }
        }
    }
}

struct NativeContentView: View {
    let content: BlockContent
    let document: TextFoldNativeDocument
    let asset: (String) -> Data?

    @ViewBuilder
    var body: some View {
        switch content {
        case .prose(let runs):
            NativeInlineText(runs: runs)
        case .table(let table):
            NativeTableView(table: table, document: document, asset: asset)
        case .image(let source, let label):
            NativePicture(source: source, label: label, asset: asset)
        case .equation(let formula):
            ScrollView(.horizontal) {
                NativeInlineText(runs: [InlineRun(value: .math(formula))], displayMath: true)
                    .fixedSize()
                    .padding(.vertical, 4)
            }
        case .diagram(let chart):
            FlowchartView(chart: chart)
        case .code(let source):
            code(source)
        case .source(let title, let source):
            DisclosureGroup {
                code(source)
            } label: {
                Text(verbatim: title)
            }
        case .rule:
            Divider()
        }
    }

    private func code(_ source: String) -> some View {
        ScrollView(.horizontal) {
            Text(verbatim: source)
                .font(.system(.callout, design: .monospaced))
                .fixedSize()
                .padding(12)
        }
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Source code")
    }
}

// Each mounted paragraph retains one composition. Flexing the scroll layout during
// a pinch changes its width and opacity without changing its runs or math images.
final class InlineTextCache {
    struct Inputs: Equatable {
        let runs: [InlineRun]
        let textSize: CGFloat?
        let mathSize: CGFloat
        let displayMath: Bool
        let displayScale: CGFloat
        let colorScheme: ColorScheme
    }

    private var last: (inputs: Inputs, text: Text)?

    func text(for inputs: Inputs, compose: () -> Text) -> Text {
        if let last, last.inputs == inputs { return last.text }
        let text = compose()
        last = (inputs, text)
        return text
    }
}

struct NativeInlineText: View {
    let runs: [InlineRun]
    var displayMath = false
    var textSize: CGFloat?

    @ScaledMetric(relativeTo: .body) private var defaultMathSize = 17.0

    private var mathSize: CGFloat { textSize ?? defaultMathSize }
    private var codeFont: Font {
        textSize.map { .system(size: $0, design: .monospaced) } ?? .system(.body, design: .monospaced)
    }
    private var scriptFont: Font { textSize.map { .system(size: $0 * 0.67, design: .serif) } ?? .caption2 }
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    @State private var cache = InlineTextCache()

    var body: some View {
        cache.text(for: .init(runs: runs, textSize: textSize, mathSize: mathSize, displayMath: displayMath,
                              displayScale: displayScale, colorScheme: colorScheme), compose: compose)
    }

    private func compose() -> Text {
        var text = Text(verbatim: "")
        var pending = ""
        var style: InlineRun.Style = []
        var url: URL?
        var highlight: TextFoldHighlight?
        func flush() {
            guard !pending.isEmpty else { return }
            let run = InlineRun(value: .text(pending), style: style, url: url, highlight: highlight)
            text = Text("\(text)\(styled(run))")
            pending.removeAll(keepingCapacity: true)
        }
        for run in runs {
            if case .text(let value) = run.value {
                if style != run.style || url != run.url || highlight != run.highlight { flush() }
                style = run.style
                url = run.url
                highlight = run.highlight
                pending += value
            } else {
                flush()
                text = Text("\(text)\(styled(run))")
            }
        }
        flush()
        return text
    }

    private func styled(_ run: InlineRun) -> Text {
        var text: Text
        let fill = run.highlight?.fill(dark: colorScheme == .dark)
        switch run.value {
        case .text(let value):
            var attributed = AttributedString(value)
            attributed.link = run.url
            attributed.backgroundColor = fill.map { Color(cgColor: $0) }
            text = Text(attributed)
        case .math(let formula):
            if let url = run.url {
                var attributed = AttributedString(formula.source)
                attributed.link = url
                attributed.backgroundColor = fill.map { Color(cgColor: $0) }
                text = Text(attributed)
            } else {
                text = drawing(formula, fill: fill)
            }
        }
        if run.style.contains(.bold) { text = text.bold() }
        if run.style.contains(.italic) { text = text.italic() }
        if run.style.contains(.code) { text = text.font(codeFont) }
        if run.style.contains(.underline) { text = text.underline() }
        if run.style.contains(.strike) { text = text.strikethrough() }
        if run.style.contains(.superscript) { text = text.font(scriptFont).baselineOffset(mathSize * 0.35) }
        if run.style.contains(.lowered) { text = text.font(scriptFont).baselineOffset(-mathSize * 0.2) }
        return text
    }

    private func drawing(_ formula: MathFormula, fill: CGColor?) -> Text {
        if let expression = formula.expression {
            let drawing = MathDrawing(expression, size: mathSize * (displayMath ? 1.3 : 1))
            if let image = drawing.image(scale: displayScale, lightInk: colorScheme == .dark, fill: fill) {
                let label = Text(verbatim: expression.spoken)
                return Text(Image(image, scale: displayScale, label: label))
                    .baselineOffset(-drawing.descent - 1)
            }
        }
        var fallback = AttributedString(formula.source)
        fallback.backgroundColor = fill.map { Color(cgColor: $0) }
        return Text(fallback).font(codeFont)
    }
}

private struct NativePicture: View {
    let source: String
    let label: String
    let asset: (String) -> Data?

    var body: some View {
        if let image = RasterPicture.image(data: RasterPicture.embedded(source) ?? asset(source)) {
            Image(image, scale: 1, label: label.isEmpty ? Text("Figure") : Text(verbatim: label))
                .resizable()
                .scaledToFit()
                .frame(maxWidth: CGFloat(image.width))
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label("Image unavailable", systemImage: "photo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !label.isEmpty {
                    Text(verbatim: label)
                } else if !source.isEmpty, !source.lowercased().hasPrefix("data:") {
                    Text(verbatim: source)
                }
            }
        }
    }
}

enum RasterPicture {
    static func embedded(_ source: String) -> Data? {
        guard let comma = source.firstIndex(of: ",") else { return nil }
        let types: Set<String> = ["png", "jpeg", "jpg", "gif", "webp", "tiff", "bmp", "heic"]
        let header = source[..<comma].lowercased()
        guard header.hasPrefix("data:image/"), header.hasSuffix(";base64"),
              types.contains(String(header.dropFirst(11).dropLast(7))) else { return nil }
        return Data(base64Encoded: String(source[source.index(after: comma)...]))
    }

    static func image(data: Data?) -> CGImage? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2400,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
