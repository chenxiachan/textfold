import CoreText
import SwiftUI
import UIKit

struct ReadingWordMorphView<Fallback: View>: View {
    let from: String
    let to: String
    let width: CGFloat
    let font: UIFont
    let lineSpacing: CGFloat
    let progress: Double
    @ViewBuilder let fallback: (Double) -> Fallback

    @Environment(\.colorScheme) private var colorScheme
    @State private var cached: CachedLayout?

    private struct Inputs: Equatable {
        let from: String
        let to: String
        let width: CGFloat
        let font: UIFont
        let lineSpacing: CGFloat
    }

    private struct CachedLayout {
        let inputs: Inputs
        let layout: ReadingWordMorph?
    }

    var body: some View {
        let inputs = Inputs(from: from, to: to, width: width, font: font, lineSpacing: lineSpacing)
        let fraction = min(1, max(0, progress))
        Group {
            if let cached, cached.inputs == inputs, let layout = cached.layout {
                Canvas { context, size in
                    context.withCGContext { graphics in
                        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
                        graphics.setFillColor(UIColor.label.resolvedColor(
                            with: UITraitCollection(userInterfaceStyle: style)
                        ).cgColor)
                        graphics.translateBy(x: 0, y: size.height)
                        graphics.scaleBy(x: 1, y: -1)
                        layout.draw(in: graphics, height: size.height, progress: fraction)
                    }
                }
                .frame(width: width, height: layout.height(at: fraction))
                .clipped()
            } else {
                fallback(fraction)
            }
        }
        .onChange(of: inputs, initial: true) { _, value in
            cached = CachedLayout(inputs: value, layout: ReadingWordMorph(
                from: value.from, to: value.to, width: value.width,
                font: value.font, lineSpacing: value.lineSpacing
            ))
        }
    }
}

struct ReadingWordMorph {
    struct Word {
        let text: String
        let origin: CGPoint
        let runs: [CTRun]
        let runX: CGFloat
    }

    struct Endpoint {
        let words: [Word]
        let height: CGFloat

        private static let wordIndex = NSAttributedString.Key("TextFoldWordIndex")
        private static let nonWhitespace = try! NSRegularExpression(pattern: #"\S+"#)

        init?(_ text: String, width: CGFloat, font: UIFont, lineSpacing: CGFloat) {
            guard width.isFinite, width > 0, font.pointSize.isFinite, font.pointSize > 0,
                  lineSpacing.isFinite, lineSpacing >= 0, text.utf16.prefix(8_193).count <= 8_192 else { return nil }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = lineSpacing
            paragraph.alignment = .natural
            let source = text as NSString
            let range = NSRange(location: 0, length: source.length)
            let matches = Self.nonWhitespace.matches(in: text, range: range)
            guard !matches.isEmpty, matches.count <= 300 else { return nil }

            let attributed = NSMutableAttributedString(string: text, attributes: [
                .font: font,
                .paragraphStyle: paragraph,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
            ])
            for (index, match) in matches.enumerated() {
                attributed.addAttribute(Self.wordIndex, value: NSNumber(value: index), range: match.range)
            }

            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let frameRange = CFRange(location: 0, length: 0)
            let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 32_768), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, frameRange, path, nil)
            guard CTFrameGetVisibleStringRange(frame).length == source.length,
                  let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty, lines.count <= 100 else { return nil }
            var origins = Array(repeating: CGPoint.zero, count: lines.count)
            CTFrameGetLineOrigins(frame, frameRange, &origins)

            var lastDescent: CGFloat = 0
            var firstAscent: CGFloat = 0
            CTLineGetTypographicBounds(lines[0], &firstAscent, nil, nil)
            CTLineGetTypographicBounds(lines[lines.count - 1], nil, &lastDescent, nil)
            let top = origins[0].y + firstAscent
            height = ceil(top - origins[lines.count - 1].y + lastDescent)

