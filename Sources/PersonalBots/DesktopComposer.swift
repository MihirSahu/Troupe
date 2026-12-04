#if os(macOS)
import AppKit
import CoreText
import SwiftUI

/// The editor owns the full draft. SwiftUI only sizes its visible viewport.
struct DesktopComposer: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRequest: Int
    let submit: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let editor = DesktopComposerTextView(usingTextLayoutManager: true)
        editor.font = DesktopComposerTextView.composerFont
        editor.textColor = NSColor(Palette.primary)
        editor.insertionPointColor = .systemBlue
        editor.isRichText = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.focusRingType = .none
        editor.defaultParagraphStyle = DesktopComposerTextView.paragraphStyle
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.setAccessibilityIdentifier("chat-composer")
        editor.observeUndoChanges()

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? DesktopComposerTextView else { return }
        editor.onSubmit = submit
        editor.placeholder = placeholder
        editor.setAccessibilityLabel(placeholder)
        if editor.string != text {
            let selection = editor.selectedRange()
            // Discard stale input-method state before applying an external
            // replacement, without feeding that old text back to the model.
            editor.onEdit = nil
            if editor.hasMarkedText() {
                editor.inputContext?.discardMarkedText()
                if editor.hasMarkedText() { editor.unmarkText() }
            }
            editor.breakUndoCoalescing()
            editor.string = text
            editor.undoManager?.removeAllActions()
            let length = text.utf16.count
            editor.textStorage?.addAttribute(.paragraphStyle, value: DesktopComposerTextView.paragraphStyle,
                                             range: NSRange(location: 0, length: length))
            let location = min(selection.location, length)
            editor.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
            if text.isEmpty { scroll.contentView.scroll(to: .zero) }
            editor.needsDisplay = true
        }
        editor.onEdit = { if text != $0 { text = $0 } }
        editor.requestFocus(focusRequest)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        guard let editor = scroll.documentView as? DesktopComposerTextView else { return }
        editor.onEdit = nil
        editor.onSubmit = nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let editor = nsView.documentView as? DesktopComposerTextView else { return nil }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 240
        return CGSize(width: width, height: editor.viewportHeight(for: text, width: width))
    }
}

final class DesktopComposerTextView: NSTextView {
    static let composerFont = NSFont.systemFont(ofSize: 15)
    private static let minimumHeight: CGFloat = 32
    private static let placeholderColor = NSColor(Color(hex: "#888888"))
    private static let lineLimit = 7
    private static let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: composerFont))
    static let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 1
        return style
    }()
    var placeholder = "" {
        didSet { if placeholder != oldValue { needsDisplay = true } }
    }
    var onEdit: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    // Native undo actions hold ranges in this editor's document. Resetting a
    // draft must invalidate them without clearing the rest of the window.
    private let draftUndoManager = UndoManager()
    override var undoManager: UndoManager? { draftUndoManager }
    private var focusRequest = 0
    private var appliedFocusRequest = 0

    func observeUndoChanges() {
        for notification in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(draftUndoChanged),
                                                   name: notification, object: draftUndoManager)
        }
    }

    @objc private func draftUndoChanged(_ notification: Notification) {
        // Text storage undo can bypass NSTextView.didChangeText().
        onEdit?(string)
        needsDisplay = true
    }

    @objc func undo(_ sender: Any?) { draftUndoManager.undo() }
    @objc func redo(_ sender: Any?) { draftUndoManager.redo() }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return draftUndoManager.canUndo
        case #selector(redo(_:)): return draftUndoManager.canRedo
        default: return super.validateUserInterfaceItem(item)
        }
    }

    func viewportHeight(for draft: String, width: CGFloat) -> CGFloat {
        // Hard breaks can establish the cap without shaping any text. Bound
        // the wrapping probe as well, even for a single enormous paragraph.
        let codeUnits = draft.utf16
        let prefix = codeUnits.prefix(4_096)
        var hardLines = 1
        var previous: UInt16 = 0
        for unit in prefix {
            if unit == 13 || (unit == 10 && previous != 13) || unit == 0x2028 || unit == 0x2029 {
                hardLines += 1
                if hardLines == Self.lineLimit { return Self.lineHeight * CGFloat(Self.lineLimit) }
            }
            previous = unit
        }
        let probe = NSAttributedString(string: String(decoding: prefix, as: UTF16.self),
                                       attributes: [.font: Self.composerFont])
        let typesetter = CTTypesetterCreateWithAttributedString(probe)
        var offset = 0
        var lines = 0
        while offset < probe.length, lines < Self.lineLimit {
            offset += max(1, CTTypesetterSuggestLineBreak(typesetter, offset, max(1, width)))
            lines += 1
        }
        if prefix.endIndex != codeUnits.endIndex {
            lines = Self.lineLimit
        } else if offset == probe.length, previous == 10 || previous == 13 || previous == 0x2028 || previous == 0x2029 {
            lines = min(lines + 1, Self.lineLimit)
        }
        // Match the original field's paragraph spacing and seven-line cap.
        return max(Self.minimumHeight, min(CGFloat(lines) * (Self.lineHeight + Self.paragraphStyle.lineSpacing),
                                          CGFloat(Self.lineLimit) * Self.lineHeight))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // The empty and single-line field sits centered within the 32-point
        // composer row. Once it grows, the first line starts at the top.
        let viewportHeight = enclosingScrollView?.contentSize.height ?? 0
        let lineHeight = Self.lineHeight + Self.paragraphStyle.lineSpacing / 2
        let height = viewportHeight <= Self.minimumHeight ? (Self.minimumHeight - lineHeight) / 2 : 0
        let inset = NSSize(width: 0, height: height)
        if textContainerInset != inset { textContainerInset = inset }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, !hasMarkedText() {
            (placeholder as NSString).draw(at: textContainerOrigin,
                                            withAttributes: [.font: Self.composerFont,
                                                             .foregroundColor: Self.placeholderColor])
        }
    }

    override func didChangeText() {
        super.didChangeText()
        onEdit?(string)
        needsDisplay = true
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        // Count an active composition as an edit while a send is pending.
        // An acknowledgement may only clear the draft that was submitted.
        onEdit?(self.string)
    }

    override func unmarkText() {
        super.unmarkText()
        onEdit?(string)
    }

    override func keyDown(with event: NSEvent) {
        guard (event.keyCode == 36 || event.keyCode == 76), !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .shift, .option])
        if modifiers.isEmpty || modifiers == .command { onSubmit?() }
        else if modifiers.intersection([.command, .control]).isEmpty { insertNewline(nil) }
        else { super.keyDown(with: event) }
    }

    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }

    func requestFocus(_ request: Int) {
        guard request != focusRequest else { return }
        focusRequest = request
        focusIfRequested()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusIfRequested()
    }

    private func focusIfRequested() {
        guard let window, focusRequest != appliedFocusRequest else { return }
        let request = focusRequest
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window, self.focusRequest == request,
                  self.appliedFocusRequest != request else { return }
            if window.makeFirstResponder(self) { self.appliedFocusRequest = request }
        }
    }
}
#endif
