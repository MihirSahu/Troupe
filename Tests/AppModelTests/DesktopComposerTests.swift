#if os(macOS)
import AppKit
import SwiftUI
import Testing
import BotsCore
@testable import PersonalBots

private actor DesktopInputConnection: HermesConnection {
    nonisolated let events: AsyncStream<JSONValue>
    private let emitter: AsyncStream<JSONValue>.Continuation
    private(set) var submissions: [String] = []
    private let historyCount: Int
    private let acknowledgementDelay: Duration

    init(historyCount: Int, acknowledgementDelay: Duration) {
        self.historyCount = historyCount
        self.acknowledgementDelay = acknowledgementDelay
        let pair = AsyncStream<JSONValue>.makeStream()
        events = pair.stream; emitter = pair.continuation
    }
    func connect(username: String, password: String) { }
    func disconnect() { }
    func forget() { emitter.finish() }
    func answerServerRequest(id: String, result: JSONValue) { }
    func declineServerRequest(id: String, method: String) { }
    func request(_ path: String, method: String, body: JSONValue?) -> JSONValue { .object([:]) }
    func rpc(_ method: String, params: [String: JSONValue]) async throws -> JSONValue {
        switch method {
        case "profiles.list":
            return .object(["profiles": .array([.object(["name": .string("health"), "canonical_session": .object(["id": .string("health-root")])])])])
        case "session.list":
            return .object(["sessions": .array([.object(["id": .string("health-root"), "title": .string("Bot Chat")])])])
        case "session.resume":
            let history: [JSONValue] = (0..<historyCount).map { index in
                .object(["id": .string("saved-\(index)"), "role": .string("assistant"), "text": .string("Saved reply \(index). This is synthetic history for checking scroll stability while composing a message.")])
            }
            return .object(["session_id": .string("health-runtime"), "session_key": .string("health-root"), "messages": .array(history)])
        case "prompt.submit":
            submissions.append(params["text"]?.string ?? "")
            if acknowledgementDelay > .zero { try await Task.sleep(for: acknowledgementDelay) }
            return .object([:])
        default: throw BotsError.unsupported
        }
    }
}

@MainActor private final class ScrollPositions {
    var values: [CGFloat] = []
}

/// Exercise the real SwiftUI/AppKit field without an accessibility automation
/// session, saved credentials, a live server, or the user's running app.
@Suite(.serialized) @MainActor struct DesktopComposerTests {
    private struct Fixture {
        let model: AppModel
        let connection: DesktopInputConnection
        let window: NSWindow
        let field: NSScrollView
        let editor: DesktopComposerTextView
    }

    private func withFixture(historyCount: Int = 0, focusManually: Bool = true, restoredDraft: String? = nil, journalOnly: Bool = false,
                             acknowledgementDelay: Duration = .zero, _ check: (Fixture) async throws -> Void) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("personal-bots-desktop-input-" + UUID().uuidString)
        if let restoredDraft {
            let store = LocalStore(directory: directory)
            store.content.profile = ServerProfile(url: "https://fixture.invalid", username: "fixture")
            if journalOnly {
                store.content.pendingSends[store.key("health")] = PendingSubmission(text: restoredDraft, previousMessageIDs: [], draft: restoredDraft)
            } else { store.content.drafts[store.key("health")] = restoredDraft }
            try store.save()
        }
        let connection = DesktopInputConnection(historyCount: historyCount, acknowledgementDelay: acknowledgementDelay)
        let model = AppModel(directory: directory, credentials: CredentialAccess(load: { _ in nil }, save: { _, _ in }, remove: { _ in }), makeTransport: { _ in connection })
        model.profile = ServerProfile(url: "https://fixture.invalid", username: "fixture")
        try model.allowAISharing()
        await model.connect(password: "fixture-only", remember: false)
        let bot = try #require(model.bots.first)
        await model.open(bot)
        let host = NSHostingView(rootView: ConversationView(model: model, bot: bot))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(NSSize(width: 900, height: 650))
        window.orderBack(nil)
        pump()
        do {
            try await settle()
            let editor = try #require(composer(in: host))
            let field = try #require(editor.enclosingScrollView)
            if focusManually { window.makeFirstResponder(editor) }
            pump()
            try await check(Fixture(model: model, connection: connection, window: window, field: field, editor: editor))
        } catch {
            await model.signOut(); window.close()
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        await model.signOut(); window.close()
        try? FileManager.default.removeItem(at: directory)
    }

