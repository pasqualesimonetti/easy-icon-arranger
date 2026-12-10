import AppKit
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
        return provider.displayName + ", " + (m.isEmpty ? L("set.ai.model.none") : m)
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

/// Settings window (Command-comma): the AI assistant's provider, key and model.
struct SettingsView: View {
    @AppStorage(L10n.languageKey) private var language = L10n.system
    @AppStorage(AIProvider.defaultsKey) private var providerRaw = AIProvider.apple.rawValue
    @State private var key = ""
    @State private var reveal = false
    @State private var model = ""
    @State private var models: [String] = []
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
                    keyRow(cloud)
                    modelRow(cloud)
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
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: refresh)
        .onChange(of: providerRaw) { _, _ in refresh() }
        .id(language)
    }

    // MARK: key

    @ViewBuilder private func keyRow(_ cloud: CloudProvider) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("set.ai.key"))
            HStack(spacing: 6) {
                Group {
                    if reveal {
                        TextField(L("set.ai.key"), text: $key, prompt: Text(placeholder(cloud)))
                    } else {
                        SecureField(L("set.ai.key"), text: $key, prompt: Text(placeholder(cloud)))
                    }
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .frame(maxWidth: .infinity)
                .onSubmit { saveKey(cloud) }
                Button { reveal.toggle() } label: {
                    Image(systemName: reveal ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(reveal ? L("set.ai.key.hide") : L("set.ai.key.show"))
                Button { pasteKey(cloud) } label: {
                    Image(systemName: "doc.on.clipboard")
                }
                .buttonStyle(.borderless)
                .help(L("set.ai.key.paste"))
            }
            let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty && !cloud.looksLikeKey(typed) {
                Label(L("set.ai.key.format", cloud.displayName, cloud.keyHint), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
                    .disabled(typed.isEmpty)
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
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func placeholder(_ cloud: CloudProvider) -> String {
        hasKey ? "••••••••" : L("set.ai.key.placeholder", cloud.keyHint)
    }

    // MARK: model

    @ViewBuilder private func modelRow(_ cloud: CloudProvider) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("set.ai.model"))
            HStack(spacing: 6) {
                TextField(L("set.ai.model"), text: $model, prompt: Text(L("set.ai.model.pick")))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: model) { _, v in
                        let t = v.trimmingCharacters(in: .whitespaces)
                        UserDefaults.standard.set(t.isEmpty ? nil : t, forKey: AIProvider.modelKey(cloud))
                    }
                Menu {
                    ForEach(models, id: \.self) { m in
                        Button(m) { model = m }
                    }
                } label: {
                    Text(L("set.ai.model.choose"))
                }
                .fixedSize()
                .disabled(models.isEmpty)
            }
            let chosen = model.trimmingCharacters(in: .whitespaces)
            if chosen.isEmpty {
                Label(L("set.ai.model.needed"), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !models.isEmpty && !models.contains(chosen) {
                Label(L("set.ai.model.unknown", chosen), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: actions

    private func refresh() {
        key = ""
        reveal = false
        keyError = nil
        check = nil
        models = []
        guard let cloud = provider.cloud else { return }
        model = UserDefaults.standard.string(forKey: AIProvider.modelKey(cloud)) ?? ""
        switch Keychain.state(cloud.rawValue) {
        case .saved:
            hasKey = true
            checkKey(cloud) // fills the list of models
        case .none:
            hasKey = false
        case .unreadable(let status):
            hasKey = false
            keyError = L("set.ai.key.unreadable", Keychain.describe(status))
        }
    }

    private func pasteKey(_ cloud: CloudProvider) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { saveKey(cloud) }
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
    }

    /// Asks the provider whether it accepts the saved key, and for the
    /// models it can use.
    private func checkKey(_ cloud: CloudProvider) {
        guard let saved = Keychain.read(cloud.rawValue) else {
            hasKey = false
            return
        }
        checking = true
        check = nil
        Task {
            do {
                let list = try await cloud.models(key: saved)
                guard provider.cloud == cloud else { return }
                models = list
                check = (true, L("set.ai.key.models", list.count))
            } catch {
                check = (false, AppStore.message(error, AIProvider(rawValue: cloud.rawValue) ?? .apple))
            }
            checking = false
        }
    }
}
