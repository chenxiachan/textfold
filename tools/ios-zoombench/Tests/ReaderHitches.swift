import XCTest

final class ReaderHitches: XCTestCase {
    @MainActor private func openPaper() -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "app.textfold.native")
        app.activate()
        let title = "Zoom benchmark · 2512.23916"
        if !app.navigationBars[title].exists {
            if app.buttons["Reader appearance"].exists { app.buttons["BackButton"].tap() }
            let example = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ",")).firstMatch
            XCTAssertTrue(example.waitForExistence(timeout: 10))
            example.tap()
        }
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10))
        return app
    }

    @MainActor func testDirectionAtEndsAndRoundTrip() {
        let app = openPaper()
        let levels = ["Topic", "Takeaway", "Key", "Brief", "Full"]
        func selectedLevel() -> Int? {
            levels.firstIndex { app.buttons[$0].isSelected }
        }
        func pinch(outward: Bool) {
            app.scrollViews.firstMatch.pinch(withScale: outward ? 1.8 : 0.5, velocity: outward ? 1 : -1)
        }
        app.buttons["Topic"].tap()
        pinch(outward: false)
        XCTAssertEqual(selectedLevel(), 0, "Compressing Topic must stay at Topic")
        for outward in [true, false] {
            let end = outward ? levels.count - 1 : 0
            for _ in 1..<levels.count {
                guard let before = selectedLevel() else { return XCTFail("No selected reading level") }
                if before == end { break }
                pinch(outward: outward)
                guard let after = selectedLevel() else { return XCTFail("Selection disappeared after pinch") }
                if outward { XCTAssertGreaterThan(after, before) }
                else { XCTAssertLessThan(after, before) }
            }
            XCTAssertEqual(selectedLevel(), end)
            pinch(outward: outward)
            XCTAssertEqual(selectedLevel(), end, "Continuing beyond an endpoint must hold its level")
        }
    }

    @MainActor func testLevelChanges() {
        let app = openPaper()
        let takeaway = app.buttons["Takeaway"], full = app.buttons["Full"]
        takeaway.tap()
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTHitchMetric(application: app), XCTCPUMetric(application: app)], options: options) {
            app.scrollViews.firstMatch.pinch(withScale: 1.8, velocity: 1)
            let expanded = ["Key", "Brief", "Full"].first { app.buttons[$0].isSelected }
            XCTAssertNotNil(expanded)
            full.tap()
            XCTAssertTrue(full.isSelected)
            takeaway.tap()
            XCTAssertTrue(takeaway.isSelected)
        }
    }
}
