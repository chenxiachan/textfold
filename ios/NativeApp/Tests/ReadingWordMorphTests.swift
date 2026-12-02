import UIKit
import XCTest
@testable import TextFoldNative

final class ReadingWordMorphTests: XCTestCase {
    func testRepeatedWordsMatchInReadingOrderAndRetireUnusedOccurrences() {
        let tracks = ReadingWordMorph.match(["echo", "gone", "echo", "echo"], ["new", "echo", "echo"])
        XCTAssertEqual(tracks, [
            .init(source: 1, destination: nil), .init(source: 3, destination: nil),
            .init(source: nil, destination: 0), .init(source: 0, destination: 1), .init(source: 2, destination: 2)
        ])
        XCTAssertEqual(tracks.map { $0.opacity(at: 0) }, [1, 1, 0, 1, 1])
        XCTAssertEqual(tracks.map { $0.opacity(at: 1) }, [0, 0, 1, 1, 1])
    }

    func testSurvivingWordMovesBetweenTypesetLines() throws {
        let morph = try XCTUnwrap(ReadingWordMorph(from: "extra words here. target", to: "target",
                                                     width: 96, font: .systemFont(ofSize: 18), lineSpacing: 4))
        let target = try XCTUnwrap(morph.tracks.first { $0.source == 3 && $0.destination == 0 })
        let before = morph.origin(for: target, at: 0)
        let after = morph.origin(for: target, at: 1)
        XCTAssertGreaterThan(before.y, after.y)
        XCTAssertGreaterThan(morph.height(at: 0), morph.height(at: 1))
        XCTAssertEqual(morph.origin(for: target, at: 0.5).y, (before.y + after.y) / 2, accuracy: 0.001)
    }

    func testArabicWordsUseVisualPositionsInLogicalReadingOrder() throws {
        let endpoint = try XCTUnwrap(ReadingWordMorph.Endpoint("سلام جميل اليوم", width: 300,
                                                                 font: .systemFont(ofSize: 18), lineSpacing: 4))
        XCTAssertEqual(endpoint.words.map(\.text), ["سلام", "جميل", "اليوم"])
        XCTAssertGreaterThan(endpoint.words[0].origin.x, endpoint.words[1].origin.x)
        XCTAssertGreaterThan(endpoint.words[1].origin.x, endpoint.words[2].origin.x)
        XCTAssertEqual(endpoint.words[0].origin.y, endpoint.words[2].origin.y)
    }

    func testDrawMovesVisibleGlyphsAtIntermediateProgress() throws {
        let width = 200
        let height = 30
        let morph = try XCTUnwrap(ReadingWordMorph(from: "target", to: "      target",
                                                   width: CGFloat(width), font: .systemFont(ofSize: 18), lineSpacing: 4))

        func firstInk(at progress: Double) throws -> Int {
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            return try pixels.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.setFillColor(UIColor.black.cgColor)
                morph.draw(in: context, height: CGFloat(height), progress: progress)
                return try XCTUnwrap((0..<width).first { x in
                    (0..<height).contains { y in buffer[(y * width + x) * 4 + 3] > 127 }
                })
            }
        }

        let start = try firstInk(at: 0)
        let middle = try firstInk(at: 0.5)
        let end = try firstInk(at: 1)
        XCTAssertGreaterThan(end, start)
        XCTAssertEqual(Double(middle), Double(start + end) / 2, accuracy: 1)
    }

    func testOversizedAndSplitWordsRequestFallback() {
        let font = UIFont.systemFont(ofSize: 18)
        XCTAssertNil(ReadingWordMorph.Endpoint(String(repeating: "word ", count: 301), width: 300,
                                                font: font, lineSpacing: 4))
        XCTAssertNil(ReadingWordMorph.Endpoint("supercalifragilistic", width: 30, font: font, lineSpacing: 4))
    }
}
