import Foundation
import Testing
@testable import BotsCore

struct ChatTranscriptTests {
    private static func imageContext(_ reference: String, path: String) -> String {
        "📎 \(reference) (image/jpeg, 3.5 MB) — binary file, not inlined as text. It is available on disk at `\(path)`. Use your tools to work with it (read or convert it, extract its text, or view/render it as needed); do not tell the user the file type is unsupported."
    }

    @Test(arguments: ["Photo.jpeg", "My photo.PNG", "Bedroom [1].heic"])
    func `image uploads show a label without rewriting delivery history`(_ name: String) throws {
        let path = "/opt/data/profiles/property/attachments/" + name
        let ref = "@file:`\(path)`"
        let raw = "I like these shelves.\n\(ref)\n\n--- Attached Context ---\n\n" + Self.imageContext(ref, path: path)
        let message = ChatMessage(id: "upload", role: "user", text: raw)
        let displayed = try #require(message.displayMessage())
        #expect(displayed.text == "I like these shelves.\n📷 Image uploaded: \(name)")
        #expect(displayed.id == message.id && displayed.role == "user")
        #expect(message.text == raw)
        #expect(PendingSubmission(text: raw, previousMessageIDs: []).isConfirmed(in: [message]))
        #expect(ChatMessage.displayText(raw) == displayed.text)
    }

    @Test func `mixed attachments preserve document content and image examples stay literal`() {
        let path = "/opt/data/profiles/health/attachments/Photo.jpeg"
        let ref = "@file:\(path)"
        let document = "📎 @file:/opt/data/profiles/health/attachments/report.pdf (application/pdf, 2 KB) — report contents"
        let raw = ref + "\n@file:/opt/data/profiles/health/attachments/report.pdf\n\n--- Attached Context ---\n\n" + Self.imageContext(ref, path: path) + "\n" + document
        let visible = ChatMessage.displayText(raw)
        #expect(visible.contains("📷 Image uploaded: Photo.jpeg"))
        #expect(visible.contains(document))
        #expect(visible.contains("--- Attached Context ---"))
        #expect(!visible.contains("binary file, not inlined"))
        for ordinary in ["Example: " + ref, "```text\n" + ref + "\n```", "> " + ref,
                         "@file:/opt/data/profiles/health/notes/diagram.png", "@file:/tmp/photo.png"] {
            #expect(ChatMessage.displayText(ordinary) == ordinary)
        }
        #expect(ChatMessage.displayText(ref) == "📷 Image uploaded: Photo.jpeg")
    }

    @Test(arguments: ["`", "\"", "'"])
    func `quoted image references and metadata-only history use the same label`(_ quote: String) {
        let path = "/opt/data/profiles/property/attachments/My photo.jpg"
        let ref = "@file:\(quote)\(path)\(quote)"
        #expect(ChatMessage.displayText(ref) == "📷 Image uploaded: My photo.jpg")
        let raw = "--- Attached Context ---\n\n" + Self.imageContext(ref, path: path)
        #expect(ChatMessage.displayText(raw) == "📷 Image uploaded: My photo.jpg")
    }

    @Test func `image formatting preserves indented code and nested fence examples`() {
        let ref = "@file:/opt/data/profiles/property/attachments/example.png"
        for example in ["    " + ref, "\t" + ref,
                        "~~~markdown\n```text\n" + ref + "\n```\n~~~",
                        "````markdown\n```text\n" + ref + "\n```\n````",
                        "```text\n~~~\n" + ref + "\n~~~\n```"] {
            #expect(ChatMessage.displayText(example) == example)
            // A real upload after a closing fence must still get its label.
            let raw = example + "\n\n" + ref
            #expect(ChatMessage.displayText(raw) == example + "\n\n📷 Image uploaded: example.png")
        }
    }

    @Test func `image formatting does not remove a user written context heading`() {
        let ref = "@file:/opt/data/profiles/property/attachments/example.png"
        for tail in ["\n\n--- Attached Context ---", "\n```text\n--- Attached Context ---"] {
            #expect(ChatMessage.displayText(ref + tail) == "📷 Image uploaded: example.png" + tail)
        }
    }

