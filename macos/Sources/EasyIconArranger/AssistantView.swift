import LayoutAgent
import SwiftUI

/// The toolbar popover of the AI assistant: a request in words, the answer's
/// summary and a way to undo it.
struct AssistantView: View {
    @Environment(AppStore.self) private var store
    @AppStorage(AIProvider.defaultsKey) private var providerRaw = AIProvider.apple.rawValue
    @FocusState private var focused: Bool

    private var provider: AIProvider { AIProvider(rawValue: providerRaw) ?? .apple }

    private var modelName: String {
        guard let c = provider.cloud else { return provider.displayName }
        let m = UserDefaults.standard.string(forKey: AIProvider.modelKey(c)) ?? ""
        return provider.displayName + ", " + (m.isEmpty ? c.defaultModel : m)
    }

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 12) {
            Label(L("ai.title"), systemImage: "sparkles")
                .font(.headline)
            TextField(L("ai.prompt"), text: $store.aiRequest, axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .disabled(store.aiRunning)
                .onSubmit { store.runAssistant() }
            HStack {
                Text(L("ai.using", modelName))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                SettingsLink { Text(L("ai.settings")).font(.caption) }
                    .buttonStyle(.link)
                Spacer()
                if store.aiRunning {
                    ProgressView().controlSize(.small)
                    Button(L("ai.stop")) { store.stopAssistant() }
                } else {
                    Button(L("ai.run")) { store.runAssistant() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(store.aiRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.phase != .ready)
                }
            }
            if store.aiRunning {
                Text(L("ai.working")).font(.callout).foregroundStyle(.secondary)
            }
            if let e = store.aiError {
                Label(e, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let s = store.aiSummary {
                VStack(alignment: .leading, spacing: 8) {
                    Text(s).font(.callout).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text(L("ai.note")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if store.canUndoAssistant {
                            Button(L("ai.undo")) { store.undoAssistant() }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            }
        }
        .padding(16)
        .frame(width: 420)
        .onAppear { focused = true }
    }
}

/// Settings window (Command-comma): the AI assistant's provider and keys.
struct SettingsView: View {
    @AppStorage(L10n.languageKey) private var language = L10n.system
    @AppStorage(AIProvider.defaultsKey) private var providerRaw = AIProvider.apple.rawValue
    @State private var key = ""
    @State private var model = ""
    @State private var hasKey = false
    @State private var keyError: String?
    @State private var checking = false
    @State private var check: (ok: Bool, text: String)?

    private var provider: AIProvider { AIProvider(rawValue: providerRaw) ?? .apple }

    var body: some View {
        Form {
            Section {
                Picker(L("set.ai.provider"), selection: $providerRaw) {
                    ForEach(AIProvider.allCases) { p in Text(p.displayName).tag(p.rawValue) }
                }
                if let cloud = provider.cloud {
                    LabeledContent(L("set.ai.key")) {
                        VStack(alignment: .trailing, spacing: 6) {
                            SecureField(L("set.ai.key"), text: $key, prompt: Text(hasKey ? "••••••••" : ""))
                                .labelsHidden()
                                .frame(maxWidth: .infinity)
                                .onSubmit { saveKey(cloud) }
                            HStack {
                                Label(hasKey ? L("set.ai.key.saved") : L("set.ai.key.none"),
                                      systemImage: hasKey ? "checkmark.circle.fill" : "key")
                                    .font(.caption)
                                    .foregroundStyle(hasKey ? Color.green : Color.secondary)
                                Spacer()
                                if hasKey {
                                    Button(L("set.ai.key.check")) { checkKey(cloud) }
                                        .disabled(checking)
                                    Button(L("set.ai.key.remove"), role: .destructive) {
                                        Keychain.delete(cloud.rawValue)
                                        refresh()
                                    }
                                }
                                Button(L("set.ai.key.save")) { saveKey(cloud) }
                                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            if let keyError {
                                Text(keyError).font(.caption).foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if checking {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text(L("set.ai.key.checking")).font(.caption).foregroundStyle(.secondary)
                                }
                            } else if let check {
                                Text(check.text)
                                    .font(.caption)
                                    .foregroundStyle(check.ok ? Color.green : Color.red)
                                    .multilineTextAlignment(.trailing)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    TextField(L("set.ai.model"), text: $model, prompt: Text(cloud.defaultModel))
                        .onChange(of: model) { _, v in
                            let t = v.trimmingCharacters(in: .whitespaces)
                            UserDefaults.standard.set(t.isEmpty ? nil : t, forKey: AIProvider.modelKey(cloud))
                        }
                    Link(L("set.ai.getKey"), destination: cloud.keyPage)
                } else {
                    let s = AppleModel.status
                    Label(s.text, systemImage: s.ready ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(s.ready ? Color.secondary : Color.orange)
                }
            } header: {
                Text(L("set.ai.title"))
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("set.ai.privacy"))
                    Text(L("set.ai.subscriptions"))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: refresh)
        .onChange(of: providerRaw) { _, _ in refresh() }
        .id(language)
    }

    private func refresh() {
        key = ""
        keyError = nil
        check = nil
        guard let cloud = provider.cloud else { return }
        switch Keychain.state(cloud.rawValue) {
        case .saved:
            hasKey = true
        case .none:
            hasKey = false
        case .unreadable(let status):
            hasKey = false
            keyError = L("set.ai.key.unreadable", Keychain.describe(status))
        }
        model = UserDefaults.standard.string(forKey: AIProvider.modelKey(cloud)) ?? ""
    }

    private func saveKey(_ cloud: CloudProvider) {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let status = Keychain.write(value, for: cloud.rawValue)
        guard status == errSecSuccess else {
            keyError = L("set.ai.key.error", Keychain.describe(status))
            return
        }
        // read it back, so that a key the Keychain did not really keep shows up now
        guard Keychain.read(cloud.rawValue) == value else {
            keyError = L("set.ai.key.error", Keychain.describe(errSecItemNotFound))
            return
        }
        refresh()
        checkKey(cloud)
    }

    /// Asks the provider whether it accepts the saved key and knows the model.
    private func checkKey(_ cloud: CloudProvider) {
        guard let saved = Keychain.read(cloud.rawValue) else {
            hasKey = false
            return
        }
        let model = model.trimmingCharacters(in: .whitespaces).isEmpty ? cloud.defaultModel : model.trimmingCharacters(in: .whitespaces)
        checking = true
        check = nil
        Task {
            do {
                try await cloud.check(key: saved, model: model)
                check = (true, L("set.ai.key.valid", cloud.displayName, model))
            } catch {
                check = (false, AppStore.message(error, AIProvider(rawValue: cloud.rawValue) ?? .apple))
            }
            checking = false
        }
    }
}
