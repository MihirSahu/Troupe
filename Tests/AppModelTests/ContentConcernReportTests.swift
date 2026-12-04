import Foundation
import Testing
@testable import PersonalBots

struct ContentConcernReportTests {
    private let app = AppInformation(version: "0.1.0", build: "1", platform: "Fixture", operatingSystem: "26.0.0")

    @Test func `reply contents are opt in and excluded again when permission is removed`() {
        let privateReply = "Private reply with https://private-server.invalid and private-user"
        var report = ContentConcernReport(selectedReply: privateReply)
        #expect(!report.canReview)
        #expect(!report.text(app: app).contains(privateReply))
        report.details = "  This advice may cause harm.\n"
        report.category = .unsafeAdvice
        #expect(report.canReview)
        let withoutReply = report.text(app: app)
        #expect(withoutReply.contains("This advice may cause harm."))
        #expect(!withoutReply.contains("private-server") && !withoutReply.contains("private-user"))
        report.includeReply = true
        let reviewed = report.text(app: app)
        #expect(reviewed.contains(privateReply))
        report.includeReply = false
        #expect(!report.text(app: app).contains(privateReply))
        #expect(reviewed.contains(privateReply)) // Previously reviewed text is a value snapshot.
    }

    @Test func `empty concerns cannot be reviewed and selecting an empty reply does not bypass it`() {
        var report = ContentConcernReport(selectedReply: "")
        report.details = " \n\t"
        report.includeReply = true
        #expect(!report.canReview)
        report.details = "A description without conversation content."
        #expect(report.canReview)
    }

    @Test func `redacting a captured reply removes private content from the exported copy`() {
        let original = "Unsafe advice addressed to secret-account at https://private-host.invalid"
        var report = ContentConcernReport(selectedReply: original)
        report.includeReply = true
        report.selectedReply = "Unsafe advice addressed to [redacted]"
        let text = report.text(app: app)
        #expect(text.contains("Unsafe advice addressed to [redacted]"))
        #expect(!text.contains("secret-account") && !text.contains("private-host"))
        #expect(original.contains("secret-account"))
    }

    @Test func `only the captured reply is used and email links never carry report contents`() throws {
        var currentReply = "The selected reply"
        var report = ContentConcernReport(selectedReply: currentReply)
        report.includeReply = true
        report.details = "User's description with secret@example.invalid"
        currentReply = "A later reply that must not replace the selected text"
        let text = report.text(app: app)
        #expect(text.contains("The selected reply"))
        #expect(!text.contains(currentReply))
        let url = try #require(URLComponents(url: AppContact.emailURL(for: .contentConcern), resolvingAgainstBaseURL: false))
        #expect(url.scheme == "mailto" && url.path == AppContact.email)
        #expect(url.queryItems?.map(\.name) == ["subject"])
        #expect(!url.string!.contains("secret") && !url.string!.contains("selected"))
    }
}
