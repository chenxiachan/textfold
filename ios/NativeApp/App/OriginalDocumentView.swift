import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct OriginalDocumentView: View {
    let url: URL
    let location: NativeDocument.PageLocation?

    @State private var preview: Preview?
    @State private var failure: String?

    private enum Preview {
        case image(UIImage), text(String)
    }

    var body: some View {
        if url.pathExtension.lowercased() == "pdf" {
            OriginalPDF(url: url, location: location)
        } else {
            Group {
                switch preview {
                case .image(let image):
                    Image(uiImage: image).resizable().scaledToFit()
                        .accessibilityLabel(url.lastPathComponent).padding(12)
                case .text(let content):
                    ScrollView {
                        Text(content).font(.system(.body, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                case nil:
                    if let failure {
                        ContentUnavailableView("Can’t preview original", systemImage: "doc",
                                               description: Text(failure))
                    } else { ProgressView() }
                }
            }
            .task(id: url) {
                do {
                    if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                        guard let image = UIImage(contentsOfFile: url.path) else { throw NativeError.invalidDocument }
                        preview = .image(image)
                    } else {
                        preview = .text(try String(contentsOf: url, encoding: .utf8))
                    }
                } catch { failure = "Export the original file to open it in another app." }
            }
        }
    }
}

private struct OriginalPDF: UIViewRepresentable {
    let url: URL
    let location: NativeDocument.PageLocation?

    func makeUIView(context: Context) -> PDFView {
        let pdf = PDFView()
        pdf.autoScales = true
        pdf.displayMode = .singlePageContinuous
        return pdf
    }

    func updateUIView(_ view: PDFView, context: Context) {
        let newDocument = view.document?.documentURL != url
        if newDocument { view.document = PDFDocument(url: url) }
        guard newDocument || context.coordinator.location != location else { return }
        context.coordinator.location = location
        for mark in context.coordinator.marks { mark.page?.removeAnnotation(mark) }
        context.coordinator.marks.removeAll()
        guard let location, location.page > 0, let page = view.document?.page(at: location.page - 1) else { return }
        view.go(to: page)
        guard page.rotation == 0 else { return }
        let bounds = page.bounds(for: view.displayBox)
        for box in location.boxes ?? [] {
            guard box.count == 4, box.allSatisfy({ (0...1).contains($0) }), box[2] > box[0], box[3] > box[1] else { continue }
            let rect = CGRect(x: bounds.minX + box[0] * bounds.width, y: bounds.maxY - box[3] * bounds.height,
                              width: (box[2] - box[0]) * bounds.width, height: (box[3] - box[1]) * bounds.height)
            let mark = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
            mark.interiorColor = UIColor.systemYellow.withAlphaComponent(0.22)
            mark.color = .clear
            page.addAnnotation(mark)
            context.coordinator.marks.append(mark)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    class Coordinator {
        var location: NativeDocument.PageLocation?
        var marks: [PDFAnnotation] = []
    }
}
