import CoreGraphics
import XCTest
@testable import TextFoldDuoLayout

final class ReaderPlacementTests: XCTestCase {
    func testCompactPhonesKeepTheReaderInBothOrientations() {
        for size in [CGSize(width: 380, height: 650), CGSize(width: 720, height: 330)] {
            let layout = ReaderPlacement(size: size, permitsFlatSplit: false)
            XCTAssertEqual(layout.reader, CGRect(origin: .zero, size: size))
            XCTAssertNil(layout.split)
            XCTAssertNil(layout.visibleCompanion)
        }
    }

    func testBookUsesActualFoldInTallAndWideWindows() {
        for size in [CGSize(width: 740, height: 850), CGSize(width: 850, height: 500)] {
            let fold = CGRect(x: 320, y: -44, width: 32, height: size.height + 70)
            let layout = ReaderPlacement(size: size, divisions: [fold], permitsFlatSplit: false)
            XCTAssertEqual(layout.split, .besideFold)
            XCTAssertEqual(layout.visibleCompanion, .evidence)
            XCTAssertEqual(layout.reader, CGRect(x: 0, y: 0, width: 320, height: size.height))
            XCTAssertEqual(layout.companion, CGRect(x: 352, y: 0, width: size.width - 352, height: size.height))
        }
    }

    func testTabletopUsesActualFoldAndPrioritizesNotes() {
        for size in [CGSize(width: 520, height: 800), CGSize(width: 890, height: 660)] {
            let fold = CGRect(x: -13, y: 280, width: size.width + 56, height: 24)
            let layout = ReaderPlacement(size: size, divisions: [fold], permitsFlatSplit: true)
            XCTAssertEqual(layout.split, .belowFold)
            XCTAssertEqual(layout.visibleCompanion, .notes)
            XCTAssertEqual(layout.reader, CGRect(x: 0, y: 0, width: size.width, height: 280))
            XCTAssertEqual(layout.companion, CGRect(x: 0, y: 304, width: size.width, height: size.height - 304))
        }
    }

    func testFlatRegularWindowsUseTheLongAxisWhenBothPanesFit() {
        let portrait = ReaderPlacement(size: CGSize(width: 690, height: 840), permitsFlatSplit: true)
        XCTAssertEqual(portrait.split, .flat)
        XCTAssertEqual(portrait.visibleCompanion, .evidence)
        XCTAssertLessThan(portrait.reader.maxY, portrait.companion.minY)
        XCTAssertEqual(portrait.reader.width, portrait.companion.width)

        let landscape = ReaderPlacement(size: CGSize(width: 880, height: 680), permitsFlatSplit: true)
        XCTAssertEqual(landscape.split, .flat)
        XCTAssertEqual(landscape.visibleCompanion, .evidence)
        XCTAssertLessThan(landscape.reader.maxX, landscape.companion.minX)
        XCTAssertEqual(landscape.reader.height, landscape.companion.height)
    }

    func testFlatRegularWindowTriesTheOtherAxisIfPreferredSplitCannotFit() {
        let layout = ReaderPlacement(size: CGSize(width: 585, height: 575), permitsFlatSplit: true)
        XCTAssertEqual(layout.split, .flat)
        XCTAssertLessThan(layout.reader.maxY, layout.companion.minY)
    }

    func testClosedOrOffCenterFoldFallsBackToLargestUsableSide() {
        let size = CGSize(width: 730, height: 470)
        for x: CGFloat in [-6, 60] {
            let fold = CGRect(x: x, y: 0, width: 18, height: 470)
            let layout = ReaderPlacement(size: size, divisions: [fold], permitsFlatSplit: true)
            XCTAssertNil(layout.split)
            XCTAssertNil(layout.visibleCompanion)
            XCTAssertEqual(layout.reader.minX, fold.maxX)
            XCTAssertEqual(layout.reader.maxX, size.width)
        }
    }

    func testZeroWidthFoldStillDividesAndAnEdgeTouchDoesNotCropThePane() {
        let bounds = CGRect(x: 0, y: 0, width: 720, height: 500)
        let fold = CGRect(x: 360, y: 0, width: 0, height: 500)
        let occlusion = CGRect(x: -20, y: 60, width: 20, height: 60)
        let single = ReaderPlacement(size: bounds.size, divisions: [fold], occlusions: [occlusion],
                                     permitsFlatSplit: true, preference: .singlePane)
        XCTAssertEqual(single.reader, CGRect(x: 0, y: 0, width: 360, height: 500))
        let compact = ReaderPlacement(size: bounds.size, occlusions: [occlusion], permitsFlatSplit: false)
        XCTAssertEqual(compact.reader, bounds)
    }