            var wordRuns = Array(repeating: [CTRun](), count: matches.count)
            var wordLines = Array<Int?>(repeating: nil, count: matches.count)
            for (lineIndex, line) in lines.enumerated() {
                guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return nil }
                for run in runs {
                    let attributes = CTRunGetAttributes(run) as NSDictionary
                    guard let index = (attributes[Self.wordIndex.rawValue] as? NSNumber)?.intValue else { continue }
                    // A word broken across lines stays in the full-text fallback.
                    guard wordLines[index] == nil || wordLines[index] == lineIndex else { return nil }
                    wordLines[index] = lineIndex
                    if CTRunGetGlyphCount(run) > 0 {
                        wordRuns[index].append(run)
                    }
                }
            }

            var words: [Word] = []
            for (index, match) in matches.enumerated() {
                guard let line = wordLines[index], !wordRuns[index].isEmpty else { return nil }
                let runs = wordRuns[index]
                let x = runs.reduce(CGFloat.infinity) { current, run in
                    var position = CGPoint.zero
                    CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
                    return min(current, position.x)
                }
                words.append(Word(text: source.substring(with: match.range),
                                  origin: CGPoint(x: origins[line].x + x, y: top - origins[line].y),
                                  runs: runs, runX: x))
            }
            self.words = words
        }
    }

    struct Track: Equatable {
        let source: Int?
        let destination: Int?

        func opacity(at progress: Double) -> Double {
            if source == nil { return progress * progress }
            if destination == nil { return (1 - progress) * (1 - progress) }
            return 1
        }
    }

    let source: Endpoint
    let destination: Endpoint
    let tracks: [Track]

    init?(from: String, to: String, width: CGFloat, font: UIFont, lineSpacing: CGFloat) {
        guard let source = Endpoint(from, width: width, font: font, lineSpacing: lineSpacing),
              let destination = Endpoint(to, width: width, font: font, lineSpacing: lineSpacing) else { return nil }
        self.source = source
        self.destination = destination
        tracks = Self.match(source.words.map(\.text), destination.words.map(\.text))
    }

    static func match(_ source: [String], _ destination: [String]) -> [Track] {
        var remaining: [String: [Int]] = [:]
        for index in source.indices.reversed() {
            remaining[source[index], default: []].append(index)
        }
        var matched = Set<Int>()
        let tracks = destination.enumerated().map { index, word in
            let earlier = remaining[word]?.popLast()
            if let earlier { matched.insert(earlier) }
            return Track(source: earlier, destination: index)
        }
        return source.indices.filter { !matched.contains($0) }.map { Track(source: $0, destination: nil) } + tracks
    }

    func height(at progress: Double) -> CGFloat {
        interpolate(source.height, destination.height, progress)
    }

    func origin(for track: Track, at progress: Double) -> CGPoint {
        let from = track.source.map { source.words[$0].origin }
        let to = track.destination.map { destination.words[$0].origin }
        switch (from, to) {
        case let (from?, to?):
            return CGPoint(x: interpolate(from.x, to.x, progress), y: interpolate(from.y, to.y, progress))
        case let (from?, nil):
            return CGPoint(x: from.x, y: from.y - 3 * progress)
        case let (nil, to?):
            return CGPoint(x: to.x, y: to.y + 3 * (1 - progress))
        case (nil, nil):
            return .zero
        }
    }

    func draw(in context: CGContext, height: CGFloat, progress: Double) {
        for track in tracks {
            let opacity = track.opacity(at: progress)
            guard opacity > 0 else { continue }
            let word: Word
            if let index = track.destination, track.source == nil || progress >= 0.5 {
                word = destination.words[index]
            } else if let index = track.source {
                word = source.words[index]
            } else {
                continue
            }
            let position = origin(for: track, at: progress)
            context.setAlpha(opacity)
            for run in word.runs {
                context.textMatrix = .identity
                context.textPosition = CGPoint(x: position.x - word.runX, y: height - position.y)
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
            }
        }
    }

    private func interpolate(_ from: CGFloat, _ to: CGFloat, _ progress: Double) -> CGFloat {
        from + (to - from) * progress
    }
}