    private func composer(in view: NSView) -> DesktopComposerTextView? {
        (view as? DesktopComposerTextView) ?? view.subviews.lazy.compactMap { composer(in: $0) }.first
    }
    private func secureField(in view: NSView) -> NSSecureTextField? {
        (view as? NSSecureTextField) ?? view.subviews.lazy.compactMap { secureField(in: $0) }.first
    }
    private func pump() { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(100))
        pump()
    }

    @Test(arguments: ["background", "disconnect", "withdrawal", "selection"])
    func `credential entry uses a native secure field and clears when its context ends`(_ change: String) async throws {
        try await withFixture(focusManually: false) { fixture in
            let frame = JSONValue.object(["method": .string("secret"), "params": .object([
                "profile": .string("health"), "session_id": .string("health-runtime"),
                "env_var": .string("FIXTURE_TOKEN"), "prompt": .string("Enter the fixture token")
            ])])
            let decision = try #require(Decision.parse(frame, profile: "health", session: "health-runtime", serverID: "srq-fixture"))
            fixture.model.decisions = [decision]
            fixture.model.draft = "Keep my chat draft"
            let target = try #require(fixture.model.attachmentTarget(for: "health"))
            let card = CredentialRequestView(model: fixture.model, decision: decision, target: target)
            let host = NSHostingView(rootView: card.environment(\.scenePhase, .active))
            fixture.window.contentView = host
            try await settle()
            let field = try #require(secureField(in: host))
            #expect(field.isEnabled)
            field.selectText(nil)
            let editor = try #require(field.currentEditor())
            editor.insertText("fixture-private-value")
            try await settle()
            #expect(field.stringValue == "fixture-private-value")
            #expect(fixture.model.draft == "Keep my chat draft")
            switch change {
            case "background": host.rootView = card.environment(\.scenePhase, .inactive)
            case "disconnect": fixture.model.connected = false
            case "withdrawal": fixture.model.decisions = []
            default: fixture.model.showCached(try #require(fixture.model.selected))
            }
            try await settle()
            #expect(field.stringValue.isEmpty)
            #expect(!field.isEnabled)
            if change == "background" {
                host.rootView = card.environment(\.scenePhase, .active)
                try await settle()
                #expect(field.stringValue.isEmpty && field.isEnabled)
            }
            #expect(await fixture.connection.submissions.isEmpty)
        }
    }
    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, !(scroll.documentView is DesktopComposerTextView) { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    private func click(_ point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    @Test func `a newly opened conversation focuses its composer without a click`() async throws {
        try await withFixture(focusManually: false) { fixture in
            let editor = fixture.editor
            #expect(fixture.window.firstResponder === editor)
            editor.insertText("Immediately editable", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(fixture.model.draft == "Immediately editable")
        }
    }

    @Test(arguments: [false, true])
    func `restored text reaches the native editor and remains editable and sendable`(journalOnly: Bool) async throws {
        try await withFixture(focusManually: false, restoredDraft: "Saved before relaunch", journalOnly: journalOnly) { fixture in
            let editor = fixture.editor
            #expect(editor.string == "Saved before relaunch")
            #expect(fixture.model.draft == editor.string)
            editor.selectedRange = NSRange(location: 0, length: editor.string.utf16.count)
            editor.insertText("Edited after relaunch", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(fixture.model.draft == "Edited after relaunch")
            if let receipt = fixture.model.unconfirmedSend { fixture.model.allowNewMessages(after: receipt) }
            try await settle()
            #expect(fixture.window.firstResponder === editor)
            let submit = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: fixture.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            editor.keyDown(with: submit)
            for _ in 0..<100 {
                if fixture.model.draft.isEmpty { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await fixture.connection.submissions == ["Edited after relaunch"])
            #expect(fixture.model.draft.isEmpty)
        }
    }

    @Test func `long history initially opens at its latest message`() async throws {
        try await withFixture(historyCount: 100) { fixture in
            let content = try #require(fixture.window.contentView)
            let scroll = try #require(scrollView(in: content))
            try await settle()
            let bottom = try #require(scroll.documentView).bounds.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom
            #expect(bottom > 500)
            #expect(abs(scroll.contentView.bounds.origin.y - bottom) < 3)
        }
    }

    @Test(arguments: [false, true])
    func `resizing the window preserves whether the transcript follows the latest message`(readingHistory: Bool) async throws {
        try await withFixture(historyCount: 70) { fixture in
            let content = try #require(fixture.window.contentView)
            let scroll = try #require(scrollView(in: content))
            let document = try #require(scroll.documentView)
            @MainActor func distanceFromBottom() -> CGFloat {
                document.bounds.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom - scroll.contentView.bounds.origin.y
            }
            for _ in 0..<5 {
                try await settle()
                if abs(distanceFromBottom()) < 3 { break }
            }
            try #require(abs(distanceFromBottom()) < 3)
            if readingHistory {
                let origin = scroll.contentView.bounds.origin
                scroll.contentView.scroll(to: NSPoint(x: origin.x, y: origin.y - 240))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await settle()
                try #require(distanceFromBottom() > 200)
            }
            fixture.window.setContentSize(NSSize(width: 465, height: 650))
            try await settle()
            try await settle()
            if readingHistory { #expect(distanceFromBottom() > 200) }
            else { #expect(abs(distanceFromBottom()) < 3) }
        }
    }

    @Test func `the jump controls edges scroll through intermediate positions to the bottom without losing the editor`() async throws {
        try await withFixture(historyCount: 100) { fixture in
            let content = try #require(fixture.window.contentView)
            let scroll = try #require(scrollView(in: content))
            let editor = fixture.editor
            let positions = ScrollPositions()
            scroll.contentView.postsBoundsChangedNotifications = true
            let observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView, queue: .main) { notification in
                MainActor.assumeIsolated {
                    if let clip = notification.object as? NSClipView { positions.values.append(clip.bounds.origin.y) }
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            for edge in [CGFloat(0.15), CGFloat(0.85)] {
                // Lazy layout or a prior native animation can undo the
                // fixture's programmatic move. Establish the actual starting
                // position before testing the button's animation.
                for _ in 0..<10 {
                    try await settle()
                    let bottom = try #require(scroll.documentView).bounds.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom
                    let origin = scroll.contentView.bounds.origin
                    scroll.contentView.scroll(to: NSPoint(x: origin.x, y: max(0, bottom - 400)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    try await settle()
                    let updatedBottom = try #require(scroll.documentView).bounds.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom
                    if updatedBottom - scroll.contentView.bounds.origin.y > 200 { break }
                }
                let viewport = scroll.convert(scroll.bounds, to: nil)
                let right = (content.bounds.width + min(800, content.bounds.width)) / 2 - 16
                let point = NSPoint(x: right - 32 + 32 * edge, y: viewport.minY + scroll.contentInsets.bottom + 12 + 16)
                let start = scroll.contentView.bounds.origin.y
                let initialBottom = try #require(scroll.documentView).bounds.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom
                try #require(initialBottom - start > 200, "Fixture did not reach history before the jump-control test")
                positions.values = []
                try click(point, in: fixture.window)
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(10))
                    pump()
                    let position = scroll.contentView.bounds.origin.y
                    let bottom = try #require(scroll.documentView).bounds.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom
                    if abs(position - bottom) < 3 { break }
                }
                let bottom = try #require(scroll.documentView).bounds.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom
                #expect(positions.values.contains { $0 > start + 2 && $0 < bottom - 2 },
                        "Start: \(start); bottom: \(bottom); observed positions: \(positions.values)")
                #expect(abs(scroll.contentView.bounds.origin.y - bottom) < 3)
                #expect(fixture.window.firstResponder === editor)
            }
        }
    }

    @Test(arguments: [false, true])
    func `growing and shrinking a draft leaves the visible chat at the same offset`(readingHistory: Bool) async throws {
        try await withFixture(historyCount: 30) { fixture in
            let editor = fixture.editor
            let content = try #require(fixture.window.contentView)
            let scroll = try #require(scrollView(in: content))
            editor.insertText("First line", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(fixture.model.draft == "First line")
            if readingHistory {
                let origin = scroll.contentView.bounds.origin
                scroll.contentView.scroll(to: NSPoint(x: origin.x, y: max(0, origin.y - 240)))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await settle()
            }
            let before = scroll.contentView.bounds.origin.y
            let fieldHeight = fixture.field.bounds.height
            let newline = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 0, windowNumber: fixture.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            for line in ["Second line", "Third line", "Fourth line"] {
                editor.keyDown(with: newline)
                editor.insertText(line, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            try await settle()
            fixture.window.contentView?.needsLayout = true
            fixture.window.contentView?.layoutSubtreeIfNeeded()
            #expect(fixture.model.draft == "First line\nSecond line\nThird line\nFourth line")
            #expect(fixture.field.bounds.height > fieldHeight)
            #expect(abs(scroll.contentView.bounds.origin.y - before) < 1)
            editor.selectedRange = NSRange(location: 0, length: fixture.model.draft.utf16.count)
            editor.insertText("Short", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(abs(scroll.contentView.bounds.origin.y - before) < 1)
            editor.insertText(String(repeating: " wrapped text", count: 40), replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(fixture.field.bounds.height > fieldHeight)
            #expect(abs(scroll.contentView.bounds.origin.y - before) < 1)
            #expect(await fixture.connection.submissions.isEmpty)
            fixture.model.messages.append(ChatMessage(id: "incoming", role: "assistant", text: "A new synthetic bot reply arrived while you were drafting."))
            try await settle()
            if readingHistory {
                #expect(abs(scroll.contentView.bounds.origin.y - before) < 1)
            } else {
                #expect(scroll.contentView.bounds.origin.y > before)
            }
        }
    }

    @Test func `typing the first character keeps the native editor in the same place`() async throws {
        try await withFixture { fixture in
            let editor = fixture.editor
            let before = fixture.field.convert(fixture.field.bounds, to: nil)
            editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            let after = fixture.field.convert(fixture.field.bounds, to: nil)
            #expect(fixture.model.draft == "x")
            #expect(abs(after.minX - before.minX) < 1)
            #expect(abs(after.minY - before.minY) < 1)
            #expect(fixture.window.firstResponder === editor)
        }
    }

    @Test(arguments: [NSEvent.ModifierFlags.option, .shift])
    func `Return submits once and modified Return inserts a newline`(modifiers: NSEvent.ModifierFlags) async throws {
        try await withFixture { fixture in
            let editor = fixture.editor
            editor.insertText("First line", replacementRange: NSRange(location: NSNotFound, length: 0))
            let newline = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: fixture.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            editor.keyDown(with: newline)
            try await settle()
            #expect(fixture.model.draft == "First line\n")
            #expect(await fixture.connection.submissions.isEmpty)
            editor.insertText("Second line", replacementRange: NSRange(location: NSNotFound, length: 0))
            let submit = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: fixture.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            editor.keyDown(with: submit)
            for _ in 0..<100 {
                if fixture.model.draft.isEmpty { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await fixture.connection.submissions == ["First line\nSecond line"])
            #expect(fixture.model.draft.isEmpty)
        }
    }

    @Test func `a long unbroken paste stays editable inside a bounded multiline composer`() async throws {
        try await withFixture { fixture in
            let editor = fixture.editor
            let singleLineHeight = fixture.field.bounds.height
            let text = String(repeating: "a", count: 1_200)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            let frame = fixture.field.convert(fixture.field.bounds, to: nil)
            #expect(fixture.model.draft == text)
            #expect(fixture.field.bounds.height > singleLineHeight)
            #expect(fixture.field.bounds.height < 180)
            #expect(frame.minY >= 8)
            #expect(frame.maxY <= fixture.window.contentLayoutRect.height - 8)
            #expect(fixture.window.firstResponder === editor)
            #expect(await fixture.connection.submissions.isEmpty)
        }
    }

    @Test func `undo cannot reach the prior draft after sending`() async throws {
        try await withFixture { fixture in
            let editor = fixture.editor
            let undoManager = try #require(editor.undoManager)
            let insertAtSelection = NSRange(location: NSNotFound, length: 0)
            editor.insertText("A submitted draft", replacementRange: insertAtSelection)
            try await settle()
            #expect(undoManager.canUndo)
            await fixture.model.send()
            try await settle()
            #expect(editor.string.isEmpty)
            #expect(!undoManager.canUndo)

            editor.insertText("A new draft", replacementRange: insertAtSelection)
            try await settle()
            try #require(undoManager.canUndo)
            let undoAction = NSSelectorFromString("undo:")
            let undo = NSMenuItem(title: "Undo", action: undoAction, keyEquivalent: "z")
            #expect(editor.validateUserInterfaceItem(undo))
            #expect(editor.tryToPerform(undoAction, with: undo))
            try await settle()
            #expect(fixture.model.draft.isEmpty)
            #expect(editor.string.isEmpty)
            #expect(!undoManager.canUndo)
            try #require(undoManager.canRedo)
            let redo = NSSelectorFromString("redo:")
            #expect(editor.tryToPerform(redo, with: nil))
            try await settle()
            #expect(fixture.model.draft == "A new draft")
        }
    }

    @Test func `replacing the saved draft cancels stale marked text`() async throws {
        try await withFixture { fixture in
            let editor = fixture.editor
            let insertAtSelection = NSRange(location: NSNotFound, length: 0)
            editor.insertText("Old draft ", replacementRange: insertAtSelection)
            try await settle()
            editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: insertAtSelection)
            try #require(editor.hasMarkedText())
            try await settle()
            fixture.model.draft = "Replacement draft"
            try await settle()
            #expect(!editor.hasMarkedText())
            #expect(editor.string == "Replacement draft")
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            editor.insertText(" 日本", replacementRange: insertAtSelection)
            try await settle()
            #expect(fixture.model.draft == "Replacement draft 日本")
        }
    }

    @Test func `marked text edited during a send survives its acknowledgement`() async throws {
        try await withFixture(acknowledgementDelay: .milliseconds(700)) { fixture in
            let editor = fixture.editor
            let insertAtSelection = NSRange(location: NSNotFound, length: 0)
            editor.insertText("Sent draft ", replacementRange: insertAtSelection)
            try await settle()
            let pendingSend = Task { await fixture.model.send() }
            for _ in 0..<40 {
                if !(await fixture.connection.submissions.isEmpty) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(fixture.model.sending)
            editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: insertAtSelection)
            try #require(editor.hasMarkedText())
            await pendingSend.value
            try await settle()
            #expect(editor.hasMarkedText())
            #expect(fixture.model.draft == "Sent draft に")
            editor.insertText("日本", replacementRange: insertAtSelection)
            try await settle()
            #expect(fixture.model.draft == "Sent draft 日本")
            #expect(await fixture.connection.submissions == ["Sent draft"])
        }
    }

    @Test(arguments: [133, 2_149, 4_298])
    func `sending a tall paste keeps the transcript anchored and the editor responsive`(lineCount: Int) async throws {
        try await withFixture(historyCount: 21, acknowledgementDelay: .milliseconds(400)) { fixture in
            let editor = fixture.editor
            let content = try #require(fixture.window.contentView)
            let scroll = try #require(scrollView(in: content))
            let line = "A synthetic line of pasted notes for testing Troupe Desktop.\n"
            let text = String(repeating: line, count: lineCount - 1) + "End of pasted notes."
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            let fullDraftPreserved = fixture.model.draft == text
            try #require(fullDraftPreserved)
            #expect(await fixture.connection.submissions.isEmpty)
            #expect(editor.textLayoutManager != nil)
            #expect(editor.bounds.height > fixture.field.contentSize.height)
            #expect(fixture.field.bounds.height < 180)

            let submit = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                      windowNumber: fixture.window.windowNumber, context: nil,
                                                      characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            editor.keyDown(with: submit)
            for _ in 0..<100 {
                if fixture.model.draft.isEmpty { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            try await settle()

            let submittedExactlyOnce = await fixture.connection.submissions == [text]
            #expect(submittedExactlyOnce)
            #expect(fixture.model.draft.isEmpty)
            let transcriptPreserved = fixture.model.messages.last?.text == text
            #expect(transcriptPreserved)
            let bottom = try #require(scroll.documentView).bounds.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom
            #expect(bottom > 1_000)
            #expect(abs(scroll.contentView.bounds.origin.y - bottom) < 3)
            try #require(fixture.window.firstResponder === editor)
            editor.insertText("Next draft", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(fixture.model.draft == "Next draft")
        }
    }

    @Test func `Shift Return replaces selected text at the cursor without sending`() async throws {
        try await withFixture { fixture in
            let editor = fixture.editor
            editor.insertText("First 🌿 middle last", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.selectedRange = (editor.string as NSString).range(of: " middle ")
            let newline = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0,
                                                      windowNumber: fixture.window.windowNumber, context: nil, characters: "\r",
                                                      charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            editor.keyDown(with: newline)
            editor.insertText("Next ", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(fixture.model.draft == "First 🌿\nNext last")
            #expect(await fixture.connection.submissions.isEmpty)
            #expect(fixture.window.firstResponder === editor)
        }
    }

    @Test func `Shift Return in another field keeps the composer unchanged`() async throws {
        try await withFixture { fixture in
            let composer = fixture.editor
            composer.insertText("Keep this draft", replacementRange: NSRange(location: NSNotFound, length: 0))
            let other = NSTextField(string: "Another field")
            other.frame = NSRect(x: 20, y: 600, width: 240, height: 24)
            fixture.window.contentView?.addSubview(other)
            other.selectText(nil)
            try await settle()
            let editor = try #require(other.currentEditor())
            editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
            let newline = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0,
                                                      windowNumber: fixture.window.windowNumber, context: nil, characters: "\r",
                                                      charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            editor.keyDown(with: newline)
            try await settle()
            #expect(other.stringValue == "Another field")
            #expect(fixture.model.draft == "Keep this draft")
            #expect(await fixture.connection.submissions.isEmpty)
            other.removeFromSuperview()
        }
    }
}
#endif
