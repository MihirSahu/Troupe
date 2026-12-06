import XCTest
import UIKit

final class MobileAccessibilityTests: XCTestCase {
    @MainActor private func launch(connected: Bool = false, largeText: Bool = false, noConsent: Bool = false) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--interaction-test"]
        if connected { app.launchArguments += ["--ui-test-composer"] }
        if noConsent { app.launchArguments += ["--ui-test-no-consent"] }
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        return app
    }

    @MainActor private func keepScreenshot(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func reveal(_ element: XCUIElement, in form: XCUIElement) {
        for towardTop in [false, true] {
            for _ in 0..<10 {
                // iOS 18 can mark a row hittable when only a sliver is on
                // screen. Keep scrolling until its full bounds clear chrome.
                let viewport = form.frame.intersection(XCUIApplication().frame).insetBy(dx: 0, dy: 44)
                if element.exists {
                    let frame = element.frame
                    if element.isHittable && viewport.contains(frame) {
                        var previous = frame
                        var unchangedSince = ProcessInfo.processInfo.systemUptime
                        let stationary = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                            guard element.exists else { return false }
                            let current = element.frame
                            if current != previous {
                                previous = current
                                unchangedSince = ProcessInfo.processInfo.systemUptime
                            }
                            return element.isHittable && viewport.contains(current)
                                && ProcessInfo.processInfo.systemUptime - unchangedSince >= 0.4
                        }, object: nil)
                        if XCTWaiter.wait(for: [stationary], timeout: 3) == .completed { return }
                    }
                    // Large rows can be skipped by repeated full-page swipes.
                    // Once materialized, move toward the actual row in smaller
                    // steps while preserving the full-visibility assertion.
                    let distance = min(viewport.height * 0.35,
                        max(-viewport.height * 0.35, frame.midY - viewport.midY))
                    let center = form.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                        .withOffset(CGVector(dx: viewport.midX - form.frame.minX,
                                             dy: viewport.midY - form.frame.minY))
                    center.press(forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -distance)))
                    continue
                }
                if towardTop { form.swipeDown(velocity: .slow) }
                else { form.swipeUp(velocity: .slow) }
            }
        }
        XCTFail("Control is not reachable: \(element)")
    }

    @MainActor func testRosterAccessibilityAudit() throws {
        let app = launch()
        let settings = app.buttons["connection-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertEqual(settings.label, "Connection and settings")
        XCTAssertTrue(app.textFields["Search bots"].exists)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion])
        keepScreenshot("Roster accessibility", app: app)
    }

    @MainActor func testLongPressOpensReplyDetailsWithActions() throws {
        // The recovery sample conversation has a finished reply.
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--interaction-test", "--ui-test-recovery"]
        app.launch()
        let bot = app.buttons["bot-health"]
        XCTAssertTrue(bot.waitForExistence(timeout: 5))
        bot.tap()
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Recovered without replaying.")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Copy reply"].exists)
        XCTAssertFalse(app.buttons["Share reply"].exists)
        XCTAssertFalse(app.buttons["report-reply-concern"].exists)
        reply.press(forDuration: 1)
        let copy = app.buttons["reply-copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["report-reply-concern"].isHittable)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion])
        keepScreenshot("Reply details", app: app)
        copy.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 3))
    }

    @MainActor func testSharingAndHelpRemainReachableAtLargestTextSize() throws {
        let app = launch(connected: true, largeText: true, noConsent: true)
        let settings = app.buttons["connection-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap()
        let form = app.descendants(matching: .any).matching(identifier: "connection-form").firstMatch
        let password = app.secureTextFields["connection-password"]
        reveal(password, in: form)
        password.tap(); password.typeText("fixture-only\n")
        let connect = app.buttons["connection-connect"]
        reveal(connect, in: form); connect.tap()
        let allow = app.buttons["ai-sharing-allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 3))
        XCTAssertTrue(allow.isHittable && app.frame.contains(allow.frame))
        keepScreenshot("Consent prompted by Connect at largest text size", app: app)
        allow.tap()
        XCTAssertTrue(app.navigationBars["Connection"].waitForNonExistence(timeout: 8))
        settings.tap()
        let privacy = app.buttons["connection-privacy"]
        reveal(privacy, in: form); privacy.tap()
        let privacyForm = app.descendants(matching: .any).matching(identifier: "connection-privacy-form").firstMatch
        let revoke = app.buttons["Revoke consent and sign out"]
        reveal(revoke, in: privacyForm)
        XCTAssertTrue(revoke.isHittable && app.frame.contains(revoke.frame))
        app.navigationBars["Data & privacy"].buttons.firstMatch.tap()
        let help = app.buttons["help-about"]
        reveal(help, in: form); help.tap()
        XCTAssertTrue(app.navigationBars["Help and About"].waitForExistence(timeout: 3))
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion])
        keepScreenshot("Help at largest accessibility text size", app: app)
    }

    @MainActor func testConversationControlsKeepDraftAcrossRotationAtLargestTextSize() throws {
        let app = launch(connected: true, largeText: true)
        let bot = app.buttons["bot-health"]
        XCTAssertTrue(bot.waitForExistence(timeout: 5))
        bot.tap()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        composer.typeText("Keep this draft across rotation")
        let send = app.buttons["send-message"]
        let attach = app.buttons["Attachments and model"]
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let frame = app.windows.firstMatch.frame
                return orientation == .portrait ? frame.height > frame.width : frame.width > frame.height
            }, object: nil)
            let rotationResult = XCTWaiter.wait(for: [rotated], timeout: 5)
            let geometry = XCTAttachment(string: "Requested: \(orientation.rawValue); device: \(XCUIDevice.shared.orientation.rawValue); app: \(app.frame); window: \(app.windows.firstMatch.frame)")
            geometry.name = "Rotation geometry"
            geometry.lifetime = .keepAlways
            add(geometry)
            XCTAssertEqual(rotationResult, .completed)
            XCTAssertTrue(composer.waitForExistence(timeout: 3))
            XCTAssertTrue(composer.isHittable && send.isHittable && attach.isHittable)
            XCTAssertTrue(app.frame.contains(composer.frame))
            XCTAssertTrue(app.frame.contains(send.frame) && app.frame.contains(attach.frame))
            XCTAssertGreaterThanOrEqual(send.frame.width, 44)
            XCTAssertGreaterThanOrEqual(send.frame.height, 44)
            XCTAssertEqual(composer.value as? String, "Keep this draft across rotation")
            keepScreenshot("Composer \(orientation.rawValue) at largest text size", app: app)
        }
        XCTAssertEqual(send.label, "Send message")
        XCTAssertEqual(app.buttons["bot-details"].label, "health, bot details and routines")
    }

    @MainActor func testSystemAttachmentPickerCancellationPreservesDraft() {
        let app = launch(connected: true)
        let bot = app.buttons["bot-health"]
        XCTAssertTrue(bot.waitForExistence(timeout: 5))
        bot.tap()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        keepScreenshot("Attachment composer after focus tap", app: app)
        composer.typeText("Keep this draft when I cancel")
        for choice in ["Photo library", "Choose file"] {
            app.buttons["Attachments and model"].tap()
            let option = app.buttons.matching(identifier: choice).firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 3))
            option.tap()
            let cancel = app.buttons.matching(identifier: "Cancel").firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
            XCTAssertTrue(composer.waitForExistence(timeout: 3))
            XCTAssertTrue(composer.isHittable)
            XCTAssertEqual(composer.value as? String, "Keep this draft when I cancel")
            XCTAssertTrue(app.buttons["send-message"].isEnabled)
            XCTAssertFalse(app.alerts.firstMatch.exists)
        }
        keepScreenshot("Draft after cancelling both system pickers", app: app)
    }
}
