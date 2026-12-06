import SwiftUI
import UniformTypeIdentifiers

struct ContentConcernView: View {
    let reply: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ContentConcernReport
    @State private var preview: String?
    @State private var exporting = false
    @State private var exportError = false
    private let app = AppInformation.current

    init(reply: String) {
        self.reply = reply
        _draft = State(initialValue: ContentConcernReport(selectedReply: reply))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Prepare a report for Troupe's publisher, \(AppContact.publisher). Describe the concern, review the report, then export it if you choose. Nothing is sent automatically.")
                    Text("Troupe cannot remove content or stop work on your server through this report. For immediate server or model changes, contact your server administrator.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Concern") {
                    Picker("Category", selection: $draft.category) {
                        ForEach(ContentConcernReport.Category.allCases) { category in
                            Text(category.rawValue).tag(category)
                        }
                    }
                    TextField("Describe the concern", text: $draft.details, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("content-concern-details")
                    Toggle("Include this reply", isOn: $draft.includeReply).tint(Palette.switchOn)
                        .accessibilityIdentifier("content-concern-include-reply")
                    if draft.includeReply {
                        TextField("Reply excerpt — remove private information", text: $draft.selectedReply, axis: .vertical)
                            .lineLimit(3...12)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("content-concern-reply")
                    }
                    Text("The reply is excluded until you choose to include it. You can edit the included copy to remove private information; your chat stays unchanged. Do not include passwords, API keys, or private server addresses.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Review report") { preview = draft.text(app: app) }
                        .disabled(!draft.canReview)
                        .accessibilityIdentifier("content-concern-review")
                }
                if let preview {
                    Section("Review before exporting") {
                        Text(preview).font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("content-concern-preview")
                        Button("Export report…", systemImage: "square.and.arrow.up") { exporting = true }
                            .accessibilityIdentifier("content-concern-export")
                        Link("Open support email", destination: AppContact.emailURL(for: .contentConcern))
                        Text(AppContact.email).textSelection(.enabled)
                        Text("Exporting only saves a text file. To submit it, open your email app and manually attach the file you reviewed. Opening the email link does not attach the report. If no email app is configured, copy the address above.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(exporting)
            .scrollDismissesKeyboard(.interactively)
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .accessibilityIdentifier("content-concern-form")
            .navigationTitle("Report a concern")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onChange(of: draft) { _, _ in preview = nil }
        .fileExporter(isPresented: $exporting, document: preview.map { SupportReportDocument(text: $0) },
                      contentType: .plainText, defaultFilename: "Troupe-content-concern") { result in
            if case .failure = result { exportError = true }
        }
        .alert("Couldn’t export report", isPresented: $exportError) {
            Button("OK", role: .cancel) { }
        } message: { Text("The report could not be saved. Try another location.") }
        #if os(macOS)
        .frame(width: 620, height: 680)
        #endif
    }
}
