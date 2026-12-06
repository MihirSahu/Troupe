import XCTest

final class MobileInteractionTests: XCTestCase {
    @MainActor func testReconnectingAccountCanCancelAndEditConnection() {
        let app = launch(reconnecting: true)
        app.buttons["connection-settings"].tap()
        let address = app.textFields["connection-address"]
        let username = app.textFields["connection-username"]
        XCTAssertTrue(address.waitForExistence(timeout: 3))
        XCTAssertFalse(address.isEnabled)
        let edit = app.buttons["connection-edit"]
        XCTAssertEqual(edit.label, "Cancel connection and edit")
        edit.tap()
        let editable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: username)
        XCTAssertEqual(XCTWaiter.wait(for: [editable], timeout: 5), .completed)
        XCTAssertFalse(edit.exists)
        username.tap(); username.typeText("-edited\n")
        app.typeText("fixture-only\n")
        XCTAssertEqual(username.value as? String, "fixture-edited")
        XCTAssertEqual(address.value as? String, "https://fixture.invalid")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
    }

    @MainActor func testConnectedAccountCanEditConnectionWithoutClearingData() {
        let app = launch(arguments: ["--ui-test-composer"])
        XCTAssertTrue(app.buttons["bot-health"].waitForExistence(timeout: 5))
        app.buttons["connection-settings"].tap()
        let address = app.textFields["connection-address"]
        let username = app.textFields["connection-username"]
        let password = app.secureTextFields["connection-password"]
        XCTAssertTrue(address.waitForExistence(timeout: 3))
        XCTAssertFalse(address.isEnabled)
        XCTAssertFalse(username.isEnabled)
        XCTAssertFalse(password.isEnabled)
        app.buttons["connection-edit"].tap()
        let editable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: address)
        XCTAssertEqual(XCTWaiter.wait(for: [editable], timeout: 5), .completed)
        XCTAssertEqual(address.value as? String, "https://fixture.invalid")
        XCTAssertEqual(username.value as? String, "fixture")
        address.tap(); address.typeText(":9120\n")
        app.typeText("-edited\n")
        app.typeText("fixture-only\n")
        XCTAssertEqual(address.value as? String, "https://fixture.invalid:9120")
        XCTAssertEqual(username.value as? String, "fixture-edited")
        XCTAssertFalse((password.value as? String ?? "").isEmpty)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        let connect = app.buttons["connection-connect"]
        revealConnectionControl(connect, in: app)
        XCTAssertTrue(connect.isEnabled)
        XCTAssertFalse(app.buttons["ai-sharing-allow"].exists)
        app.navigationBars["Connection"].buttons["Done"].tap()
        XCTAssertTrue(app.buttons["bot-health"].waitForExistence(timeout: 3))
    }

    @MainActor private func openComposerMenu(in app: XCUIApplication) -> XCUIElement {
        let plus = app.buttons["Attachments and model"]
        XCTAssertTrue(plus.waitForExistence(timeout: 5))
        plus.tap()
        let menu = app.descendants(matching: .any).matching(identifier: "composer-menu").firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        return menu
    }

    @MainActor private func openModelPicker(in app: XCUIApplication) {
        let menu = openComposerMenu(in: app)
        let selector = app.buttons["conversation-model"]
        if !selector.isHittable { menu.swipeUp() }
        XCTAssertTrue(selector.isHittable)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: selector)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        selector.tap()
        XCTAssertTrue(app.navigationBars["Conversation model"].waitForExistence(timeout: 5))
    }

    @MainActor func testModelSelectionPersistsUntilBotDefaultIsChosen() {
        let app = launch(arguments: ["--ui-test-composer"])
        app.buttons["bot-health"].tap()
        let inputBar = app.descendants(matching: .any).matching(identifier: "message-input-bar").firstMatch
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["conversation-model"].exists)
        XCTAssertEqual(inputBar.frame.height, 44, accuracy: 1)
        XCTAssertGreaterThan(composer.frame.width, 200)
        openModelPicker(in: app)
        let alternate = app.buttons["model-option-fixture-provider-fixture-alternate"]
        XCTAssertTrue(alternate.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["model-option-fixture-provider-fixture-unavailable"].isEnabled)
        XCTAssertFalse(app.staticTexts["unconfigured-model"].exists)
        alternate.tap()
        XCTAssertTrue(app.navigationBars["Conversation model"].waitForNonExistence(timeout: 8))
        for query in ["First query", "Next query"] {
            composer.tap(); composer.typeText(query)
            app.buttons["send-message"].tap()
            let delivered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ OR value == %@", "", "Ask health"), object: composer)
            XCTAssertEqual(XCTWaiter.wait(for: [delivered], timeout: 5), .completed)
            openModelPicker(in: app)
            app.buttons["Cancel"].tap()
            _ = openComposerMenu(in: app)
            let selector = app.buttons["conversation-model"]
            XCTAssertTrue(selector.label.contains("fixture-alternate"))
            XCTAssertEqual(selector.value as? String, "Saved for this conversation")
            // Dismiss outside the anchored popover, keeping the draft editor.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.2)).tap()
        }
        openModelPicker(in: app)
        app.buttons["model-default"].tap()
        XCTAssertTrue(app.navigationBars["Conversation model"].waitForNonExistence(timeout: 8))
        _ = openComposerMenu(in: app)
        XCTAssertTrue(app.buttons["conversation-model"].label.contains("Bot default"))
        XCTAssertEqual(inputBar.frame.height, 44, accuracy: 1)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor func testPlusMenuIsAnchoredAboveButtonWithAndWithoutKeyboard() {
        let app = launch(arguments: ["--ui-test-composer"])
        app.buttons["bot-health"].tap()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        for keyboardOpen in [false, true] {
            if keyboardOpen { composer.tap(); composer.typeText("Keep this draft") }
            let plus = app.buttons["Attachments and model"]
            let menu = openComposerMenu(in: app)
            XCTAssertTrue(app.buttons["Photo library"].isHittable)
            XCTAssertTrue(app.buttons["Choose file"].isHittable)
            XCTAssertTrue(app.buttons["conversation-model"].isHittable)
            XCTAssertLessThanOrEqual(menu.frame.maxY, plus.frame.minY + 2)
            XCTAssertLessThan(plus.frame.minY - menu.frame.maxY, 50)
            XCTAssertLessThan(menu.frame.height, 185, "The menu must fit its rows without blank space")
            XCTAssertLessThanOrEqual(menu.frame.width, 270)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Plus menu above button, keyboard: \(keyboardOpen)"
            screenshot.lifetime = .keepAlways; add(screenshot)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.2)).tap()
        }
        XCTAssertEqual(composer.value as? String, "Keep this draft")
    }

    @MainActor func testModelSelectorRemainsReachableWithLargeText() {
        let app = launch(arguments: ["--ui-test-composer", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let bot = app.buttons["bot-health"]
        XCTAssertTrue(bot.waitForExistence(timeout: 5)); bot.tap()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap(); composer.typeText("Keep this draft")
        openModelPicker(in: app)
        app.buttons["Cancel"].tap()
        XCTAssertEqual(composer.value as? String, "Keep this draft")
    }

    @MainActor func testModelLoadingStateIsCentered() {
        let app = launch(arguments: ["--ui-test-composer", "--ui-test-slow-model-options"])
        app.buttons["bot-health"].tap()
        openModelPicker(in: app)
        let text = app.staticTexts["Loading models…"]
        XCTAssertTrue(text.waitForExistence(timeout: 3))
        XCTAssertEqual(text.frame.midX, app.frame.midX, accuracy: 2)
        let top = app.navigationBars["Conversation model"].frame.maxY
        let search = app.searchFields.firstMatch
        let bottom = search.exists && search.frame.minY > top + 100 ? search.frame.minY : app.frame.maxY - 34
        XCTAssertEqual(text.frame.midY, (top + bottom) / 2, accuracy: 70)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Centered model loading state"
        screenshot.lifetime = .keepAlways; add(screenshot)
        app.buttons["Cancel"].tap()
    }

    @MainActor func testChoiceQuestionsSupportSingleMultipleOtherAndFreeText() {
        let app = launch(arguments: ["--ui-test-choices"])
        app.buttons["bot-health"].tap()
        XCTAssertTrue(app.staticTexts["Which area?"].waitForExistence(timeout: 5))
        let submit = app.buttons["choice-answer-submit"]
        XCTAssertFalse(submit.isEnabled)
        let first = app.buttons["choice-option-0"]
        first.tap()
        XCTAssertTrue(first.isSelected)
        app.buttons["choice-option-1"].tap()
        XCTAssertFalse(first.isSelected)
        first.tap()
        // Picking an option only stages it. An explicit Answer advances.
        XCTAssertTrue(app.staticTexts["Which area?"].exists)
        XCTAssertTrue(submit.isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Single-choice question with recommended option"
        screenshot.lifetime = .keepAlways; add(screenshot)
        submit.tap()

        XCTAssertTrue(app.staticTexts["Which features matter?"].waitForExistence(timeout: 5))
        XCTAssertFalse(submit.isEnabled)
        XCTAssertFalse(first.isSelected)
        app.buttons["choice-option-1"].tap()
        first.tap()
        XCTAssertTrue(first.isSelected && app.buttons["choice-option-1"].isSelected)
        app.buttons["choice-other"].tap()
        let other = app.textFields["choice-other-input"]
        XCTAssertTrue(other.waitForExistence(timeout: 3))
        XCTAssertFalse(submit.isEnabled)
        other.tap(); other.typeText("Quiet street")
        assertConversationAvoidsKeyboard(in: app)
        XCTAssertTrue(submit.isEnabled)
        submit.tap()

        XCTAssertTrue(app.staticTexts["Anything else?"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["choice-option-0"].exists)
        let free = app.textFields["Your answer"]
        XCTAssertTrue(free.waitForExistence(timeout: 3))
        free.tap(); free.typeText("Near the train")
        assertConversationAvoidsKeyboard(in: app)
        app.buttons["Answer"].tap()
        XCTAssertTrue(app.staticTexts["Choice answers received."].waitForExistence(timeout: 5))
    }

    @MainActor private func assertConversationAvoidsKeyboard(in app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        let avoids = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            composer.frame.maxY <= keyboard.frame.minY && composer.frame.minY > keyboard.frame.minY - 160
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [avoids], timeout: 5), .completed,
                       "Inline input must resize the chat above its keyboard: composer \(composer.frame), keyboard \(keyboard.frame)")
    }

    @MainActor func testCredentialCardsAdvanceAndSupportVisibility() {
        let app = launch(arguments: ["--ui-test-credentials"])
        app.buttons["bot-health"].tap()
        let username = app.staticTexts["Username for https://example.com"]
        XCTAssertTrue(username.waitForExistence(timeout: 5))
        let submit = app.buttons["credential-submit"]
        XCTAssertFalse(submit.isEnabled)
        let secure = app.secureTextFields["credential-input"]
        XCTAssertTrue(secure.waitForExistence(timeout: 3))
        secure.tap(); secure.typeText("fixture-user")
        assertConversationAvoidsKeyboard(in: app)
        let visibility = app.buttons["credential-visibility"]
        XCTAssertEqual(visibility.label, "Show input")
        visibility.tap()
        let visible = app.textFields["credential-input"]
        XCTAssertTrue(visible.waitForExistence(timeout: 3))
        XCTAssertEqual(visible.value as? String, "fixture-user")
        XCTAssertEqual(visibility.label, "Hide input")
        visibility.tap()
        XCTAssertTrue(secure.waitForExistence(timeout: 3))
        XCTAssertTrue(submit.isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Credential Submit uses the chat action color"
        screenshot.lifetime = .keepAlways; add(screenshot)
        submit.tap()
        // Stay in this chat. The password request arrives on the live stream
        // while the previous response's read-only refresh is still running.
        XCTAssertTrue(app.staticTexts["Password for https://example.com"].waitForExistence(timeout: 5))
        XCTAssertTrue(secure.waitForExistence(timeout: 3))
        XCTAssertTrue(secure.isHittable)
        XCTAssertFalse(submit.isEnabled)
        XCTAssertEqual(visibility.label, "Show input")
        secure.tap(); secure.typeText("fixture-password")
        visibility.tap()
        XCTAssertEqual(visible.value as? String, "fixture-password")
        submit.tap()
        XCTAssertTrue(app.otherElements["credential-request"].waitForNonExistence(timeout: 5))
    }

    @MainActor func testRevealedCredentialClearsWhenAppLeavesForeground() {
        let app = launch(arguments: ["--ui-test-credentials"])
        app.buttons["bot-health"].tap()
        let secure = app.secureTextFields["credential-input"]
        XCTAssertTrue(secure.waitForExistence(timeout: 5))
        secure.tap(); secure.typeText("fixture-private-value")
        app.buttons["credential-visibility"].tap()
        XCTAssertTrue(app.textFields["credential-input"].waitForExistence(timeout: 3))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(secure.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["credential-visibility"].label, "Show input")
        XCTAssertFalse(app.buttons["credential-submit"].isEnabled)
    }

    @MainActor func testDismissingConnectionRestoresRestingSearchBarAndRetainsQuery() {
        let app = launch()
        let search = app.textFields["Search bots"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let restingY = search.frame.midY
        for editConnection in [false, true] {
            search.tap()
            search.typeText("health")
            app.buttons["connection-settings"].tap()
            XCTAssertTrue(app.navigationBars["Connection"].waitForExistence(timeout: 3))
            if editConnection {
                let options = app.buttons["Connection options"]
                revealConnectionControl(options, in: app)
                options.tap()
                let name = app.textFields["connection-name"]
                revealConnectionControl(name, in: app)
                name.tap()
                name.typeText(" edited")
                XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
            }
            app.navigationBars["Connection"].buttons["Done"].tap()
            XCTAssertTrue(app.navigationBars["Connection"].waitForNonExistence(timeout: 3))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                search.exists && abs(search.frame.midY - restingY) <= 2
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 3), .completed,
                           "Search remained displaced after dismissing Connection: \(search.frame)")
            XCTAssertEqual(search.value as? String, "health")
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Search after dismissing Connection, editing: \(editConnection)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.buttons["Clear search"].tap()
        }
    }

    @MainActor func testSwipeBackRestoresSearchBarAfterChatKeyboardAndFilteredNavigation() {
        let app = launch(arguments: ["--ui-test-composer"])
        let search = app.textFields["Search bots"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let restingY = search.frame.midY
        for index in 0..<4 {
            // Cover both opening a pinned bot and pushing from an active
            // search, which otherwise keeps its focus in the cached roster.
            if index.isMultiple(of: 2) {
                search.tap()
                search.typeText("health")
            }
            app.buttons["bot-health"].tap()
            let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout: 5))
            composer.tap()
            composer.typeText("draft \(index)")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.4))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.4))
            if index == 1 {
                let draft = composer.value as? String
                let partial = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4))
                start.press(forDuration: 0.05, thenDragTo: partial, withVelocity: .slow, thenHoldForDuration: 0.6)
                XCTAssertTrue(app.buttons["bot-details"].isHittable)
                XCTAssertEqual(composer.value as? String, draft)
                composer.tap()
                XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
            }
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                search.exists && abs(search.frame.midY - restingY) <= 2
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 3), .completed,
                           "Search stayed raised after back swipe \(index): \(search.frame)")
            if index.isMultiple(of: 2) { XCTAssertEqual(search.value as? String, "health") }
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Search position after keyboard-open back swipe \(index)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            if app.buttons["Clear search"].exists { app.buttons["Clear search"].tap() }
        }
    }

    @MainActor func testSearchIconAndPaddingFocusWithoutChangingClearBehavior() {
        let app = launch()
        let search = app.textFields["Search bots"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        // The magnifier is left of the native text editor's own bounds.
        search.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: -24, dy: 0)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        search.typeText("health\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        app.buttons["Clear search"].tap()
        XCTAssertTrue(app.buttons["bot-health"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        // Also accept a tap in the pill above the text editor.
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: -5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
    }

    @MainActor func testConnectionKeyboardAdvancesThroughFieldsAndConnectOpensConsent() {
        let app = launch(arguments: ["--ui-test-composer", "--ui-test-no-consent"])
        app.buttons["connection-settings"].tap()
        let address = app.textFields["connection-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 3))
        address.tap(); address.typeText("\n")
        let username = app.textFields["connection-username"]
        let originalUsername = username.value as? String ?? ""
        app.typeText("-next\n")
        XCTAssertEqual(username.value as? String, originalUsername + "-next")
        app.typeText("fixture-only\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        let password = app.secureTextFields["connection-password"]
        let connect = app.buttons["connection-connect"]
        XCTAssertTrue(connect.isEnabled && connect.isHittable)
        XCTAssertGreaterThan(connect.frame.minY, password.frame.maxY)
        XCTAssertFalse(app.buttons["ai-sharing-allow"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Connection with the primary action below credentials"
        screenshot.lifetime = .keepAlways; add(screenshot)
        connect.tap()
        XCTAssertTrue(app.navigationBars["Before you connect"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["ai-sharing-allow"].isHittable)
        app.buttons["Not now"].tap()
        XCTAssertTrue(app.navigationBars["Before you connect"].waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["bot-health"].exists)
        XCTAssertFalse((password.value as? String ?? "").isEmpty)
    }

    @MainActor func testSearchAndChatBarsAlignAtRestAndAboveTheKeyboard() {
        let app = launch(arguments: ["--ui-test-composer"])
        let search = app.textFields["Search bots"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let restingSearchCenter = search.frame.midY
        search.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        waitForKeyboardLayout(keyboard, field: search, in: app)
        let searchKeyboardGap = keyboard.frame.minY - search.frame.midY
        XCTAssertGreaterThan(searchKeyboardGap, search.frame.height / 2)
        search.typeText("\n")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3))
        app.buttons["bot-health"].tap()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        let send = app.buttons["send-message"]
        XCTAssertEqual(send.frame.midY, restingSearchCenter, accuracy: 2)
        composer.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        composer.typeText("Hi")
        waitForKeyboardLayout(keyboard, field: composer, in: app)
        XCTAssertEqual(keyboard.frame.minY - send.frame.midY, searchKeyboardGap, accuracy: 2)
        XCTAssertTrue(app.buttons["send-message"].isHittable)
        let geometry = XCTAttachment(string: "Resting search center: \(restingSearchCenter); focused search gap: \(searchKeyboardGap); focused chat: \(composer.frame); keyboard: \(keyboard.frame)")
        geometry.name = "Search and chat alignment"
        geometry.lifetime = .keepAlways
        add(geometry)
    }

    @MainActor private func waitForKeyboardLayout(_ keyboard: XCUIElement, field: XCUIElement, in app: XCUIApplication) {
        var previousKeyboard = keyboard.frame
        var previousField = field.frame
        var unchangedSince = ProcessInfo.processInfo.systemUptime
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard keyboard.exists, field.exists else { return false }
            let keyboardFrame = keyboard.frame
            let fieldFrame = field.frame
            if keyboardFrame != previousKeyboard || fieldFrame != previousField {
                previousKeyboard = keyboardFrame
                previousField = fieldFrame
                unchangedSince = ProcessInfo.processInfo.systemUptime
            }
            return keyboardFrame.minY < app.frame.maxY && fieldFrame.maxY < keyboardFrame.minY
                && ProcessInfo.processInfo.systemUptime - unchangedSince >= 0.4
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
    }

    @MainActor func testSearchClearWorksAcrossItsFullTargetAndKeepsFilteringUsable() {
        let app = launch()
        let search = app.textFields["Search bots"]
        let bot = app.buttons["bot-health"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(bot.waitForExistence(timeout: 5))
        let initialPosition = XCTAttachment(string: "Search field: \(search.frame)")
        initialPosition.name = "Search position before focusing"
        initialPosition.lifetime = .keepAlways
        add(initialPosition)
        search.tap()
        search.typeText("no matching bot")
        XCTAssertFalse(bot.exists)
        let clear = app.buttons["Clear search"]
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(clear.frame.width, 44)
        XCTAssertGreaterThanOrEqual(clear.frame.height, 44)
        // A tap inside the advertised button but outside the small glyph must clear.
        clear.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 3))
        XCTAssertTrue(bot.waitForExistence(timeout: 3))
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        search.typeText("no matching bot\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        clear.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 3))
        XCTAssertTrue(bot.waitForExistence(timeout: 3))
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Search after clearing"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor func testProfilePressCancelsOutsideAndOpensConnectionOnTap() {
        let app = launch()
        let profile = app.buttons["connection-settings"]
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(profile.frame.width, 44)
        XCTAssertGreaterThanOrEqual(profile.frame.height, 44)
        let center = profile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let outside = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        center.press(forDuration: 1, thenDragTo: outside, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertFalse(app.navigationBars["Connection"].exists)
        XCTAssertTrue(profile.isHittable)
        profile.tap()
        XCTAssertTrue(app.navigationBars["Connection"].waitForExistence(timeout: 3))
    }

    @MainActor func testShortDraftStaysCompactAndMultilineDraftGrows() {
        let app = launch(arguments: ["--ui-test-composer"])
        let bot = app.buttons["bot-health"]
        XCTAssertTrue(bot.waitForExistence(timeout: 5))
        bot.tap()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        let send = app.buttons["send-message"]
        let attach = app.buttons["Attachments and model"]
        let inputBar = app.descendants(matching: .any).matching(identifier: "message-input-bar").firstMatch
        XCTAssertFalse(app.buttons["conversation-model"].exists)
        XCTAssertEqual(inputBar.frame.height, 44, accuracy: 1)
        let emptyHeight = composer.frame.height
        func occupiedHeight() -> CGFloat {
            max(composer.frame.maxY, send.frame.maxY, attach.frame.maxY)
                - min(composer.frame.minY, send.frame.minY, attach.frame.minY)
        }
        let compactHeight = occupiedHeight()
        composer.typeText("Hi")
        XCTAssertEqual(composer.value as? String, "Hi")
        XCTAssertEqual(composer.frame.height, emptyHeight, accuracy: 1)
        XCTAssertEqual(occupiedHeight(), compactHeight, accuracy: 1)
        XCTAssertEqual(composer.frame.midY, send.frame.midY, accuracy: 2)
        XCTAssertEqual(inputBar.frame.height, 44, accuracy: 1)
        composer.typeText("\nThere")
        XCTAssertEqual(composer.value as? String, "Hi\nThere")
        XCTAssertGreaterThan(occupiedHeight(), compactHeight + 20)
        XCTAssertLessThan(composer.frame.maxY, send.frame.minY)
        composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6))
        XCTAssertEqual(composer.value as? String, "Hi")
        XCTAssertEqual(occupiedHeight(), compactHeight, accuracy: 1)
        XCTAssertEqual(inputBar.frame.height, 44, accuracy: 1)
        composer.typeText(String(repeating: " wrapped words", count: 20))
        XCTAssertGreaterThan(composer.frame.height, emptyHeight)
        XCTAssertLessThan(composer.frame.height, 220)
        XCTAssertTrue(composer.isHittable && send.isHittable && attach.isHittable)
    }

    @MainActor func testPrivacyPolicyIsAvailableWithoutConnecting() {
        let app = launch(arguments: ["--ui-test-no-consent"])
        let settings = app.buttons["connection-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let privacy = app.buttons["connection-privacy"]
        revealConnectionControl(privacy, in: app)
        privacy.tap()
        let policy = app.buttons["privacy-policy"]
        let privacyForm = app.descendants(matching: .any).matching(identifier: "connection-privacy-form").firstMatch
        revealControl(policy, in: privacyForm, app: app)
        policy.tap()
        XCTAssertTrue(app.navigationBars["Privacy policy"].waitForExistence(timeout: 3))
        let text = app.staticTexts["privacy-policy-text"]
        XCTAssertTrue(text.waitForExistence(timeout: 3))
        XCTAssertTrue(text.label.contains("Mihir Sahu"))
        XCTAssertTrue(text.label.contains("2002mihir@gmail.com"))
        XCTAssertTrue(text.label.contains("Retention and deletion of support data"))
        XCTAssertFalse(text.label.contains("Draft only"))
        XCTAssertFalse(text.label.contains("fixture.invalid"))
    }

    @MainActor func testContentConcernRequiresOptInAndInvalidatesItsReviewedCopy() {
        // The recovery sample conversation has a finished reply.
        let app = launch(recovery: true)
        let bot = app.buttons["bot-health"]
        XCTAssertTrue(bot.waitForExistence(timeout: 5))
        bot.tap()
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Recovered without replaying.")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        reply.press(forDuration: 1)
        let report = app.buttons["report-reply-concern"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        let form = app.descendants(matching: .any).matching(identifier: "content-concern-form").firstMatch
        let include = app.switches["content-concern-include-reply"]
        let review = app.buttons["content-concern-review"]
        revealControl(include, in: form, app: app)
        XCTAssertEqual(include.value as? String, "0")
        revealControl(review, in: form, app: app)
        XCTAssertFalse(review.isEnabled)
        revealControl(include, in: form, app: app, towardTop: true)
        // SwiftUI exposes a full-width accessibility switch row containing
        // the actual native switch. The row's empty center is not its knob.
        let nativeSwitch = include.switches.firstMatch
        (nativeSwitch.exists ? nativeSwitch : include).tap()
        XCTAssertEqual(include.value as? String, "1")
        revealControl(review, in: form, app: app)
        XCTAssertTrue(review.isEnabled)
        review.tap()
        let preview = app.staticTexts["content-concern-preview"]
        revealControl(preview, in: form, app: app)
        XCTAssertTrue(preview.label.contains("Recovered without replaying."))
        XCTAssertFalse(preview.label.contains("fixture.invalid"))
        let export = app.buttons["content-concern-export"]
        revealControl(export, in: form, app: app)
        XCTAssertTrue(export.isEnabled)
        revealControl(include, in: form, app: app, towardTop: true)
        (nativeSwitch.exists ? nativeSwitch : include).tap()
        XCTAssertEqual(include.value as? String, "0")
        XCTAssertFalse(preview.exists)
        XCTAssertFalse(export.exists)
        revealControl(review, in: form, app: app)
        XCTAssertFalse(review.isEnabled)
        app.navigationBars["Report a concern"].buttons["Done"].tap()
        XCTAssertTrue(report.waitForExistence(timeout: 3))
        report.tap()
        revealControl(include, in: form, app: app)
        XCTAssertEqual(include.value as? String, "0")
        app.navigationBars["Report a concern"].buttons["Done"].tap()
    }

    @MainActor func testHelpAndSupportReportAreAvailableWithoutConnecting() {
        let app = launch(arguments: ["--ui-test-no-consent"])
        let settings = app.buttons["connection-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let help = app.buttons["help-about"]
        revealConnectionControl(help, in: app)
        help.tap()
        XCTAssertTrue(app.navigationBars["Help and About"].waitForExistence(timeout: 3))
        let support = app.buttons["help-support-report"]
        let helpForm = app.descendants(matching: .any).matching(identifier: "help-form").firstMatch
        revealControl(support, in: helpForm, app: app)
        XCTAssertTrue(support.isHittable)
        support.tap()
        let preview = app.staticTexts["support-report-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 3))
        XCTAssertTrue(preview.label.contains("Troupe support report (format 1)"))
        XCTAssertFalse(preview.label.contains("fixture.invalid"))
        XCTAssertFalse(preview.label.contains("fixture-only"))
        let export = app.buttons["support-report-export"]
        let reportScroll = app.scrollViews["support-report-scroll"]
        revealControl(export, in: reportScroll, app: app)
        XCTAssertTrue(export.isEnabled && export.isHittable)
        export.tap()
        let cancel = app.buttons.matching(identifier: "Cancel").firstMatch
        let save = app.buttons.matching(identifier: "Save").firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 2) || save.waitForExistence(timeout: 5))
        let pickerSnapshot = XCTAttachment(screenshot: app.screenshot())
        pickerSnapshot.name = "Native support export picker"
        pickerSnapshot.lifetime = .keepAlways
        add(pickerSnapshot)
        if cancel.exists && cancel.isHittable {
            cancel.tap()
        } else {
            // iOS 26 exposes a misleading non-button "Cancel" element at the
            // Files More menu. Dismiss the native save sheet from its header.
            XCTAssertTrue(save.isHittable)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let headerY = save.frame.minY - app.frame.minY - 12
            let x = app.frame.width / 2
            let header = origin.withOffset(CGVector(dx: x, dy: headerY))
            let below = origin.withOffset(CGVector(dx: x, dy: min(app.frame.height - 30, headerY + app.frame.height * 0.7)))
            header.press(forDuration: 0.05, thenDragTo: below, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        let cancelledSnapshot = XCTAttachment(screenshot: app.screenshot())
        cancelledSnapshot.name = "Support export after cancellation"
        cancelledSnapshot.lifetime = .keepAlways
        add(cancelledSnapshot)
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(export.isHittable)
        XCTAssertTrue(preview.waitForExistence(timeout: 3))
    }

    @MainActor func testConnectionRequiresConsentAndAccountChangesRequireItAgain() {
        let app = launch(arguments: ["--ui-test-composer", "--ui-test-no-consent"])
        let settings = app.buttons["connection-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap()
        let password = app.secureTextFields["connection-password"]
        XCTAssertTrue(password.waitForExistence(timeout: 3))
        password.tap(); password.typeText("fixture-only\n")
        let connect = app.buttons["connection-connect"]
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
        let prompt = app.navigationBars["Before you connect"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["bot-health"].exists)
        let disclosure = XCTAttachment(screenshot: app.screenshot())
        disclosure.name = "Connection sharing prompt"
        disclosure.lifetime = .keepAlways; add(disclosure)
        app.buttons["Not now"].tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["bot-health"].exists)
        connect.tap()
        app.buttons["ai-sharing-allow"].tap()
        let health = app.buttons["bot-health"]
        XCTAssertTrue(health.waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Connection"].waitForNonExistence(timeout: 5))
        settings.tap()
        let privacy = app.buttons["connection-privacy"]
        revealConnectionControl(privacy, in: app); privacy.tap()
        XCTAssertTrue(app.staticTexts["ai-sharing-allowed"].waitForExistence(timeout: 3))
        app.navigationBars["Data & privacy"].buttons.firstMatch.tap()
        app.buttons["connection-edit"].tap()
        let username = app.textFields["connection-username"]
        let editable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: username)
        XCTAssertEqual(XCTWaiter.wait(for: [editable], timeout: 5), .completed)
        username.tap(); username.typeText("-another-account\n")
        app.typeText("fixture-only\n")
        connect.tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 3), "A different account requires a fresh choice")
        app.buttons["ai-sharing-allow"].tap()
        XCTAssertTrue(app.navigationBars["Connection"].waitForNonExistence(timeout: 8))
        settings.tap()
        revealConnectionControl(privacy, in: app); privacy.tap()
        let revoke = app.buttons["Revoke consent and sign out"]
        XCTAssertTrue(revoke.waitForExistence(timeout: 3)); revoke.tap()
        let confirmation = app.sheets.buttons.matching(identifier: "Revoke consent and sign out").firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3)); confirmation.tap()
        XCTAssertTrue(app.staticTexts["ai-sharing-allowed"].waitForNonExistence(timeout: 5))
        app.navigationBars["Data & privacy"].buttons.firstMatch.tap()
        XCTAssertFalse(connect.isEnabled)
    }

    @MainActor private func revealConnectionControl(_ element: XCUIElement, in app: XCUIApplication, towardTop: Bool = false) {
        let form = app.descendants(matching: .any).matching(identifier: "connection-form").firstMatch
        revealControl(element, in: form, app: app, towardTop: towardTop)
    }

    @MainActor private func revealControl(_ element: XCUIElement, in container: XCUIElement, app: XCUIApplication, towardTop: Bool = false) {
        // Changing form content can move a control to either side of the
        // current offset. Search both directions without flinging
        // past rows that SwiftUI materializes only near the visible viewport.
        for up in [towardTop, !towardTop] {
            for _ in 0..<8 {
                let viewport = container.frame.intersection(app.frame).insetBy(dx: 0, dy: 44)
                if element.exists && (!element.isEnabled || element.isHittable) && viewport.contains(element.frame) {
                    // A tap during native deceleration can just stop the form.
                    // Visibility alone is not evidence that its controls settled.
                    var previous = element.frame
                    var unchangedSince = ProcessInfo.processInfo.systemUptime
                    let stationary = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                        guard element.exists else { return false }
                        let frame = element.frame
                        if frame != previous {
                            previous = frame
                            unchangedSince = ProcessInfo.processInfo.systemUptime
                        }
                        return viewport.contains(frame) && (!element.isEnabled || element.isHittable)
                            && ProcessInfo.processInfo.systemUptime - unchangedSince >= 0.4
                    }, object: nil)
                    if XCTWaiter.wait(for: [stationary], timeout: 3) == .completed { return }
                }
                if element.exists {
                    // Correct toward a materialized row instead of jumping
                    // past it again with another full-page swipe.
                    let distance = min(viewport.height * 0.35,
                        max(-viewport.height * 0.35, element.frame.midY - viewport.midY))
                    let center = container.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                        .withOffset(CGVector(dx: viewport.midX - container.frame.minX,
                                             dy: viewport.midY - container.frame.minY))
                    center.press(forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -distance)))
                    continue
                }
                if up { container.swipeDown(velocity: .slow) } else { container.swipeUp(velocity: .slow) }
            }
        }
        XCTFail("Control is not reachable: \(element)")
    }

    @MainActor func testAvatarSaveFailureIsVisibleAndKeepsTheSelection() {
        let app = launch(arguments: ["--ui-test-composer"])
        XCTAssertTrue(app.buttons["bot-health"].waitForExistence(timeout: 5))
        app.buttons["bot-health"].tap()
        app.buttons["bot-details"].tap()
        app.buttons["change-avatar"].tap()
        tapAvatarButton("avatar-shape-5", in: app)
        tapAvatarButton("avatar-color-2", in: app)
        revealAvatarPreview(in: app)
        app.buttons["avatar-save"].tap()
        let error = app.alerts["Couldn’t save avatar"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.buttons["OK"].isHittable, "A failed save must show its error without scrolling")
        XCTAssertTrue(error.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Update Hermes")).firstMatch.exists)
        error.buttons["OK"].tap()
        let preview = app.descendants(matching: .any).matching(identifier: "avatar-preview").firstMatch
        XCTAssertEqual(preview.value as? String, "Orange, Gem")
        XCTAssertTrue(app.buttons["avatar-save"].isEnabled)
    }

    @MainActor func testPresetAvatarSaveCancelAndReset() {
        verifyAvatarPicker(largeText: false)
    }

    @MainActor func testPresetAvatarPickerAtAccessibilityTextSize() {
        verifyAvatarPicker(largeText: true)
    }

    @MainActor private func verifyAvatarPicker(largeText: Bool) {
        let arguments = largeText ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : []
        let app = launch(arguments: arguments)
        if largeText {
            // Filtering removes the horizontally scrolling pinned rail, so
            // opening the bot does not depend on an offscreen pinned button.
            let search = app.textFields["Search bots"]
            search.tap(); search.typeText("health\n")
        }
        app.buttons["bot-health"].tap()
        app.buttons["bot-details"].tap()
        let change = app.buttons["change-avatar"]
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        change.tap()
        let preview = app.descendants(matching: .any).matching(identifier: "avatar-preview").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 3))
        let original = preview.value as? String
        tapAvatarButton("avatar-shape-11", in: app)
        tapAvatarButton("avatar-color-11", in: app)
        revealAvatarPreview(in: app)
        XCTAssertEqual(preview.value as? String, "Yellow, Scallop")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = largeText ? "Avatar picker large text" : "Avatar picker"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Cancel"].tap()
        change.tap()
        XCTAssertEqual(preview.value as? String, original)
        tapAvatarButton("avatar-shape-11", in: app)
        tapAvatarButton("avatar-color-11", in: app)
        app.buttons["avatar-save"].tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 3))
        change.tap()
        XCTAssertEqual(preview.value as? String, "Yellow, Scallop")
        tapAvatarButton("avatar-reset", in: app)
        revealAvatarPreview(in: app)
        let automatic = preview.value as? String
        app.buttons["avatar-save"].tap()
        change.tap()
        XCTAssertEqual(preview.value as? String, automatic)
        XCTAssertFalse(app.buttons["avatar-save"].isEnabled)
    }

    @MainActor private func tapAvatarButton(_ identifier: String, in app: XCUIApplication) {
        let button = app.buttons[identifier]
        for _ in 0..<5 {
            if button.exists && button.isHittable { button.tap(); return }
            app.descendants(matching: .any).matching(identifier: "avatar-options").firstMatch.swipeUp()
        }
        XCTFail("Avatar option is not reachable: \(identifier)")
    }

    @MainActor private func revealAvatarPreview(in app: XCUIApplication) {
        let preview = app.descendants(matching: .any).matching(identifier: "avatar-preview").firstMatch
        for _ in 0..<5 {
            if preview.exists && preview.isHittable { return }
            app.descendants(matching: .any).matching(identifier: "avatar-options").firstMatch.swipeDown()
        }
        XCTFail("Avatar preview is not reachable")
    }

    @MainActor private func launch(reconnecting: Bool = false, recovery: Bool = false, routines: Bool = false, slowRoutines: Bool = false, arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--interaction-test"] + (reconnecting ? ["--ui-test-reconnecting"] : [])
            + (recovery ? ["--ui-test-recovery"] : [])
            + (routines ? ["--ui-test-routines"] : [])
            + (slowRoutines ? ["--ui-test-slow-routines"] : [])
            + arguments
        if routines {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        return app
    }

    @MainActor func testJumpReachesLatestAfterKeyboardDismissal() {
        let app = launch()
        app.buttons["bot-health"].tap()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        composer.typeText("Keep this draft")
        let transcript = app.scrollViews["conversation-transcript"]
        transcript.swipeDown()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        let jump = app.buttons["jump-to-latest"]
        XCTAssertTrue(jump.waitForExistence(timeout: 3))
        jump.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        XCTAssertTrue(jump.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Latest fixture message.")).firstMatch.isHittable)
        XCTAssertEqual(composer.value as? String, "Keep this draft")
    }

    @MainActor func testOpeningLongReplyShowsTranscriptWithoutScrolling() {
        let app = launch(arguments: ["--ui-test-composer", "--ui-test-long-reply"])
        app.buttons["bot-health"].tap()
        let tail = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "End of long reply fixture.")).firstMatch
        XCTAssertTrue(tail.waitForExistence(timeout: 8))
        XCTAssertTrue(tail.isHittable)
        XCTAssertTrue(app.scrollViews["conversation-transcript"].isHittable)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Long reply immediately after opening"
        screenshot.lifetime = .keepAlways; add(screenshot)
    }

    @MainActor func testOpeningThinkingChatShowsActivityWithoutScrolling() {
        let app = launch(arguments: ["--ui-test-composer", "--ui-test-thinking"])
        app.buttons["bot-health"].tap()
        let thinking = app.descendants(matching: .any).matching(identifier: "bot-thinking").firstMatch
        XCTAssertTrue(thinking.waitForExistence(timeout: 8))
        XCTAssertTrue(thinking.isHittable)
        XCTAssertTrue(app.buttons["Stop bot"].isHittable)
    }

    @MainActor func testSwitchingChatsAfterKeyboardOpenBackSwipeRestoresComposer() {
        let app = launch()
        let bots = ["health", "planner", "health", "planner"]
        var restingCenter: CGFloat?
        for (index, bot) in bots.enumerated() {
            let row = app.buttons["bot-\(bot)"]
            if !row.isHittable {
                let search = app.textFields["Search bots"]
                search.tap(); search.typeText(bot + "\n")
            }
            row.tap()
            let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
            if let restingCenter {
                let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    abs(composer.frame.midY - restingCenter) < 2
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed,
                               "Composer inherited a keyboard inset in chat \(bot), pass \(index): \(composer.frame)")
            } else { restingCenter = composer.frame.midY }
            XCTAssertGreaterThan(composer.frame.minY, app.frame.maxY - 120)
            composer.tap(); composer.typeText("Draft \(index)")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.4))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.4))
            edge.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
            let search = app.textFields["Search bots"]
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            if app.buttons["Clear search"].exists { app.buttons["Clear search"].tap() }
        }
    }

    @MainActor func testPendingDeliveryRecoveryStaysReachableWhileComposingAtLargeText() {
        verifyAccessibleDeliveryRecovery(longDraft: false)
    }

    @MainActor func testPendingDeliveryRecoveryStaysReachableForLongDraftAtLargeText() {
        verifyAccessibleDeliveryRecovery(longDraft: true)
    }

    @MainActor private func verifyAccessibleDeliveryRecovery(longDraft: Bool) {
        let app = launch(arguments: ["--ui-test-composer", "--ui-test-seed-draft", "--ui-test-pending", "--ui-test-large-conversation"])
        app.buttons["bot-health"].tap()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Saved before relaunch")
        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        if longDraft { composer.typeText(String(repeating: "\nLong draft line", count: 8)) }
        guard let draft = composer.value as? String else {
            XCTFail("The composer must expose its current draft text")
            return
        }
        if longDraft { XCTAssertTrue(draft.contains("Long draft line")) }
        let recovery = app.buttons["allow-new-messages"]
        XCTAssertTrue(recovery.waitForExistence(timeout: 3))
        XCTAssertTrue(recovery.isHittable)
        recovery.tap()
        let confirm = app.buttons.matching(identifier: "confirm-allow-new-messages").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        XCTAssertEqual(composer.value as? String, draft)
        XCTAssertTrue(app.buttons["send-message"].isEnabled)
    }

    @MainActor func testLongTableRowsWrapWithoutOverlapAtLargeText() {
        let app = launch(arguments: ["--ui-test-long-table", "--ui-test-large-conversation"])
        app.buttons["bot-health"].tap()
        let transcript = app.scrollViews["conversation-transcript"]
        let table = app.scrollViews["markdown-table"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        for _ in 0..<12 { transcript.swipeDown() }
        table.swipeLeft()
        let tall = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Food and drink recorded: Breakfast: oats;")).firstMatch
        let next = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Food and drink recorded: No intake record found")).firstMatch
        XCTAssertTrue(tall.exists)
        XCTAssertTrue(next.exists)
        XCTAssertGreaterThan(tall.frame.height, 100)
        XCTAssertGreaterThanOrEqual(next.frame.minY, tall.frame.maxY - 1)
        XCUIDevice.shared.orientation = .landscapeLeft
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height && tall.exists && next.exists
                && next.frame.minY >= tall.frame.maxY - 1
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 5), .completed)
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor func testSlowRoutineListDoesNotBlockStandingInstructions() {
        let app = launch(slowRoutines: true)
        XCTAssertTrue(app.buttons["bot-health"].waitForExistence(timeout: 5))
        app.buttons["bot-health"].tap()
        let details = app.buttons["bot-details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        details.tap()
        app.staticTexts["Standing instructions"].tap()
        XCTAssertTrue(app.staticTexts["Use confirmed health records."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor func testConnectionFailureAppearsWhileSetupIsStillOpen() {
        let app = launch()
        let profile = app.buttons["connection-settings"]
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        profile.tap()
        let password = app.secureTextFields["connection-password"]
        XCTAssertTrue(password.waitForExistence(timeout: 3))
        password.tap()
        password.typeText("fixture-only\n")
        let connect = app.buttons["Connect"]
        revealConnectionControl(connect, in: app)
        connect.tap()
        let error = app.alerts["Couldn’t connect"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        error.buttons["OK"].tap()
        XCTAssertTrue(app.navigationBars["Connection"].exists)
        XCTAssertTrue(app.staticTexts["connection-error"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 3))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor func testRoutineReadFailureRetriesInlineAndLargeTextStacksTheStatus() {
        let app = launch(routines: true)
        XCTAssertTrue(app.buttons["bot-health"].waitForExistence(timeout: 5))
        app.buttons["bot-health"].tap()
        let details = app.buttons["bot-details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        details.tap()
        let retry = app.buttons["Try again"]
        let list = app.collectionViews.firstMatch
        for _ in 0..<5 {
            if retry.isHittable { break }
            list.swipeUp()
        }
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        retry.tap()
        let name = app.staticTexts["Saturday health review"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        let badge = app.staticTexts["Active"]
        for _ in 0..<5 {
            if badge.isHittable { break }
            list.swipeUp()
        }
        XCTAssertTrue(badge.isHittable)
        XCTAssertGreaterThanOrEqual(badge.frame.minY, name.frame.maxY - 1)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Routines at the largest accessibility text size"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testFailedChatOpenRecoversWithoutCancellingItsOwnSnapshot() {
        let app = launch(recovery: true)
        XCTAssertTrue(app.buttons["bot-health"].waitForExistence(timeout: 5))
        app.buttons["bot-health"].tap()
        XCTAssertTrue(app.staticTexts["Recovered without replaying."].waitForExistence(timeout: 10))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor func testReconnectingAllowsNavigationAndProfileEdgeTaps() {
        let app = launch(reconnecting: true)
        let profile = app.buttons["connection-settings"]
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.buttons["Your bot list"].exists)
        profile.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Connection"].waitForExistence(timeout: 3))
        app.buttons["Done"].tap()
        app.buttons["bot-health"].tap()
        XCTAssertTrue(app.buttons["bot-details"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 3))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor func testChatRendersTablesAndNameOpensDetailsWithoutAnActionMenu() {
        let app = launch()
        app.buttons["bot-health"].tap()
        let details = app.buttons["bot-details"]
        XCTAssertTrue(details.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Conversation actions"].exists)
        XCTAssertFalse(app.buttons["Refresh conversation"].exists)
        let transcript = app.scrollViews["conversation-transcript"]
        for _ in 0..<5 {
            if app.staticTexts["Food"].isHittable { break }
            transcript.swipeDown()
        }
        XCTAssertTrue(app.scrollViews["markdown-table"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Food"].isHittable)
        XCTAssertTrue(app.staticTexts["Amount: 1"].exists)
        let empty = app.staticTexts["Food: Empty"]
        let amount = app.staticTexts["Amount: 2"]
        XCTAssertTrue(empty.exists)
        XCTAssertEqual(empty.frame.height, amount.frame.height, accuracy: 1)
        let table = app.scrollViews["markdown-table"]
        table.swipeLeft()
        XCTAssertTrue(app.staticTexts["Note: Confirmed"].isHittable)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Native Markdown table"
        attachment.lifetime = .keepAlways
        add(attachment)
        details.tap()
        XCTAssertTrue(app.navigationBars["Bot details"].waitForExistence(timeout: 3))
    }

    @MainActor func testKeyboardDismissalAndCancelledBackSwipeKeepChatAndDraft() {
        let app = launch()
        app.buttons["bot-health"].tap()
        let details = app.buttons["bot-details"]
        XCTAssertTrue(details.waitForExistence(timeout: 3))
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        composer.tap()
        composer.typeText("Keep my draft")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        let transcript = app.scrollViews["conversation-transcript"]
        // The scroll view extends behind safe-area overlays. Start above the
        // composer rather than dragging its enlarged editor hit region.
        let visibleTop = max(transcript.frame.minY, details.frame.maxY) + 12
        let visibleBottom = min(transcript.frame.maxY, composer.frame.minY) - 12
        XCTAssertGreaterThan(visibleBottom - visibleTop, 40)
        let startY = (visibleTop + visibleBottom) / 2
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: transcript.frame.maxX - app.frame.minX - 40, dy: startY - app.frame.minY))
        let end = origin.withOffset(CGVector(dx: transcript.frame.maxX - app.frame.minX - 40, dy: min(visibleBottom, startY + 60) - app.frame.minY))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        let before = details.frame
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.45))
        let partial = app.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.45))
        edge.press(forDuration: 0.05, thenDragTo: partial, withVelocity: .slow, thenHoldForDuration: 0.6)
        XCTAssertTrue(details.waitForExistence(timeout: 3))
        XCTAssertTrue(details.isHittable)
        XCTAssertEqual(details.frame.minY, before.minY, accuracy: 2)
        XCTAssertEqual(composer.value as? String, "Keep my draft")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Chat after cancelled back swipe"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
