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
