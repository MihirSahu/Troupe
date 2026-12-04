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
    @State private var copied = false
    @State private var copyID: UUID?
    @State private var copyCount = 0
    @State private var reportedReply: ReportedReply?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack {
            if message.role == "user" { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 8) {
                if !["user", "assistant"].contains(message.role) {
                    Text(message.role.capitalized).font(.caption).foregroundStyle(Palette.secondary)
                }
                messageText
                if message.role == "assistant", let executedModel = message.executedModel, !streaming {
                    Text(executedModel + (message.executedProvider.map { " · " + $0 } ?? ""))
                        .font(.caption).foregroundStyle(Palette.secondary).textSelection(.enabled)
                        .accessibilityLabel("Answered by \(executedModel)")
                }
                if message.role == "assistant", !message.text.isEmpty, !streaming {
                    HStack(spacing: 0) {
                        Button {
                            #if os(iOS)
                            UIPasteboard.general.string = message.text
                            #else
                            NSPasteboard.general.clearContents()
                            guard NSPasteboard.general.setString(message.text, forType: .string) else { return }
                            #endif
                            copied = true
                            copyID = UUID()
                            copyCount &+= 1
                        } label: {
                            Label {
                                Text(copied ? "Copied" : "Copy reply")
                            } icon: {
                                ZStack {
                                    Image(systemName: "doc.on.doc").opacity(copied ? 0 : 1)
                                    Image(systemName: "checkmark").opacity(copied ? 1 : 0)
                                }.animation(reduceMotion ? nil : BotMotion.feedback(duration: 0.15), value: copied)
                            }.frame(minWidth: replyControlSize, minHeight: replyControlSize)
                                .contentShape(Rectangle())
                        }
                            #if os(iOS)
                            .sensoryFeedback(.success, trigger: copyCount)
                            #else
                            .help(copied ? "Copied" : "Copy reply")
                            #endif
                            .task(id: copyID) {
                                guard let copyID else { return }
                                do { try await Task.sleep(for: .seconds(1.5)) }
                                catch { return }
                                guard !Task.isCancelled, self.copyID == copyID else { return }
                                copied = false
                                self.copyID = nil
                            }
                        ShareLink(item: message.text) {
                            Label("Share reply", systemImage: "square.and.arrow.up")
                                .frame(minWidth: replyControlSize, minHeight: replyControlSize)
                                .contentShape(Rectangle())
                        }
                            #if os(macOS)
                            .help("Share reply")
                            #endif
                        Button { prepareConcern() } label: {
                            Label("Report a concern", systemImage: "flag")
                                .frame(minWidth: replyControlSize, minHeight: replyControlSize)
                                .contentShape(Rectangle())
                        }
                            .accessibilityIdentifier("report-reply-concern")
                            #if os(macOS)
                            .help("Report a concern")
                            #endif
                    }
                    .labelStyle(.iconOnly).font(.subheadline).foregroundStyle(Palette.secondary)
                    .buttonStyle(BotPressStyle()).padding(.leading, replyControlInset)
                }
            }
            if message.role != "user" { Spacer(minLength: 0) }
        }
        #if os(macOS)
        .contextMenu { if canUseReplyActions { desktopReplyActions } }
        #endif
        .onChange(of: message.text) { _, _ in copied = false; copyID = nil }
        .onDisappear { copied = false; copyID = nil }
        .sheet(item: $reportedReply) { selected in ContentConcernView(reply: selected.text) }
    }

    private var replyControlSize: CGFloat {
        #if os(macOS)
        28
        #else
        44
        #endif
    }

    private struct ReportedReply: Identifiable {
        let id = UUID()
        let text: String
    }

    private func prepareConcern() { reportedReply = ReportedReply(text: message.text) }
    private var replyControlInset: CGFloat {
        #if os(macOS)
        -6
        #else
        -12
        #endif
    }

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
            // Copy feedback and other row state do not change the Markdown input.
            MarkdownMessage(text: message.text).equatable()
        }
    }

    #if os(macOS)
    private var canUseReplyActions: Bool { message.role == "assistant" && !message.text.isEmpty && !streaming }

    @ViewBuilder private var desktopReplyActions: some View {
        Button("Copy reply", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.text, forType: .string)
        }
        ShareLink(item: message.text) { Label("Share reply", systemImage: "square.and.arrow.up") }
        Button("Report a concern", systemImage: "flag") { prepareConcern() }
    }
    #endif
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
