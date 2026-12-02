import SwiftUI

struct NativePinchAnchor {
    let id: String
    let y: CGFloat
    let fraction: CGFloat

    init?(at point: CGPoint, frames: [String: CGRect], fallback: String?) {
        func distance(to frame: CGRect) -> CGFloat {
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            return dx * dx + dy * dy
        }

        let nearest = frames.filter { $0.value.height > 0 }.min { lhs, rhs in
            let left = distance(to: lhs.value)
            let right = distance(to: rhs.value)
            return left == right ? lhs.key < rhs.key : left < right
        }
        guard let id = nearest?.key ?? fallback else { return nil }
        self.id = id
        if let frame = nearest?.value {
            y = min(frame.maxY, max(frame.minY, point.y))
            fraction = min(1, max(0, (point.y - frame.minY) / frame.height))
        } else {
            y = point.y
            fraction = 0.5
        }
    }

    func displacement(top: CGFloat, height: CGFloat) -> CGFloat {
        top + height * fraction - y
    }
}

struct NativePinchFrame: Equatable {
    let viewport: CGRect
    let contentY: CGFloat
}

struct NativePinchFrames: PreferenceKey {
    static let space = "native-reader-pinch"
    static let contentSpace = "native-reader-pinch-content"
    static let defaultValue: [String: NativePinchFrame] = [:]

    static func reduce(value: inout [String: NativePinchFrame], nextValue: () -> [String: NativePinchFrame]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newer in newer })
    }
}

extension View {
    func nativePinchFrame(_ id: String) -> some View {
        background {
            GeometryReader { geometry in
                let frame = NativePinchFrame(viewport: geometry.frame(in: .named(NativePinchFrames.space)),
                                             contentY: geometry.frame(in: .named(NativePinchFrames.contentSpace)).minY)
                Color.clear.preference(key: NativePinchFrames.self, value: [id: frame])
            }
            .allowsHitTesting(false)
        }
    }
}

@MainActor
final class NativePinchScroll {
    weak var passage: UIScrollView?
    weak var topic: UIScrollView?
    private var passageFrames: [String: NativePinchFrame] = [:]
    private var topicFrames: [String: NativePinchFrame] = [:]
    private var topicViewport = CGRect.zero
    var topicOffsets: [Bool: CGPoint] = [:]
    var isPinching = false
    private weak var anchoredScroll: UIScrollView?
    private var contentOriginY: CGFloat = 0
    var anchor: NativePinchAnchor? {
        didSet { anchoredScroll = nil }
    }

    private func alignCoordinates(_ frame: NativePinchFrame, in scroll: UIScrollView) {
        anchoredScroll = scroll
        contentOriginY = scroll.contentOffset.y + frame.viewport.minY - frame.contentY
    }

    func begin(at point: CGPoint, fallback: String?, topic: Bool) {
        isPinching = true
        let frames = topic ? topicFrames : passageFrames
        anchor = NativePinchAnchor(at: point, frames: frames.mapValues(\.viewport), fallback: fallback)
        if let anchor, let frame = frames[anchor.id], let scroll = topic ? self.topic : passage {
            alignCoordinates(frame, in: scroll)
        }
    }

    func holdSelected(_ id: String?) {
        guard let id, let measured = passageFrames[id], let passage,
              measured.viewport.maxY > 0, measured.viewport.minY < passage.bounds.height else { anchor = nil; return }
        let frame = measured.viewport
        anchor = NativePinchAnchor(at: CGPoint(x: frame.midX, y: max(0, frame.minY)), frames: [id: frame], fallback: id)
        alignCoordinates(measured, in: passage)
    }

    func topicDidScroll() {
        if !isPinching { anchor = nil }
    }

    func topicContains(_ id: String) -> Bool {
        guard let frame = topicFrames[id] else { return false }
        return topicViewport.intersects(frame.viewport)
    }

    func update(_ frames: [String: NativePinchFrame], topic isTopic: Bool) {
        if isTopic {
            topicFrames = frames
            if let topic { topicViewport = CGRect(origin: .zero, size: topic.bounds.size) }
        } else {
            passageFrames = frames
        }
        guard let anchor, let frame = frames[anchor.id],
              let scroll = isTopic ? topic : passage, scroll.window != nil else { return }
        // A preference can arrive after UIKit has already applied the previous correction.
        // Target a position in the document instead of adding that correction again.
        if anchoredScroll !== scroll { alignCoordinates(frame, in: scroll) }
        let minY = -scroll.adjustedContentInset.top
        let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let y = min(maxY, max(minY, contentOriginY + anchor.displacement(top: frame.contentY, height: frame.viewport.height)))
        if abs(y - scroll.contentOffset.y) >= 0.5 {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        }
    }
}

