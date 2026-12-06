import SwiftUI
import UniformTypeIdentifiers

struct HelpAboutView: View {
    let model: AppModel
    private let app = AppInformation.current

    var body: some View {
        Form {
            Section("About Troupe") {
                Text("Your bots. Your server.").font(.headline)
                LabeledContent("Version", value: "\(app.version) (\(app.build))")
                Text("A native client for your own Hermes installation. Troupe does not host your bots or provide model credits.")
            }
            Section("Connect your server") {
                Text("Use your Hermes Webapp’s address and built-in username and password login on a trusted network. HTTPS is recommended, because HTTP doesn’t encrypt your password or chats. OAuth-only login is not supported. For private servers, ensure your device has access to the server’s network before connecting.")
                Text("In Connection, enter your server address, username and password, then tap Connect. If permission is needed, review the disclosure and choose Allow and connect. Remember login saves credentials securely on this device. Sharing details and revocation are in Data & privacy.")
                Text("Tested with Hermes 0.23.3 and its gateway-hosted Webapp. Other versions may expose different APIs.")
            }
            Section("Troubleshooting") {
                DisclosureGroup("I can’t connect") {
                    Text("Open the dashboard in your browser to check its address, reachability, and password login. Check your network connection and try again in Connection. Changing the server or account requires fresh AI-sharing consent.")
                    Text("An unsupported sign-in message means that dashboard does not advertise built-in password login. Ask your server administrator to check its authentication settings.")
                }
                DisclosureGroup("My bot list is empty") {
                    Text("Create or enable bots in Hermes Bot Mode on your server, then refresh Troupe’s bot list. Troupe uses the bots available to the dashboard account you connected.")
                }
                DisclosureGroup("My chat is offline or a reply is missing") {
                    Text("Saved chats remain readable offline. Restore your network connection, then reconnect. Refresh the conversation to retrieve the server’s latest history. Check an uncertain send against server history before sending it again.")
                }
            }
            Section("Files, routines, and notifications") {
                Text("Files and photos upload to Hermes when selected, before you send a message. The per-file limit is 12 MiB. Removing a selected attachment does not delete the uploaded file from your server.")
                Text("Routines run on your Hermes server. Closing Troupe does not stop them. This version shows activity in the app; remote push notifications are not configured.")
            }
            Section("Your data") {
                NavigationLink("Privacy policy") { PrivacyPolicyView() }
                Text("Recent chats and drafts are cached on this device and may be included in device backups. Messages and files go directly to your server and may be forwarded to its configured model providers and integrations.")
                Text("Sign out in Connection to remove Troupe’s saved login, consent, cached chats, and drafts. This does not delete server history, uploaded files, or existing backups, or stop work already running on your server. If cleanup fails, retry it before using another account.")
                Text("If login removal fails, Troupe keeps the server addresses needed to retry cleanup after restarting. A pending cleanup blocks sign-in until it finishes.")
            }
            Section("Support") {
                LabeledContent("Publisher", value: AppContact.publisher)
                Link("Support website", destination: AppContact.support)
                    .accessibilityIdentifier("support-website")
                Link("Email support", destination: AppContact.emailURL(for: .support))
                    .accessibilityIdentifier("email-support")
                Link("Privacy questions", destination: AppContact.emailURL(for: .privacy))
                Text(AppContact.email).textSelection(.enabled)
                Link("Publisher website", destination: AppContact.website)
                Text("Email links open your email app without attaching chats or reports. If no email app is configured, copy the address above. To report a concerning reply, long-press it (on a Mac, right-click and choose Reply details), choose Report a concern, review a local report, and choose whether to export and email it.")
                    .font(.footnote).foregroundStyle(.secondary)
                NavigationLink("Prepare support report") { SupportReportView(model: model) }
                    .accessibilityIdentifier("help-support-report")
                NavigationLink("Open-source licenses") { LicenseNoticesView() }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .accessibilityIdentifier("help-form")
        .navigationTitle("Help and About")
    }
}

struct SupportReportView: View {
    let model: AppModel
    @State private var report: SupportReport
    @State private var exporting = false
    @State private var exportError: String?

    init(model: AppModel) {
        self.model = model
        _report = State(initialValue: model.supportReport())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Review before exporting").font(.headline)
                Text("This report contains the app and OS versions and technical connection and storage status. It excludes your server address, account, chats, files, and credentials. Exporting saves the text below to a location you choose; nothing is sent automatically.")
                Text(report.text)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("support-report-preview")
                Button("Refresh report") { report = model.supportReport() }
                    .disabled(exporting)
                Button("Export report…", systemImage: "square.and.arrow.up") { exporting = true }
                    .accessibilityIdentifier("support-report-export")
                Link("Email support", destination: AppContact.emailURL(for: .support))
                Text(AppContact.email).textSelection(.enabled)
                Text("To send a report, export it, then manually attach the reviewed file in your email app. This email link does not attach anything.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .accessibilityIdentifier("support-report-scroll")
        .navigationTitle("Support report")
        .fileExporter(isPresented: $exporting, document: SupportReportDocument(text: report.text),
                      contentType: .plainText, defaultFilename: "Troupe-support") { result in
            if case .failure = result { exportError = "The report could not be saved. Try another location." }
        }
        .alert("Couldn’t export report", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) { exportError = nil }
        } message: { Text(exportError ?? "") }
    }
}

struct SupportReportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let text: String

    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        self.text = text
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
