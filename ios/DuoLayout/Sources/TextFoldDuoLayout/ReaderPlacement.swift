import CoreGraphics

public enum DuoReaderPane: String, Hashable, Sendable {
    case reader
    case evidence
    case notes
}

public enum DuoReaderPreference: String, Hashable, Sendable {
    case adaptive
    case singlePane
}

struct ReaderPlacement {
    let reader: CGRect
    let companion: CGRect
    let visibleCompanion: DuoReaderPane?
    var coversReader: Bool { visibleCompanion != nil && split == nil }

    enum Split: Equatable {
        case besideFold
        case belowFold
        case flat
    }

    let split: Split?

    init(
        size: CGSize,
        divisions: [CGRect] = [],
        occlusions: [CGRect] = [],
        permitsFlatSplit: Bool,
        preference: DuoReaderPreference = .adaptive,
        selection: DuoReaderPane? = nil,
        accessibilityText: Bool = false
    ) {
        let bounds = CGRect(origin: .zero, size: size)
        let divisions = divisions.compactMap { Division(frame: $0, in: bounds) }
        var pair: (CGRect, CGRect, Split)?

        if preference == .adaptive && selection != .reader && !accessibilityText {
            if let division = divisions.first, divisions.count == 1 {
                let (leading, trailing) = division.sides(in: bounds)
                pair = Self.pair(
                    leading, trailing, avoiding: occlusions,
                    kind: division.isVertical ? .besideFold : .belowFold
                )
            } else if divisions.isEmpty, permitsFlatSplit {
                pair = Self.flatPair(in: bounds, avoiding: occlusions)
            }
        }

        if let (primary, secondary, kind) = pair {
            reader = primary
            companion = secondary
            split = kind
        } else {
            let obstructions = occlusions + divisions.map(\.band)
            let single = Self.clearRectangles(in: bounds, avoiding: obstructions).max(by: Self.areaOrder) ?? .zero
            reader = single
            companion = single
            split = nil
        }

        switch selection {
        case .reader: visibleCompanion = nil
        case .evidence: visibleCompanion = .evidence
        case .notes: visibleCompanion = .notes
        case nil:
            visibleCompanion = split.map { $0 == .belowFold ? .notes : .evidence }
        }
    }

    private static func flatPair(in bounds: CGRect, avoiding occlusions: [CGRect]) -> (CGRect, CGRect, Split)? {
        // A short window can be the area left by the keyboard after it covers the fold.
        guard bounds.height >= 340 else { return nil }
        let gap: CGFloat = 1
        let width = (bounds.width - gap) * 0.54
        let height = (bounds.height - gap) * 0.53
        let beside = (
            CGRect(x: 0, y: 0, width: width, height: bounds.height),
            CGRect(x: width + gap, y: 0, width: bounds.width - width - gap, height: bounds.height)
        )
        let below = (
            CGRect(x: 0, y: 0, width: bounds.width, height: height),
            CGRect(x: 0, y: height + gap, width: bounds.width, height: bounds.height - height - gap)
        )

        let candidates = bounds.width >= bounds.height ? [beside, below] : [below, beside]
        for (reader, companion) in candidates {
            if let result = pair(reader, companion, avoiding: occlusions, kind: .flat) { return result }
        }
        return nil
    }

    private static func pair(
        _ reader: CGRect, _ companion: CGRect,
        avoiding occlusions: [CGRect], kind: Split
    ) -> (CGRect, CGRect, Split)? {
        guard
            let reader = clearRectangles(in: reader, avoiding: occlusions)
                .filter({ $0.width >= 300 && $0.height >= 260 }).max(by: areaOrder),
            let companion = clearRectangles(in: companion, avoiding: occlusions)
                .filter({ $0.width >= 270 && $0.height >= 228 }).max(by: areaOrder)
        else { return nil }
        return (reader, companion, kind)
    }

    private static func clearRectangles(in bounds: CGRect, avoiding regions: [CGRect]) -> [CGRect] {
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        return regions.reduce([bounds]) { candidates, region in
            candidates.flatMap { candidate in
                let intersection = candidate.intersection(region)
                guard !intersection.isNull else { return [candidate] }
                let crossesWidth = intersection.width > 0
                    || (region.width == 0 && intersection.minX > candidate.minX && intersection.maxX < candidate.maxX)
                let crossesHeight = intersection.height > 0
                    || (region.height == 0 && intersection.minY > candidate.minY && intersection.maxY < candidate.maxY)
                guard crossesWidth && crossesHeight else { return [candidate] }

                // Each candidate keeps the full span on one side of the obstruction.
                return [
                    CGRect(x: candidate.minX, y: candidate.minY,
                           width: candidate.width, height: intersection.minY - candidate.minY),
                    CGRect(x: candidate.minX, y: candidate.minY,
                           width: intersection.minX - candidate.minX, height: candidate.height),
                    CGRect(x: intersection.maxX, y: candidate.minY,
                           width: candidate.maxX - intersection.maxX, height: candidate.height),
                    CGRect(x: candidate.minX, y: intersection.maxY,
                           width: candidate.width, height: candidate.maxY - intersection.maxY)
                ].filter { $0.width > 0 && $0.height > 0 && $0 != candidate }
            }
        }
    }

    private static func areaOrder(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let leftArea = lhs.width * lhs.height
        let rightArea = rhs.width * rhs.height
        if leftArea != rightArea { return leftArea < rightArea }
        if lhs.minY != rhs.minY { return lhs.minY > rhs.minY }
        return lhs.minX > rhs.minX
    }

    private struct Division {
        let band: CGRect
        let isVertical: Bool

        init?(frame: CGRect, in bounds: CGRect) {
            guard !frame.isNull, !frame.isInfinite else { return nil }
            let overlap = frame.intersection(bounds)
            guard !overlap.isNull else { return nil }
            isVertical = frame.height > frame.width
            if isVertical, overlap.height > 0 {
                band = CGRect(x: overlap.minX, y: bounds.minY, width: overlap.width, height: bounds.height)
            } else if !isVertical, overlap.width > 0 {
                band = CGRect(x: bounds.minX, y: overlap.minY, width: bounds.width, height: overlap.height)
            } else {
                return nil
            }
        }

        func sides(in bounds: CGRect) -> (CGRect, CGRect) {
            if isVertical {
                return (
                    CGRect(x: 0, y: 0, width: band.minX, height: bounds.height),
                    CGRect(x: band.maxX, y: 0, width: bounds.width - band.maxX, height: bounds.height)
                )
            }
            return (
                CGRect(x: 0, y: 0, width: bounds.width, height: band.minY),
                CGRect(x: 0, y: band.maxY, width: bounds.width, height: bounds.height - band.maxY)
            )
        }
    }
}
