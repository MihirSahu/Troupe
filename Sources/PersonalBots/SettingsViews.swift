import SwiftUI
import UniformTypeIdentifiers
import BotsCore

struct ConnectionView: View {
    private enum Field: Hashable { case name, address, username, password }
    private struct SharingRequest: Identifiable {
        let id = UUID()
        let profile: ServerProfile
    }
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var remember = true
    @State private var importing = false
    @State private var confirmSignOut = false
    @State private var botList = false
    @State private var sharingRequest: SharingRequest?
    @State private var connectAfterConsent = false
    @State private var connectionError: String?
    @State private var connectionErrorTitle = "Couldn’t connect"
    @FocusState private var focusedField: Field?

    private var canConnect: Bool {
        !model.connectionSettingsLocked && model.canAllowAISharing && !password.isEmpty
    }

    private var addressNote: String {
        if model.profile.usesHTTP {
            return "HTTP doesn’t encrypt your password or chats. Use it only on a network you trust, or with a VPN such as Tailscale."
        }
        // Wait until the person leaves the field before calling the address invalid.
        if focusedField != .address, !model.profile.url.isEmpty, (try? model.profile.validatedURL()) == nil {
            return BotsError.invalidAddress.localizedDescription
        }
        return "Enter the address of your Hermes Webapp."
    }