    @Test func `native flattened and truncated attachment previews never expose paths`() throws {
        let path = "/opt/data/profiles/property/attachments/Photo.jpeg"
        let ref = "@file:\(path)"
        for caption in ["", "I like these shelves.\n", "Explain @file: syntax.\n"] {
            let raw = caption + ref + "\n\n--- Attached Context ---\n\n" + Self.imageContext(ref, path: path)
            let flat = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var bot = Bot.samples[0]
            bot.preview = String(flat.prefix(80)) + "..."
            #expect(bot.displayPreview == (caption.isEmpty ? "📷 Image uploaded: Photo.jpeg" : caption.trimmingCharacters(in: .newlines)))
            let cached = try JSONDecoder().decode(Bot.self, from: JSONEncoder().encode(bot))
            #expect(cached.displayPreview == bot.displayPreview)
        }
        let longRef = "@file:`/opt/data/profiles/property/attachments/" + String(repeating: "x", count: 100) + ".png`"
        #expect(ChatMessage.previewText(String(longRef.prefix(80)) + "...") == "📎 Attachment")
        #expect(ChatMessage.previewText("@file:/opt/data/profiles/mail/attachments/report.pdf") == "📎 Attachment")
        for literal in ["Example: `\(ref)`", "```text " + ref, "~~~text " + ref,
                        "What does @file: mean?", "Use @file: syntax to attach files."] {
            #expect(ChatMessage.previewText(literal) == literal)
        }
    }

    private static func scheduled(_ name: String, output: String) -> String {
        "[Cronjob \"\(name)\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\n\(output)"
    }

    @Test(arguments: ["health", "dr-eclair", "planner", "mail", "budget", "home", "discover", "habits", "travel"])
    func `scheduled inputs stay hidden while the owning bot reply remains visible`(_ bot: String) throws {
        let output = "Time for your afternoon break 🥣 Reply done or skip."
        let raw = Self.scheduled(bot + "-routine", output: output)
        let history = try ChatMessage.history(.object(["messages": .array([
            .object(["id": .string("scheduled"), "role": .string("user"), "content": .string(raw), "display_kind": .string("internal_notification")]),
            .object(["id": .string("reply"), "role": .string("assistant"), "content": .string(output + " 🌙")])
        ])]))
        let original = try #require(history.first)
        let displayed = history.compactMap { $0.displayMessage() }
        #expect(displayed.map(\.id) == ["reply"])
        #expect(displayed.first?.role == "assistant")
        #expect(displayed.first?.text == output + " 🌙")
        #expect(original.displayKind == "internal_notification")
        #expect(original.role == "user" && original.text == raw)
        #expect(PendingSubmission(text: raw, previousMessageIDs: []).isConfirmed(in: history))
    }

