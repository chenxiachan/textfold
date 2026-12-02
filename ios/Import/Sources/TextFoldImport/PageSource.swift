import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Vision

struct SourceLocation {
    let page: Int
    let boxes: [CGRect]

    var json: [String: Any] {
        ["page": page, "boxes": boxes.map { [$0.minX, $0.minY, $0.maxX, $0.maxY] }]
    }
}

enum PageSource {
    private static let rasterLimit: CGFloat = 2_400
    private static let normalized = CGRect(x: 0, y: 0, width: 1, height: 1)

    static func pdf(_ data: Data, title: String) throws -> ImportSource {
        guard let doc = PDFDocument(data: data) else { throw TextFoldImportError.invalidPDF }
        guard !doc.isLocked else { throw TextFoldImportError.lockedPDF }
        guard doc.pageCount > 0 else { throw TextFoldImportError.invalidPDF }
        var content: [Element] = []
        for index in 0..<doc.pageCount {
            let blocks: [Element] = try autoreleasepool {
                guard let page = doc.page(at: index), let reference = page.pageRef else { throw TextFoldImportError.invalidPDF }
                let canvas = canvasSize(reference)
                guard canvas.width > 0, canvas.height > 0 else { throw TextFoldImportError.invalidPDF }
                let number = index + 1
                if let text = page.string?.trimmed, text.contains(where: { !$0.isWhitespace && $0 != "\u{FFFD}" }) {
                    let lines = pdfLines(on: page, reference: reference, canvas: canvas)
                    if !lines.isEmpty { return paragraphs(lines, page: number) }
                    return [Element("p", children: [.text(text)])]
                }
                guard let image = rasterize(reference, canvas: canvas) else {
                    throw TextFoldImportError.recognitionFailed(page: number)
                }
                return paragraphs(try recognize(image, page: number), page: number)
            }
            if !blocks.isEmpty {
                if doc.pageCount > 1 {
                    content.append(Element("h2", attributes: ["id": "page-\(index + 1)"],
                                           children: [.text("Page \(index + 1)")]))
                }
                content.append(contentsOf: blocks)
            }
        }
        let meta = doc.documentAttributes ?? [:]
        let pdfTitle = (meta[PDFDocumentAttribute.titleAttribute] as? String)?.trimmed ?? ""
        let author = (meta[PDFDocumentAttribute.authorAttribute] as? String)?.trimmed ?? ""
        return ImportSource(title: pdfTitle.isEmpty ? title : pdfTitle,
                            elements: content, authors: author.isEmpty ? [] : [author])
    }

    static func image(_ data: Data, title: String) throws -> ImportSource {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            throw TextFoldImportError.invalidImage
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(rasterLimit),
        ]
        var content: [Element] = []
        let pages = CGImageSourceGetType(source) as String? == "public.tiff" ? CGImageSourceGetCount(source) : 1
        for index in 0..<pages {
            let blocks: [Element] = try autoreleasepool {
                guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                    throw TextFoldImportError.invalidImage
                }
                return paragraphs(try recognize(bitmap, page: index + 1), page: index + 1)
            }
            content.append(contentsOf: blocks)
        }
        return ImportSource(title: title, elements: content)
    }

    private struct Line {
        let text: String
        let box: CGRect
    }

    private static func canvasSize(_ page: CGPDFPage) -> CGSize {
        let crop = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox)).size
        let upright = page.rotationAngle % 180 == 0
        return upright ? crop : CGSize(width: crop.height, height: crop.width)
    }

    private static func topLeft(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height).intersection(normalized)
    }

    private static func pdfLines(on page: PDFPage, reference: CGPDFPage, canvas: CGSize) -> [Line] {
        guard page.numberOfCharacters > 0,
              let selection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)) else { return [] }
        let transform = reference.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: canvas),
                                                      rotate: 0, preserveAspectRatio: false)
        return selection.selectionsByLine().compactMap { line in
            guard let text = line.string?.trimmed, !text.isEmpty else { return nil }
            let rect = line.bounds(for: page).applying(transform)
            let box = topLeft(CGRect(x: rect.minX / canvas.width, y: rect.minY / canvas.height,
                                     width: rect.width / canvas.width, height: rect.height / canvas.height))
            return Line(text: text, box: box)
        }
    }

    private static func rasterize(_ page: CGPDFPage, canvas: CGSize) -> CGImage? {
        let scale = min(4, rasterLimit / max(canvas.width, canvas.height))
        let width = max(1, Int((canvas.width * scale).rounded()))
        let height = max(1, Int((canvas.height * scale).rounded()))
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(target)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: false))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private static func recognize(_ image: CGImage, page: Int) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            throw TextFoldImportError.recognitionFailed(page: page)
        }
        return (request.results ?? []).compactMap { result in
            guard let text = result.topCandidates(1).first?.string.trimmed, !text.isEmpty else { return nil }
            return Line(text: text, box: topLeft(result.boundingBox))
        }
    }

    private static func paragraphs(_ lines: [Line], page: Int) -> [Element] {
        var output: [Element] = []
        for column in readingOrder(lines) {
            var group: [Line] = []
            func flush() {
                guard !group.isEmpty else { return }
                let text = group.map(\.text).joined(separator: " ")
                let boxes = group.map(\.box).filter { !$0.isNull && !$0.isEmpty }
                let location = boxes.isEmpty ? nil : SourceLocation(page: page, boxes: boxes)
                output.append(Element("p", children: [.text(text)], location: location))
                group = []
            }
            for line in column {
                if let last = group.last {
                    let height = max(last.box.height, line.box.height)
                    let gap = line.box.minY - last.box.maxY
                    if line.box.isEmpty || last.box.isEmpty || gap > height * 0.85 || gap < -height * 0.55
                        || abs(line.box.minX - last.box.minX) > 0.045 {
                        flush()
                    }
                }
                group.append(line)
            }
            flush()
        }
        return output
    }

    private static func readingOrder(_ lines: [Line]) -> [[Line]] {
        guard lines.allSatisfy({ !$0.box.isNull && !$0.box.isEmpty }) else {
            // PDFKit still has text, even when it supplied no usable rectangles.
            return lines.map { [$0] }
        }
        let sorted = lines.sorted {
            if $0.box.minY == $1.box.minY { return $0.box.minX < $1.box.minX }
            return $0.box.minY < $1.box.minY
        }
        // Detect two columns only when the left and right text overlap vertically and leave a visible gutter.
        let middle: CGFloat = 0.5
        let left = sorted.filter { $0.box.maxX < middle - 0.01 }
        let right = sorted.filter { $0.box.minX > middle + 0.01 }
        guard left.count >= 2, right.count >= 2,
              let leftStart = left.first?.box.minY, let leftEnd = left.last?.box.maxY,
              let rightStart = right.first?.box.minY, let rightEnd = right.last?.box.maxY,
              min(leftEnd, rightEnd) > max(leftStart, rightStart) else { return [sorted] }
        var output: [[Line]] = []
        var a: [Line] = []
        var b: [Line] = []
        for line in sorted {
            if line.box.maxX < middle - 0.01 { a.append(line) }
            else if line.box.minX > middle + 0.01 { b.append(line) }
            else {
                output.append(contentsOf: [a, b, [line]].filter { !$0.isEmpty })
                a = []
                b = []
            }
        }
        return output + [a, b].filter { !$0.isEmpty }
    }
}