struct NativePinchScrollProbe: UIViewRepresentable {
    let attach: (UIScrollView) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.attach = attach
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        var attach: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView {
                    // Two-finger translation otherwise competes with the focal-point correction.
                    scroll.panGestureRecognizer.maximumNumberOfTouches = 1
                    attach?(scroll)
                    return
                }
                ancestor = view.superview
            }
        }
    }
}

/// A nil value selects the formatted crossfade. Cache that decision as well as plain text.
final class MotionTextCache {
    private struct Key: Hashable {
        let unit: String
        let level: ReadingLevel
    }
    private var entries: [Key: String?] = [:]

    func text(_ unit: String, at level: ReadingLevel, resolve: () -> String?) -> String? {
        let key = Key(unit: unit, level: level)
        if let cached = entries[key] { return cached }
        let result = resolve()
        entries.updateValue(result, forKey: key)
        return result
    }

    func clear() { entries.removeAll(keepingCapacity: true) }
}

struct NativeLevelMotion {
    let from: ReadingLevel
    let to: ReadingLevel
    let initial: Double
    let final: Double
    let duration: Double
    var start = Date()

    func levelPosition(at date: Date) -> Double {
        Double(from.rawValue) + Double(to.rawValue - from.rawValue) * progress(at: date)
    }

    func progress(at date: Date) -> Double {
        let t = min(1, max(0, date.timeIntervalSince(start) / duration))
        return initial + (final - initial) * t * t * (3 - 2 * t)
    }
}

@Observable
final class ReadingPinchState {
    private(set) var isActive = false
    private(set) var preview: NativeReadingPinch?

    func update(_ value: NativeReadingPinch) {
        if !isActive { isActive = true }
        preview = value
    }

    func end() {
        isActive = false
        preview = nil
    }
}

// Only passage bodies observe each gesture sample. The library, toolbar and scroll container
// need to know when a gesture begins or ends.
struct ReadingPinchContent<Content: View>: View {
    let gesture: ReadingPinchState
    @ViewBuilder let content: (NativeReadingPinch?) -> Content

    var body: some View { content(gesture.preview) }
}

struct NativeReadingPinch {
    private let start: ReadingLevel
    let nearest: ReadingLevel
    let depth: Double

    init(from start: ReadingLevel, magnification: Double) {
        self.start = start
        let offset = magnification.isFinite && magnification > 0 ? log(magnification) : 0
        // Measure from touch-down so reversing the same gesture retraces its preview.
        // The first 10% of spread is neutral. Doubling the span completes one step.
        let neutral = log(1.1)
        let travel = min(1, max(0, (abs(offset) - neutral) / (log(2.0) - neutral)))
        let progress = travel * travel * (3 - 2 * travel)
        depth = Self.clamp(Double(start.rawValue) + (offset < 0 ? -progress : progress))
        nearest = ReadingLevel(rawValue: Int((depth - Double(start.rawValue)).rounded()) + start.rawValue) ?? start
    }

    var lower: ReadingLevel { ReadingLevel(rawValue: Int(depth.rounded(.down))) ?? start }
    var upper: ReadingLevel { ReadingLevel(rawValue: Int(depth.rounded(.up))) ?? start }
    var fraction: Double { depth - Double(lower.rawValue) }
    // Topic has a separate scroll view. Keep it out of passage reflow until the fingers lift.
    var passageLevel: ReadingLevel { lower == .topic ? .takeaway : lower }

    private static func clamp(_ depth: Double) -> Double {
        min(Double(ReadingLevel.full.rawValue), max(Double(ReadingLevel.topic.rawValue), depth))
    }
}

struct ReadingLevelBlend: Layout {
    let progress: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lower = subviews[0].sizeThatFits(proposal)
        let upper = subviews[1].sizeThatFits(proposal)
        return CGSize(width: max(lower.width, upper.width),
                      height: lower.height + (upper.height - lower.height) * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
        }
    }
}
