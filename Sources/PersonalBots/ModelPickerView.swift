import SwiftUI
import BotsCore

struct ModelPickerView: View {
    @Bindable var model: AppModel
    let target: AttachmentTarget
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: ModelCatalog?
    @State private var issue: String?
    @State private var loading = true
    @State private var refresh = 0
    @State private var search = ""

    var body: some View {
        NavigationStack {
            Group {
                if loading && catalog == nil {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading models…").foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("model-loading")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { modelList }
            }
            .searchable(text: $search, prompt: "Find a model or provider")
            .navigationTitle("Conversation model")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(model.changingModel) }
                ToolbarItem(placement: .primaryAction) {
                    Button { refresh += 1 } label: { Label("Refresh models", systemImage: "arrow.clockwise") }
                        .disabled(loading || model.changingModel).accessibilityIdentifier("refresh-models")
                }
            }
            .task(id: refresh) { await load(refreshing: refresh > 0) }
            .onChange(of: model.isCurrent(target)) { _, valid in if !valid { dismiss() } }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 420)
        #endif
    }

    private var modelList: some View {
        List {
            Section {
                Button { select(nil) } label: {
                    HStack {
                        Text("Bot default")
                        Spacer()
                        if model.conversationModel != nil && model.selectedModel == nil { Image(systemName: "checkmark") }
                    }.foregroundStyle(.primary)
                }.disabled(loading || model.changingModel || model.working || model.conversationModel == nil || !model.isCurrent(target) || model.sending)
                    .accessibilityIdentifier("model-default")
            } footer: {
                Text("Messages in this conversation use the choice saved on your Hermes server until you select another model or Bot default.")
            }
            if let issue {
                Section {
                    Text(issue).foregroundStyle(.secondary)
                    Button("Try again") { refresh += 1 }.disabled(loading || model.changingModel)
                }
            }
            if let catalog {
                ForEach(catalog.providers) { provider in
                    let models = matchingModels(provider)
                    if !models.isEmpty {
                        Section(provider.name) {
                            ForEach(models, id: \.self) { name in
                                let route = ModelRoute(model: name, provider: provider.id)
                                Button { select(route) } label: {
                                    HStack {
                                        Text(name).lineLimit(2).truncationMode(.middle)
                                        Spacer()
                                        if provider.unavailable.contains(name) { Text("Unavailable").font(.caption).foregroundStyle(.secondary) }
                                        else if model.selectedModel == route { Image(systemName: "checkmark") }
                                    }.foregroundStyle(.primary)
                                }.disabled(provider.unavailable.contains(name) || loading || model.changingModel || model.working || !model.isCurrent(target) || model.sending)
                                    .accessibilityIdentifier("model-option-" + provider.id + "-" + name)
                            }
                            if let warning = provider.warning, !warning.isEmpty {
                                Text(warning).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if catalog.providers.allSatisfy({ matchingModels($0).isEmpty }) {
                    Text(search.isEmpty ? "No authenticated models are available. Configure a provider on your Hermes server, then refresh." : "No matching models.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func matchingModels(_ provider: ModelCatalog.Provider) -> [String] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !provider.name.localizedCaseInsensitiveContains(query), !provider.id.localizedCaseInsensitiveContains(query) else { return provider.models }
        return provider.models.filter { $0.localizedCaseInsensitiveContains(query) }
    }
    private func load(refreshing: Bool) async {
        loading = true; issue = nil
        do {
            let options = try await model.modelOptions(for: target, refresh: refreshing)
            guard !Task.isCancelled, model.isCurrent(target) else { return }
            catalog = options; loading = false
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled, model.isCurrent(target) else { return }
            issue = error.localizedDescription; loading = false
        }
    }
    private func select(_ route: ModelRoute?) {
        Task {
            do { try await model.selectModel(route, target: target); dismiss() }
            catch is CancellationError { dismiss() }
            catch { issue = error.localizedDescription }
        }
    }
}