    @Test(arguments: ["user", "assistant"])
    func `legacy cached scheduler envelopes stay hidden without losing the actual reply`(_ role: String) throws {
        let raw = Self.scheduled("evening-plants", output: "Water the plants this evening.")
        // Old caches predate displayKind, including envelopes previously received as assistant events.
        let old: JSONValue = .array([
            .object(["id": .string("input"), "role": .string(role), "text": .string(raw)]),
            .object(["id": .string("reply"), "role": .string("assistant"), "text": .string("Water the plants this evening. 🌙")])
        ])
        let cached = try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode(old))
        #expect(cached.first?.text == raw && cached.first?.displayKind == nil)
        #expect(cached.compactMap { $0.displayMessage() }.map(\.id) == ["reply"])
    }

    @Test(arguments: ["hidden", "internal_notification"])
    func `internal message typing survives a cache round trip without requiring a scheduler wrapper`(_ kind: String) throws {
        let original = ChatMessage(id: "notice", role: "user", text: "A scheduled checkpoint completed.", displayKind: kind)
        let cached = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(original))
        #expect(cached == original && cached.displayMessage() == nil)
        #expect(ChatMessage(role: "assistant", text: original.text).displayMessage()?.text == original.text)
    }

    @Test func `streamed scheduler envelopes stay hidden and actual replies stream normally`() {
        for name in ["afternoon-break", "weekly [check-in]", "weekly \"check-in\""] {
            let header = Self.scheduled(name, output: "")
            for length in 1...header.count {
                let partial = ChatMessage(role: "assistant", text: String(header.prefix(length)))
                #expect(partial.displayMessage(streaming: true) == nil)
            }
        }
        let header = Self.scheduled("afternoon-break", output: "")
        let streamed = ChatMessage(role: "assistant", text: header + "Time for")
        #expect(streamed.displayMessage(streaming: true) == nil)
        #expect(ChatMessage(role: "assistant", text: "Time for").displayMessage(streaming: true)?.text == "Time for")
        #expect(ChatMessage(role: "user", text: header).displayMessage() == nil)
    }

    @Test func `scheduler formatting preserves ordinary messages quoted headers and markdown`() {
        let ordinary = ["[Just a note]", "[Cronjob \"example\"] is a label.",
                        "A quoted example:\n" + Self.scheduled("sample", output: "Example"),
                        "```text\n" + Self.scheduled("sample", output: "Example") + "\n```"]
        for text in ordinary {
            let message = ChatMessage(role: "user", text: text)
            #expect(message.displayMessage()?.text == text)
            #expect(message.displayMessage()?.role == "user")
        }
        let output = "    indented code\n\n| Item | Status |\n| --- | --- |\n| Habit | Unknown |\n"
        #expect(ChatMessage.displayText(Self.scheduled("review", output: output)) == output)
        #expect(ChatMessage.displayText(Self.scheduled("review", output: "Reminder").replacingOccurrences(of: "\n", with: "\r\n")) == "Reminder")
        #expect(ChatMessage.displayText("[") == "[")
    }

    @Test func `roster previews hide full and truncated scheduler wrappers including cached bots`() throws {
        var bot = Bot.samples[0]
        bot.preview = Self.scheduled("weekly", output: "Your weekly review is ready.")
        #expect(bot.displayPreview == "Your weekly review is ready.")
        let cached = try JSONDecoder().decode(Bot.self, from: JSONEncoder().encode(bot))
        #expect(cached.displayPreview == bot.displayPreview)
        bot.preview = String(Self.scheduled("weekly", output: "").prefix(90))
        #expect(bot.displayPreview == "Scheduled update")
        bot.preview = "[Just a note]"
        #expect(bot.displayPreview == bot.preview)
    }

    @Test func `history shows conversation text and excludes tool calls results and system messages`() throws {
        let value: JSONValue = .object(["messages": .array([
            .object(["id": .string("user"), "role": .string("user"), "content": .string("Log lunch")]),
            .object(["role": .string("assistant"), "tool_calls": .array([.object(["name": .string("write_file")])])]),
            .object(["role": .string("tool"), "content": .string(#"{"bytes_written":749,"verified":true}"#)]),
            .object(["role": .string("function"), "content": .string("internal result")]),
            .object(["role": .string("system"), "content": .string("internal instructions")]),
            .object(["id": .string("reply"), "role": .string("assistant"), "content": .array([
                .object(["type": .string("text"), "text": .string("Lunch saved.")]),
                .object(["type": .string("tool_use"), "text": .string("internal call")]),
                .object(["type": .string("tool_result"), "content": .string("internal result")])
            ])]),
            .object(["id": .string("json"), "role": .string("assistant"), "content": .string(#"{"example":"requested JSON reply"}"#)])
        ])])
        let messages = try ChatMessage.history(value)
        #expect(messages.map(\.id) == ["user", "reply", "json"])
        #expect(messages.map(\.text) == ["Log lunch", "Lunch saved.", #"{"example":"requested JSON reply"}"#])
    }
}
