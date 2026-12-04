import XCTest
import UIKit

final class WelcomeUITests: XCTestCase {
    @MainActor private func launch(storeID: UUID = UUID(), largeText: Bool = false) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--interaction-test", "--ui-test-onboarding", "--ui-test-no-consent",
                               "--ui-test-store-id=" + storeID.uuidString]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        return app
    }

    @MainActor private func keepScreenshot(_ name: String, app: XCUIApplication) {
        // App-only captures can crop the rotated window using portrait bounds.
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor private func expectPage(_ index: Int, app: XCUIApplication) {
        let page = app.staticTexts["welcome-page"]
        let selected = NSPredicate(format: "label == %@", "Page \(index + 1) of 3")
        expectation(for: selected, evaluatedWith: page)
        waitForExpectations(timeout: 5)
    }

    @MainActor private func rotate(_ orientation: UIDeviceOrientation, app: XCUIApplication) {
        XCUIDevice.shared.orientation = orientation
        var previousFrame: Data?
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frame = app.windows.firstMatch.frame
            let matchesOrientation = orientation == .portrait
                ? frame.height > frame.width : frame.width > frame.height
            guard matchesOrientation else { previousFrame = nil; return false }
            let rendered = XCUIScreen.main.screenshot().pngRepresentation
            defer { previousFrame = rendered }
            return previousFrame == rendered
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 10), .completed)
        let next = app.buttons["welcome-next"]
        XCTAssertTrue(next.isHittable)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(next.frame))
    }

    @MainActor func testIntroductionFinishesOnceAndDoesNotReturnAfterRelaunch() {
        let storeID = UUID()
        let app = launch(storeID: storeID)
        XCTAssertTrue(app.staticTexts["welcome-heading-0"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["connection-settings"].exists)
        keepScreenshot("Welcome - Your bots together", app: app)
        app.buttons["welcome-next"].tap()
        expectPage(1, app: app)
        XCTAssertTrue(app.staticTexts["welcome-heading-1"].waitForExistence(timeout: 3))
        keepScreenshot("Welcome - Bring your own Hermes", app: app)
        let back = app.buttons["welcome-back"]
        XCTAssertGreaterThanOrEqual(back.frame.width, 44)
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        back.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        expectPage(0, app: app)
        XCTAssertTrue(app.staticTexts["welcome-heading-0"].waitForExistence(timeout: 3))
        app.buttons["welcome-next"].tap()
        app.buttons["welcome-next"].tap()
        expectPage(2, app: app)
        XCTAssertTrue(app.staticTexts["welcome-heading-2"].waitForExistence(timeout: 3))
        keepScreenshot("Welcome - Keep talking", app: app)
        XCTAssertEqual(app.buttons["welcome-next"].label, "Get started")
        app.buttons["welcome-next"].tap()
        XCTAssertTrue(app.buttons["connection-settings"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["connection-settings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["welcome-heading-0"].exists)
        // Introduction completion must not stand in for AI-sharing consent.
        app.buttons["connection-settings"].tap()
        let password = app.secureTextFields["connection-password"]
        XCTAssertTrue(password.waitForExistence(timeout: 3))
        password.tap(); password.typeText("fixture-only\n")
        let connect = app.buttons["connection-connect"]
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
        XCTAssertTrue(app.navigationBars["Before you connect"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["ai-sharing-allow"].isHittable)
        app.buttons["Not now"].tap()
        XCTAssertTrue(app.navigationBars["Before you connect"].waitForNonExistence(timeout: 3))
    }

    @MainActor func testUnfinishedIntroductionReturnsAndPagesSupportSwipe() {
        let storeID = UUID()
        let app = launch(storeID: storeID)
        XCTAssertTrue(app.staticTexts["welcome-heading-0"].waitForExistence(timeout: 5))
        app.scrollViews["welcome-slide-0"].swipeLeft()
        expectPage(1, app: app)
        XCTAssertTrue(app.staticTexts["welcome-heading-1"].waitForExistence(timeout: 3))
        app.terminate()
        app.launch()
        expectPage(0, app: app)
        XCTAssertTrue(app.staticTexts["welcome-heading-0"].waitForExistence(timeout: 5))
    }

    @MainActor func testLargestTextKeepsNavigationReachableAfterRotation() throws {
        let app = launch(largeText: true)
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["welcome-next"].waitForExistence(timeout: 5))
        for index in 0..<3 {
            expectPage(index, app: app)
            let next = app.buttons["welcome-next"]
            XCTAssertTrue(next.isHittable)
            XCTAssertGreaterThanOrEqual(next.frame.height, 44)
            XCTAssertGreaterThanOrEqual(next.frame.width, 44)
            let slide = app.scrollViews["welcome-slide-\(index)"]
            let detail = app.staticTexts["welcome-detail-\(index)"]
            for _ in 0..<10 {
                let viewport = slide.frame.intersection(app.frame)
                if detail.exists && detail.isHittable && detail.frame.maxY <= viewport.maxY { break }
                slide.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(detail.isHittable)
            XCTAssertLessThanOrEqual(detail.frame.maxY, slide.frame.maxY + 1)
            XCTAssertTrue(app.staticTexts["welcome-heading-\(index)"].exists)
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion])
            if index == 1 {
                rotate(.landscapeLeft, app: app)
                expectPage(index, app: app)
                keepScreenshot("Welcome - Largest text landscape", app: app)
                rotate(.portrait, app: app)
            }
            keepScreenshot("Welcome - Largest text page \(index + 1)", app: app)
            next.tap()
        }
        XCTAssertTrue(app.buttons["connection-settings"].waitForExistence(timeout: 5))
    }
}
