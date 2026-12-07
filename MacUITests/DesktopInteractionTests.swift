import XCTest

final class DesktopInteractionTests: XCTestCase {
    @MainActor func testPresetAvatarSaveCancelAndReset() {
        let app = launch()
        bot("health", in: app).click()
        app.buttons["bot-details"].click()
        let change = app.buttons["change-avatar"]
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        change.click()
        let preview = app.descendants(matching: .any).matching(identifier: "avatar-preview").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 3))
        let options = app.scrollViews["avatar-options"]
        let original = avatarSelection(in: app, options: options)
        XCTAssertEqual(original.count, 2)
        app.buttons["avatar-shape-5"].click()
        reveal(app.buttons["avatar-color-2"], in: options).click()
        XCTAssertEqual(avatarSelection(in: app, options: options), ["avatar-color-2", "avatar-shape-5"])
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Avatar picker desktop"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Cancel"].click()
        change.click()
        XCTAssertEqual(avatarSelection(in: app, options: options), original)
        app.buttons["avatar-shape-5"].click()
        reveal(app.buttons["avatar-color-2"], in: options).click()
        app.buttons["avatar-save"].click()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 3))
        change.click()
        XCTAssertEqual(avatarSelection(in: app, options: options), ["avatar-color-2", "avatar-shape-5"])
        reveal(app.buttons["avatar-reset"], in: options).click()
        let automatic = avatarSelection(in: app, options: options)
        app.buttons["avatar-save"].click()
        change.click()
        XCTAssertEqual(avatarSelection(in: app, options: options), automatic)
        XCTAssertFalse(app.buttons["avatar-save"].isEnabled)
    }

    /// The selected shape and color buttons. The preview's spoken value is an
    /// accessibility value description, which XCUITest cannot read on macOS.
    @MainActor private func avatarSelection(in app: XCUIApplication, options: XCUIElement) -> [String] {
        // Both grids are lazy. With the first shape and the last color on
        // screen every row is realized, so one snapshot reads the selection.
        reveal(app.buttons["avatar-shape-0"], in: options, deltaY: 120)
        reveal(app.buttons["avatar-color-11"], in: options)
        guard let snapshot = try? options.snapshot() else { return [] }
        var selected: [String] = []
        func collect(_ element: XCUIElementSnapshot) {
            let id = element.identifier
            if element.isSelected, id.hasPrefix("avatar-shape-") || id.hasPrefix("avatar-color-") { selected.append(id) }
            element.children.forEach(collect)
        }
        collect(snapshot)
        return selected.sorted()
    }

    /// Static text is exposed as a label or, on recent macOS, as a value.
    @MainActor private func text(_ string: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", string, string)).firstMatch
    }

    /// Scroll a lazy container until a control is realized and on screen.
    /// A negative delta scrolls toward later content.
    @MainActor @discardableResult
    private func reveal(_ element: XCUIElement, in container: XCUIElement, deltaY: CGFloat = -120) -> XCUIElement {
        for _ in 0..<10 where !(element.exists && element.isHittable) {
            container.scroll(byDeltaX: 0, deltaY: deltaY)
        }
        return element
    }

    /// Click the composer where a person would. Its accessibility hit test
    /// resolves to the transcript, which extends beneath the composer bar, so
    /// an element click cannot find a hit point even though clicks focus it.
    @MainActor private func clickComposer(_ composer: XCUIElement) {
        composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    @MainActor private func launch(reconnecting: Bool = false, arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--interaction-test"] + (reconnecting ? ["--ui-test-reconnecting"] : []) + arguments
        app.launch()
        return app
    }

    @MainActor func testComposerPaddingAndDraftRelaunch() {
        let arguments = ["--ui-test-composer", "--ui-test-working-after-send", "--ui-test-store-id=" + UUID().uuidString]
        let app = launch(arguments: arguments + ["--ui-test-seed-draft"])
        bot("health", in: app).click()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Saved before relaunch")
        // Focus a different editor so a failed padding click cannot pass just
        // because closing a sheet restored the composer's previous focus.
        app.textFields["bot-search"].click()
        composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: -4)).click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Edited and saved across relaunch")
        XCTAssertEqual(composer.value as? String, "Edited and saved across relaunch")
        app.terminate()
        app.launchArguments = ["--interaction-test"] + arguments
        app.launch()
        bot("health", in: app).click()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Edited and saved across relaunch")
        XCTAssertTrue(app.buttons["send-message"].isEnabled)
        app.buttons["send-message"].click()
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == ''"), object: composer)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 3), .completed)
        XCTAssertTrue(text("Edited and saved across relaunch", in: app).waitForExistence(timeout: 3))
        // A working bot adds a gap between Stop and Queue. It is unused
        // composer space too, rather than part of either button's hit area.
        let stop = app.buttons["Stop bot"]
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        app.textFields["bot-search"].click()
        stop.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 4, dy: 0)).click()
        app.typeText("Queue after clicking the gap")
        XCTAssertEqual(composer.value as? String, "Queue after clicking the gap")
    }

    @MainActor func testUnconfirmedSendCanBeReleasedWithoutReplacingNewText() {
        let app = launch(arguments: ["--ui-test-composer", "--ui-test-seed-draft", "--ui-test-pending"])
        bot("health", in: app).click()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Saved before relaunch")
        XCTAssertFalse(app.buttons["send-message"].isEnabled)
        clickComposer(composer)
        app.typeKey("a", modifierFlags: .command)
        app.typeText("A different message")
        app.buttons["allow-new-messages"].click()
        XCTAssertTrue(text("The earlier message may already have arrived. It will not be resent. Your current draft will be kept.", in: app).waitForExistence(timeout: 3))
        app.buttons.matching(identifier: "confirm-allow-new-messages").firstMatch.click()
        XCTAssertEqual(composer.value as? String, "A different message")
        XCTAssertTrue(app.buttons["send-message"].isEnabled)
        XCTAssertFalse(app.staticTexts["unconfirmed-message"].exists)
    }

    @MainActor func testJumpButtonEdgesReachLatestAndKeepComposerFocused() {
        let app = launch()
        bot("health", in: app).click()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        clickComposer(composer)
        composer.typeText("Keep focus")
        let transcript = app.scrollViews["conversation-transcript"]
        for edge in [0.15, 0.85] {
            transcript.scroll(byDeltaX: 0, deltaY: 600)
            let jump = app.buttons["jump-to-latest"]
            XCTAssertTrue(jump.waitForExistence(timeout: 3))
            XCTAssertLessThanOrEqual(jump.frame.maxY, composer.frame.minY)
            XCTAssertLessThanOrEqual(jump.frame.maxX, transcript.frame.maxX)
            jump.coordinate(withNormalizedOffset: CGVector(dx: edge, dy: 0.5)).click()
            XCTAssertTrue(jump.waitForNonExistence(timeout: 3))
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Latest fixture message.")).firstMatch.isHittable)
        }
        app.typeText(" after jumping")
        XCTAssertEqual(composer.value as? String, "Keep focus after jumping")
    }

    @MainActor func testLongTableRowsDoNotOverlapAfterWindowResize() {
        let app = launch(arguments: ["--ui-test-long-table"])
        bot("health", in: app).click()
        let table = app.scrollViews["markdown-table"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        let tall = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR value BEGINSWITH %@",
                                                              "Food and drink recorded: Breakfast: oats;", "Food and drink recorded: Breakfast: oats;")).firstMatch
        let next = app.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", "Date: Oct 28", "Date: Oct 28")).firstMatch
        XCTAssertTrue(tall.exists)
        XCTAssertGreaterThan(tall.frame.height, 80)
        XCTAssertGreaterThanOrEqual(next.frame.minY, tall.frame.maxY - 1)
        let window = app.windows.firstMatch
        let originalWidth = window.frame.width
        let targetX = originalWidth > 700 ? 0.8 : 1.2
        window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).click(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: targetX, dy: 0.9)))
        XCTAssertGreaterThan(abs(window.frame.width - originalWidth), 10)
        XCTAssertGreaterThanOrEqual(next.frame.minY, tall.frame.maxY - 1)
    }

    @MainActor private func bot(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "bot-" + id).firstMatch
    }

    @MainActor func testSearchSelectionAndNativeSidebarRecovery() {
        let app = launch()
        let search = app.textFields["bot-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        app.typeKey("f", modifierFlags: .command)
        search.typeText("health")
        let health = bot("health", in: app)
        XCTAssertTrue(health.waitForExistence(timeout: 3))
        XCTAssertFalse(bot("mail", in: app).exists)
        health.click()
        XCTAssertTrue(app.buttons["bot-details"].waitForExistence(timeout: 3))
        app.typeKey("s", modifierFlags: [.command, .control])
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.typeKey("a", modifierFlags: .command)
        search.typeText("mail")
        XCTAssertTrue(bot("mail", in: app).waitForExistence(timeout: 3))
    }

    @MainActor func testReconnectingKeepsChatsAndProfileAccessible() {
        let app = launch(reconnecting: true)
        let health = bot("health", in: app)
        XCTAssertTrue(health.waitForExistence(timeout: 5))
        health.click()
        XCTAssertTrue(app.buttons["bot-details"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let profile = app.buttons["connection-settings"]
        profile.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).click()
        XCTAssertTrue(app.buttons["Your bot list"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Refresh bots"].exists)
    }

    @MainActor func testConnectionFieldsStayInsideTheSheetAndAcceptEditing() {
        let app = launch()
        let profile = app.buttons["connection-settings"]
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        profile.click()
        let address = app.textFields["connection-address"]
        let username = app.textFields["connection-username"]
        let password = app.secureTextFields["connection-password"]
        XCTAssertTrue(address.waitForExistence(timeout: 3))
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.exists)
        for field in [address, username, password] {
            XCTAssertTrue(field.isHittable)
            XCTAssertGreaterThanOrEqual(field.frame.minX, sheet.frame.minX)
            XCTAssertLessThanOrEqual(field.frame.maxX, sheet.frame.maxX)
        }
        address.click()
        address.typeKey("a", modifierFlags: .command)
        let server = "http://hermes.example.test:9119"
        address.typeText(server)
        XCTAssertEqual(address.value as? String, server)
        username.click()
        username.typeKey("a", modifierFlags: .command)
        username.typeText("fixture-user")
        XCTAssertEqual(username.value as? String, "fixture-user")
        password.click()
        password.typeText("fixture-only")
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = "Mac Connection form"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["Done"].click()
        XCTAssertTrue(profile.isHittable)
    }

    @MainActor func testScrollingHistoryKeepsTheComposerFocused() {
        let app = launch()
        let health = bot("health", in: app)
        XCTAssertTrue(health.waitForExistence(timeout: 5))
        health.click()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 3))
        clickComposer(composer)
        composer.typeText("Keep my draft")
        app.scrollViews["conversation-transcript"].scroll(byDeltaX: 0, deltaY: 250)
        // Type without clicking the field again: scrolling must preserve the
        // desktop's keyboard focus even though iPhone scrolling dismisses it.
        app.typeText(" while reading")
        XCTAssertEqual(composer.value as? String, "Keep my draft while reading")
    }

    @MainActor func testConversationHasMarkdownCopyAndDetailsWithoutEllipses() {
        let app = launch()
        let health = bot("health", in: app)
        XCTAssertTrue(health.waitForExistence(timeout: 5))
        health.click()
        let details = app.buttons["bot-details"]
        XCTAssertTrue(details.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Copy reply"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Share reply"].firstMatch.exists)
        XCTAssertFalse(app.buttons["report-reply-concern"].firstMatch.exists)
        // The transcript stays hidden until its first scroll to the latest message.
        // Check a header-labelled cell: XCUITest can omit the table's scroll container.
        XCTAssertTrue(text("Food: Yogurt", in: app).waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Reply actions"].exists)
        XCTAssertFalse(app.buttons["Conversation actions"].exists)
        let chat = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        chat.name = "Desktop conversation"
        chat.lifetime = .keepAlways
        add(chat)
        details.click()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = "Desktop bot details"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