    func testOcclusionsInsideDifferentPanesAreAvoided() {
        let fold = CGRect(x: 368, y: 0, width: 24, height: 600)
        let camera = CGRect(x: 130, y: -20, width: 85, height: 60)
        let controls = CGRect(x: 735, y: 40, width: 65, height: 96)
        let layout = ReaderPlacement(size: CGSize(width: 760, height: 600), divisions: [fold],
                                     occlusions: [camera, controls], permitsFlatSplit: true)
        XCTAssertEqual(layout.split, .besideFold)
        XCTAssertEqual(layout.reader, CGRect(x: 0, y: 40, width: 368, height: 560))
        XCTAssertEqual(layout.companion, CGRect(x: 392, y: 0, width: 343, height: 600))
    }

    func testKeyboardCollapseKeepsExplicitNotesAndReopensThemInline() {
        let fold = CGRect(x: 0, y: 310, width: 820, height: 22)
        let selection = DuoReaderPane.notes
        for height: CGFloat in [680, 425, 275, 680] {
            let layout = ReaderPlacement(size: CGSize(width: 820, height: height), divisions: [fold],
                                         permitsFlatSplit: true, selection: selection)
            XCTAssertEqual(layout.visibleCompanion, .notes)
            XCTAssertEqual(layout.coversReader, height < 680)
            if height < 680 {
                XCTAssertEqual(layout.reader, layout.companion)
                XCTAssertLessThanOrEqual(layout.companion.maxY, fold.minY)
            } else {
                XCTAssertEqual(layout.split, .belowFold)
            }
        }
    }

    func testDeepLinkOverridesAutomaticPaneAcrossPosturesAndAccessibility() {
        let size = CGSize(width: 850, height: 680)
        let fold = CGRect(x: 0, y: 310, width: 850, height: 22)
        let linkedEvidence = ReaderPlacement(size: size, divisions: [fold], permitsFlatSplit: true,
                                             selection: .evidence)
        XCTAssertEqual(linkedEvidence.split, .belowFold)
        XCTAssertEqual(linkedEvidence.visibleCompanion, .evidence)
        XCTAssertFalse(linkedEvidence.coversReader)

        let accessible = ReaderPlacement(size: size, divisions: [fold], permitsFlatSplit: true,
                                         selection: .evidence, accessibilityText: true)
        XCTAssertNil(accessible.split)
        XCTAssertTrue(accessible.coversReader)
        XCTAssertEqual(accessible.visibleCompanion, .evidence)
        XCTAssertGreaterThanOrEqual(accessible.companion.minY, fold.maxY)
    }

    func testSinglePanePreferenceAndReaderSelectionHaveDifferentLifetimes() {
        let size = CGSize(width: 850, height: 680)
        let preferred = ReaderPlacement(size: size, permitsFlatSplit: true, preference: .singlePane,
                                        selection: .evidence)
        XCTAssertNil(preferred.split)
        XCTAssertTrue(preferred.coversReader)

        let reading = ReaderPlacement(size: size, permitsFlatSplit: true, selection: .reader)
        XCTAssertEqual(reading.reader, CGRect(origin: .zero, size: size))
        XCTAssertNil(reading.visibleCompanion)
        XCTAssertFalse(reading.coversReader)

        let automatic = ReaderPlacement(size: size, permitsFlatSplit: true)
        XCTAssertEqual(automatic.split, .flat)
        XCTAssertEqual(automatic.visibleCompanion, .evidence)
    }

    func testNoAvailableContentAreaProducesEmptyPlacements() {
        let size = CGSize(width: 320, height: 550)
        let layout = ReaderPlacement(size: size, occlusions: [CGRect(origin: .zero, size: size)],
                                     permitsFlatSplit: false, selection: .notes)
        XCTAssertEqual(layout.reader, .zero)
        XCTAssertEqual(layout.companion, .zero)
        XCTAssertEqual(layout.visibleCompanion, .notes)
    }
}
