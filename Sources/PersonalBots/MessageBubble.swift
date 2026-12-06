import SwiftUI
import BotsCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct MessageBubble: View {
    let message: ChatMessage
    var streaming = false
    @State private var showingDetails = false

    var body: some View {
        HStack {
            if message.role == "user" { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 8) {
                if !["user", "assistant"].contains(message.role) {
                    Text(message.role.capitalized).font(.caption).foregroundStyle(Palette.secondary)
                }
                if hasDetails {
                    messageText
                        .contentShape(Rectangle())
                        #if os(iOS)
                        .onLongPressGesture { showingDetails = true }
                        #else
                        .contextMenu { Button("Reply details…", systemImage: "info.circle") { showingDetails = true } }
                        #endif
                        .accessibilityAction(named: "Reply details") { showingDetails = true }
                } else {
                    messageText
                }
            }
            if message.role != "user" { Spacer(minLength: 0) }
        }
        .sheet(isPresented: $showingDetails) { ReplyDetailsView(message: message) }
    }

    private var hasDetails: Bool { message.role == "assistant" && !message.text.isEmpty && !streaming }

    @ViewBuilder private var messageText: some View {
        #if os(macOS)
        renderedText.font(.system(size: 15)).lineSpacing(5)
            .padding(message.role == "user" ? 14 : 0)
            .background(message.role == "user" ? Palette.surface : .clear, in: RoundedRectangle(cornerRadius: 18))
        #else
        renderedText.font(.body).lineSpacing(4)
            .padding(message.role == "user" ? 14 : 0)
            .background(message.role == "user" ? Palette.surface : .clear, in: RoundedRectangle(cornerRadius: 22))
        #endif
    }

    @ViewBuilder private var renderedText: some View {
        if message.role == "user" {
            #if os(macOS)
            if #available(macOS 15, *), message.text.utf8.count >= 8 * 1024 {
                Text(message.text).textRenderer(DesktopPlainTextRenderer()).textSelection(.enabled)
            } else { Text(message.text).textSelection(.enabled) }
            #else
            Text(message.text).textSelection(.enabled)
            #endif
        } else {
            MarkdownMessage(text: message.text).equatable()
        }
    }
}

/// A reply's time and model, with copy and report actions.
struct ReplyDetailsView: View {
    let message: ChatMessage
    @Environment(\.dismiss) private var dismiss
    @State private var reporting = false
    @State private var copies = 0

    var body: some View {
        NavigationStack {
            Form {
                if message.sentAt != nil || message.executedModel != nil {
                    Section {
                        if let sentAt = message.sentAt {
                            LabeledContent("Time", value: Date(timeIntervalSince1970: sentAt).formatted(date: .abbreviated, time: .shortened))
                        }
                        if let model = message.executedModel {
                            LabeledContent("Model", value: model)
                            if let provider = message.executedProvider { LabeledContent("Provider", value: provider) }
                        }
                    }
                }
                Section {
                    Button("Copy reply", systemImage: "doc.on.doc", action: copy)
                        .accessibilityIdentifier("reply-copy")
                    Button("Report a concern", systemImage: "flag") { reporting = true }
                        .accessibilityIdentifier("report-reply-concern")
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .accessibilityIdentifier("reply-details")
            .navigationTitle("Reply")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .sensoryFeedback(.success, trigger: copies)
        #else
        .frame(width: 420, height: 300)
        #endif
        .sheet(isPresented: $reporting) { ContentConcernView(reply: message.text) }
    }

    private func copy() {
        #if os(iOS)
        UIPasteboard.general.string = message.text
        #else
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(message.text, forType: .string) else { return }
        #endif
        copies &+= 1
        dismiss()
    }
}

#if os(macOS)
@available(macOS 15, *)
private struct DesktopPlainTextRenderer: TextRenderer {
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        // Draw SwiftUI's existing lines directly. String drawing can typeset
        // the whole bubble again while displaying a long multiline message.
        for line in layout { context.draw(line) }
    }
}
#endif

struct ConversationIntro: View {
    let bot: Bot
    var body: some View {
        VStack(spacing: 16) {
            IdentityFace(bot: bot, size: 76)
            Text(bot.name).font(.title2.weight(.medium))
            if !bot.description.isEmpty { Text(bot.description).font(.body).foregroundStyle(Palette.secondary).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 64)
    }
}