    var body: some View {
        NavigationStack {
            Form {
                if model.connectionSettingsLocked {
                    Section {
                        if model.connected {
                            Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        Button(model.connecting ? "Cancel connection and edit" : "Edit connection") {
                            password = ""; focusedField = nil
                            Task { await model.editConnection() }
                        }.accessibilityIdentifier("connection-edit")
                    }
                }
                Section {
                    TextField("Server address", text: $model.profile.url, prompt: Text(AddressPolicy.exampleAddress))
                        .focused($focusedField, equals: .address)
                        .submitLabel(.next).onSubmit { focusedField = .username }
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("connection-address")
                        #if os(iOS)
                        .textInputAutocapitalization(.never).keyboardType(.URL)
                        #endif
                } header: { Text("Server") } footer: {
                    Text(addressNote).accessibilityIdentifier("connection-address-note")
                }
                .disabled(model.connectionSettingsLocked)
                Section("Account") {
                    Group {
                        TextField("Username", text: $model.profile.username)
                            .focused($focusedField, equals: .username)
                            .submitLabel(.next).onSubmit { focusedField = .password }
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("connection-username")
                            #if os(iOS)
                            .textInputAutocapitalization(.never).textContentType(.username)
                            #endif
                        SecureField("Password", text: $password)
                            .focused($focusedField, equals: .password)
                            .submitLabel(.done).onSubmit { focusedField = nil }
                            .accessibilityIdentifier("connection-password")
                            #if os(iOS)
                            .textContentType(.password)
                            #endif
                        Toggle("Remember login", isOn: $remember).tint(Palette.switchOn)
                    }.disabled(model.connectionSettingsLocked)
                    if !model.connected {
                        Button(action: requestConnection) {
                            HStack {
                                Spacer()
                                if model.connecting { ProgressView().tint(.white) }
                                Text(model.connecting ? "Connecting…" : "Connect")
                                Spacer()
                            }.frame(minHeight: 32)
                        }
                        .buttonStyle(.borderedProminent).tint(Palette.sendAction)
                        .disabled(!canConnect)
                        .accessibilityIdentifier("connection-connect")
                    }
                    if let issue = model.connectionIssue, issue != AISharingConsent.requiredMessage {
                        Text(issue).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("connection-error")
                    }
                }
                Section {
                    DisclosureGroup("Connection options") {
                        TextField("Server name", text: $model.profile.name)
                            .focused($focusedField, equals: .name)
                            .submitLabel(.next).onSubmit { focusedField = .address }
                            .accessibilityIdentifier("connection-name")
                        Button("Import connection profile…") { focusedField = nil; importing = true }
                    }.disabled(model.connectionSettingsLocked)
                }
                Section {
                    NavigationLink("Data & privacy") {
                        ConnectionPrivacyView(model: model, clearLocalData: clearLocalData)
                    }.accessibilityIdentifier("connection-privacy")
                    Button("Your bot list") { focusedField = nil; botList = true }
                    NavigationLink("Help and About") { HelpAboutView(model: model) }
                        .accessibilityIdentifier("help-about")
                    NavigationLink("Prepare support report") { SupportReportView(model: model) }
                        .accessibilityIdentifier("support-report")
                }
                Section {
                    Button("Preview with sample bots") { model.preview(); dismiss() }
                    if model.connected || model.hasUnreadableCache || model.localCleanupNeeded {
                        Button(model.connected ? "Sign out and clear local data" : "Clear local data", role: .destructive) {
                            focusedField = nil; confirmSignOut = true
                        }
                    }
                }
            }
            .accessibilityIdentifier("connection-form")
            .scrollDismissesKeyboard(.interactively)
            #if os(macOS)
            .formStyle(.grouped).textFieldStyle(.roundedBorder)
            #endif
            .navigationTitle("Connection")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $botList) { BotListPreferencesView(model: model) }
            .sheet(item: $sharingRequest, onDismiss: {
                guard connectAfterConsent else { return }
                connectAfterConsent = false
                startConnection()
            }) { request in
                ConnectionSharingView(profile: request.profile) {
                    guard model.profile == request.profile, canConnect else { sharingRequest = nil; return }
                    try model.allowAISharing()
                    connectAfterConsent = true
                    sharingRequest = nil
                }
            }
            .onChange(of: model.profile) { _, profile in
                if let request = sharingRequest, request.profile != profile {
                    connectAfterConsent = false; sharingRequest = nil
                }
            }
            .onDisappear { connectAfterConsent = false }
            .confirmationDialog("Sign out and clear local data?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Clear local data", role: .destructive) { clearLocalData() }
                Button("Cancel", role: .cancel) { }
            } message: { Text("The saved login, AI-sharing consent, cached messages, and local drafts will be removed. Your bots and their server history stay on your server.") }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get(); let scope = url.startAccessingSecurityScopedResource(); defer { if scope { url.stopAccessingSecurityScopedResource() } }
                    try model.importProfile(Data(contentsOf: url))
                } catch { model.notice = error.localizedDescription }
            }
        }
        .alert(connectionErrorTitle, isPresented: Binding(get: { connectionError != nil }, set: { if !$0 { connectionError = nil } })) {
            Button("OK", role: .cancel) { connectionError = nil }
        } message: { Text(connectionError ?? "") }
        #if os(macOS)
        .frame(width: 600, height: 620)
        #endif
    }

    private func requestConnection() {
        guard canConnect else { return }
        focusedField = nil
        connectionError = nil; connectionErrorTitle = "Couldn’t connect"
        if model.hasAISharingConsent { startConnection() }
        else { sharingRequest = SharingRequest(profile: model.profile) }
    }

    private func startConnection() {
        guard canConnect, model.hasAISharingConsent else { return }
        Task {
            await model.connect(password: password, remember: remember)
            guard !Task.isCancelled else { return }
            if model.connected { password = ""; dismiss() }
            else { connectionError = model.connectionIssue }
        }
    }

    private func clearLocalData() {
        Task {
            await model.signOut()
            password = ""
            if let issue = model.notice {
                connectionErrorTitle = "Couldn’t clear all local data"
                connectionError = issue
                model.notice = nil
            }
        }
    }
}

private struct ConnectionSharingView: View {
    let profile: ServerProfile
    let allow: () throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Your server may use AI providers").font(.title2.bold())
                    VStack(alignment: .leading, spacing: 6) {
                        Text(profile.url).textSelection(.enabled)
                        Text("Account: \(profile.username)").foregroundStyle(.secondary)
                    }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16).background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
                    AISharingDisclosure()
                    NavigationLink("Privacy policy") { PrivacyPolicyView() }
                        .accessibilityIdentifier("privacy-policy")
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }.accessibilityIdentifier("connection-sharing-disclosure")
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Button {
                        do { try allow() }
                        catch { self.error = error.localizedDescription }
                    } label: {
                        Text("Allow and connect").frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.borderedProminent).tint(Palette.sendAction)
                        .accessibilityIdentifier("ai-sharing-allow")
                        .padding(20).background { ChromeSurface() }
                }
                .navigationTitle("Before you connect")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not now") { dismiss() } } }
                .alert("Couldn’t allow sharing", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button("OK", role: .cancel) { error = nil }
                } message: { Text(error ?? "") }
        }
        #if os(macOS)
        .frame(width: 520, height: 620)
        #endif
    }
}

