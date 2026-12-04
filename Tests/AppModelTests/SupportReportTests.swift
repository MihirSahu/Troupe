import Foundation
import Testing
import BotsCore
@testable import PersonalBots

@Suite @MainActor struct SupportReportTests {
    private let app = AppInformation(version: "0.1.0", build: "1", platform: "Fixture", operatingSystem: "26.0.0")

    @Test func `support reports omit private state and never read credentials or create a transport`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var credentialCalls = 0
        var transportCalls = 0
        let model = AppModel(directory: directory, credentials: CredentialAccess(
            load: { _ in credentialCalls += 1; return SavedCredential(username: "secret-account", password: "secret-password") },
            save: { _, _ in credentialCalls += 1 }, remove: { _ in credentialCalls += 1 }),
            makeTransport: { _ in transportCalls += 1; fatalError("Report must not create a transport") })
        model.profile = ServerProfile(name: "secret-server", url: "https://secret-host.invalid/private-path", username: "secret-account")
        model.messages = [ChatMessage(role: "user", text: "secret-message")]
        model.draft = "secret-draft"
        model.notice = "secret-error"
        model.activity = ["secret-activity"]
        let snapshot = model.supportReport(app: app)
        try model.allowAISharing()
        let file = directory.appendingPathComponent("presentation.json")
        let before = try Data(contentsOf: file)
        let allowed = model.supportReport(app: app)
        #expect(try Data(contentsOf: file) == before)
        #expect(credentialCalls == 0 && transportCalls == 0)
        #expect(snapshot.sharingAllowed == false && allowed.sharingAllowed)
        #expect(snapshot.address == .https && snapshot.connection == .disconnected)
        for privateValue in ["secret-server", "secret-host", "private-path", "secret-account", "secret-password", "secret-message", "secret-draft", "secret-error", "secret-activity"] {
            #expect(!allowed.text.contains(privateValue))
        }
        model.profile = ServerProfile(url: "https://another-private.invalid", username: "another-private-account")
        #expect(model.supportReport(app: app) == snapshot)
    }

    @Test(arguments: [
        ("", SupportReport.Address.notConfigured),
        ("https://fixture.invalid/path", .https),
        ("http://localhost:9119", .invalid),
        ("http://untrusted.invalid", .invalid),
        ("not a URL", .invalid)
    ])
    func `address classification never includes the address`(_ value: String, _ expected: SupportReport.Address) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(directory: directory)
        model.profile.url = value
        let report = model.supportReport(app: app)
        #expect(report.address == expected)
        if !value.isEmpty { #expect(!report.text.contains(value)) }
        model.connecting = true
        #expect(model.supportReport(app: app).connection == .connecting)
        model.demo = true
        #expect(model.supportReport(app: app).connection == .sample)
    }

    @Test func `an unreadable cache is represented without its contents`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("private-corrupt-cache".utf8).write(to: directory.appendingPathComponent("presentation.json"))
        let report = AppModel(directory: directory).supportReport(app: app)
        #expect(report.unreadableCache)
        #expect(!report.text.contains("private-corrupt-cache"))
    }
}
