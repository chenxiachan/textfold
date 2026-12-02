#if os(iOS)
import SwiftUI

/// Places a document reader and its related content in the current window's usable regions.
public struct DuoReaderLayout<Reader: View, Evidence: View, Notes: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Binding private var selection: DuoReaderPane?

    private let preference: DuoReaderPreference
    private let reader: Reader
    private let evidence: () -> Evidence
    private let notes: () -> Notes

    /// A nil selection follows the layout. An explicit selection survives resize and rotation.
    public init(
        selection: Binding<DuoReaderPane?>,
        preference: DuoReaderPreference = .adaptive,
        @ViewBuilder reader: () -> Reader,
        @ViewBuilder evidence: @escaping () -> Evidence,
        @ViewBuilder notes: @escaping () -> Notes
    ) {
        _selection = selection
        self.preference = preference
        self.reader = reader()
        self.evidence = evidence
        self.notes = notes
    }

    public var body: some View {
        GeometryReader { geometry in
            if #available(iOS 27.1, *) {
                let placement = placement(
                    in: geometry.size,
                    divisions: geometry.reservedRegions(kind: .division).map(\.frame),
                    occlusions: geometry.reservedRegions(kind: .occlusion).map(\.frame)
                )
                ArrangementView {
                    readerPane(placement)
                } secondary: {
                    companionPane(placement)
                }
                .arrangementViewStyle(ReaderArrangement(layout: PaneLayout(size: geometry.size, placement: placement)))
            } else {
                let placement = placement(in: geometry.size)
                let layout = PaneLayout(size: geometry.size, placement: placement)
                layout {
                    readerPane(placement)
                    companionPane(placement)
                }
            }
        }
        .toolbar {
            if #available(iOS 27.0, *) {
                ToolbarItem(placement: .primaryAction) { paneMenu }
                    .visibilityPriority(.high)
            } else {
                ToolbarItem(placement: .primaryAction) { paneMenu }
            }
        }
    }

    private var paneMenu: some View {
        Menu {
            Picker("Reader panels", selection: $selection) {
                Label("Automatic", systemImage: "rectangle.split.2x1").tag(nil as DuoReaderPane?)
                Label("Reader", systemImage: "book").tag(DuoReaderPane.reader as DuoReaderPane?)
                Label("Evidence", systemImage: "doc.text").tag(DuoReaderPane.evidence as DuoReaderPane?)
                Label("Notes", systemImage: "note.text").tag(DuoReaderPane.notes as DuoReaderPane?)
            }
        } label: {
            Label("Reader panels", systemImage: "rectangle.split.2x1")
        }
    }

    private func placement(in size: CGSize, divisions: [CGRect] = [], occlusions: [CGRect] = []) -> ReaderPlacement {
        ReaderPlacement(
            size: size, divisions: divisions, occlusions: occlusions,
            permitsFlatSplit: horizontalSizeClass == .regular,
            preference: preference, selection: selection, accessibilityText: typeSize.isAccessibilitySize
        )
    }

    private func readerPane(_ placement: ReaderPlacement) -> some View {
        reader
            .paneFrame(placement.reader)
            .opacity(placement.coversReader ? 0 : 1)
            .allowsHitTesting(!placement.coversReader && !placement.reader.isEmpty)
            .accessibilityHidden(placement.coversReader || placement.reader.isEmpty)
    }

    private func companionPane(_ placement: ReaderPlacement) -> some View {
        ZStack {
            switch placement.visibleCompanion {
            case .evidence: evidence()
            case .notes: notes()
            default: EmptyView()
            }
        }
        .paneFrame(placement.companion)
        .allowsHitTesting(placement.visibleCompanion != nil && !placement.companion.isEmpty)
        .accessibilityHidden(placement.visibleCompanion == nil || placement.companion.isEmpty)
    }
}

@available(iOS 27.1, *)
private struct ReaderArrangement: ArrangementViewStyle {
    let layout: PaneLayout

    func makeBody(configuration: Configuration) -> some View {
        layout {
            configuration.primary
            configuration.secondary
        }
    }
}

private struct PaneLayout: Layout {
    let size: CGSize
    let placement: ReaderPlacement

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (pane, frame) in zip(subviews, [placement.reader, placement.companion]) {
            pane.place(
                at: CGPoint(x: bounds.minX + frame.midX, y: bounds.minY + frame.midY),
                anchor: .center,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }
}

private extension View {
    func paneFrame(_ frame: CGRect) -> some View {
        self
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(width: frame.width, height: frame.height)
            .clipped()
            .contentShape(Rectangle())
    }
}
#endif