private struct ConnectionPrivacyView: View {
    @Bindable var model: AppModel
    let clearLocalData: () -> Void
    @State private var confirmRevoke = false
    var body: some View {
        Form {
            Section("Sharing with Hermes") {
                if model.hasAISharingConsent {
                    Label("Allowed for this server and account", systemImage: "checkmark.shield")
                        .accessibilityIdentifier("ai-sharing-allowed")
                    Button("Revoke consent and sign out", role: .destructive) { confirmRevoke = true }
                        .disabled(model.connecting)
                } else { Text("Permission is requested when you connect to a server and account.") }
                AISharingDisclosure()
            }
            Section("On this device") {
                Text("Recent chats and drafts stay on this device. Remember login saves your credentials securely in Keychain. Sign out to clear local data; server history and uploaded files stay on your server.")
                Text("Troupe has no publisher account, analytics, or remote push notifications. Activity notifications appear inside the app.")
            }
            Section {
                NavigationLink("Privacy policy") { PrivacyPolicyView() }
                    .accessibilityIdentifier("privacy-policy")
                NavigationLink("Open-source licenses") { LicenseNoticesView() }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .accessibilityIdentifier("connection-privacy-form")
        .navigationTitle("Data & privacy")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .confirmationDialog("Revoke AI data sharing?", isPresented: $confirmRevoke, titleVisibility: .visible) {
            Button("Revoke consent and sign out", role: .destructive) { clearLocalData() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Troupe will disconnect and clear its saved login, consent, cached messages, and drafts. This cannot recall content already sent or stop work running on your server.")
        }
    }
}

private struct AISharingDisclosure: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Messages, selected photos and files, and responses to bot questions and approval requests go to your Hermes server. It may forward them to the AI providers and integrations configured there, which may retain that content.")
            Text("Files upload as soon as you select them. Review your server’s providers before sharing sensitive information. Troupe does not relay your chats through a publisher service.")
                .foregroundStyle(.secondary)
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}

enum AppNotices {
    static var licenses: String? { textResource("ThirdPartyNotices") }
    static var privacyPolicy: String? { textResource("PrivacyPolicy") }

    private static func textResource(_ name: String) -> String? {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: name, withExtension: "txt") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

struct LicenseNoticesView: View {
    var body: some View {
        Group {
            if let text = AppNotices.licenses {
                ScrollView {
                    Text(text)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .accessibilityIdentifier("license-notices")
                }
            } else {
                ContentUnavailableView("Licenses unavailable", systemImage: "doc.text",
                    description: Text("The bundled license notices could not be loaded."))
            }
        }
        .navigationTitle("Open-source licenses")
    }
}

struct BotListPreferencesView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.bots) { bot in
                        HStack(spacing: 12) {
                            IdentityFace(bot: bot, size: 34)
                            VStack(alignment: .leading) {
                                Text(bot.name)
                                if bot.isHidden { Text("Hidden on this device").font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Menu {
                                Button(bot.isPinned ? "Unpin" : "Pin") { model.setLocalFlag(bot, key: "pinned", value: !bot.isPinned) }
                                Button(bot.isHidden ? "Show bot" : "Hide bot") { model.setLocalFlag(bot, key: "hidden", value: !bot.isHidden) }
                            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                            .accessibilityLabel("Display preferences for \(bot.name)")
                        }
                    }
                } footer: {
                    Text("Pins and visibility are saved on this device. Hidden bots keep running. Ask a bot in chat to change its instructions or routines.")
                }
            }.navigationTitle("Your bot list")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 520, height: 600)
        #endif
    }
}
