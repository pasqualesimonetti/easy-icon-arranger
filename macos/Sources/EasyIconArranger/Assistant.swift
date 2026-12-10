import Foundation
import FoundationModels
import LayoutAgent
import LayoutPresets
import Security

/// Who answers the AI assistant: Apple Intelligence on this Mac (default,
/// free, nothing leaves the device) or a cloud model with the user's API key.
enum AIProvider: String, CaseIterable, Identifiable, Sendable {
    case apple, anthropic, openai, gemini

    static let defaultsKey = "ai.provider"

    var id: String { rawValue }
    var cloud: CloudProvider? { CloudProvider(rawValue: rawValue) }
    var displayName: String { cloud?.displayName ?? L("ai.apple.name") }

    static var current: AIProvider {
        AIProvider(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .apple
    }

    static func modelKey(_ c: CloudProvider) -> String { "ai.model." + c.rawValue }
}

/// API keys live in the login Keychain, one item per provider.
enum Keychain {
    // Since 1.2.1 the app is signed with a stable certificate, so macOS lets
    // every later build read the keys without asking. Keys saved by 1.2.0
    // (signed ad hoc, readable only after a password prompt) are left alone
    // under the old name: the user enters the key once more.
    static let service = "com.pasqualesimonetti.easyiconarranger.apikey"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> String? {
        if case .saved(let key) = state(account) { return key }
        return nil
    }

    /// What the Keychain holds for an account. The app is not signed with a
    /// Developer ID, so macOS ties the key to one build: after an update it
    /// asks the user to allow access, and a refusal leaves the key unreadable.
    enum State {
        case none
        case saved(String)
        case unreadable(OSStatus)
    }

    static func state(_ account: String) -> State {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess:
            guard let data = out as? Data, let s = String(data: data, encoding: .utf8), !s.isEmpty else { return .none }
            return .saved(s)
        case errSecItemNotFound:
            return .none
        default:
            return .unreadable(status)
        }
    }

    static func has(_ account: String) -> Bool { read(account) != nil }

    /// A readable text for a Keychain status.
    static func describe(_ status: OSStatus) -> String {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? ""
        return text.isEmpty ? "\(status)" : "\(text) (\(status))"
    }

    /// Returns the Keychain status (errSecSuccess when stored).
    @discardableResult
    static func write(_ value: String, for account: String) -> OSStatus {
        let data = Data(value.utf8)
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return status }
        if status != errSecItemNotFound {
            // a key from an earlier build that this build may not change:
            // replace it with a new one
            SecItemDelete(query(account) as CFDictionary)
        }
        var q = query(account)
        q[kSecValueData as String] = data
        q[kSecAttrLabel as String] = "Easy Icon Arranger: API key"
        status = SecItemAdd(q as CFDictionary, nil)
        return status
    }

    static func delete(_ account: String) {
        let status = SecItemDelete(query(account) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            // an item made by an earlier build can be changed but not deleted:
            // empty it, which reads as no key
            SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: Data()] as CFDictionary)
        }
    }
}

// MARK: Apple Intelligence

// The on-device model is small: it answers with moves, not a whole layout.

@Generable
enum GeneratedDestination {
    case dock, page, folder
}

@Generable
struct GeneratedMove {
    @Guide(description: "Id of the app, widget or folder to move, for example a7")
    var item: String
    var destination: GeneratedDestination
    @Guide(description: "Page number, for destination page")
    var page: Int
    @Guide(description: "Folder name, for destination folder")
    var folder: String
}

@Generable
struct GeneratedRename {
    @Guide(description: "Key of the folder, for example F2")
    var folder: String
    var name: String
}

@Generable
struct GeneratedEdits {
    var moves: [GeneratedMove]
    var renames: [GeneratedRename]
    @Guide(description: "One short sentence on what changed")
    var summary: String
}

enum AppleModel {
    /// Whether the on-device model can be used, and a line for Settings.
    static var status: (ready: Bool, text: String) {
        switch SystemLanguageModel.default.availability {
        case .available: return (true, L("ai.apple.ready"))
        case .unavailable(.deviceNotEligible): return (false, L("ai.apple.notEligible"))
        case .unavailable(.appleIntelligenceNotEnabled): return (false, L("ai.apple.notEnabled"))
        case .unavailable(.modelNotReady): return (false, L("ai.apple.notReady"))
        default: return (false, L("ai.apple.unavailable"))
        }
    }

    static func edits(system: String, user: String, unavailable: String) async throws -> AgentEdits {
        guard case .available = SystemLanguageModel.default.availability else { throw AgentError.unavailable(unavailable) }
        let session = LanguageModelSession(instructions: system)
        do {
            let g = try await session.respond(to: user, generating: GeneratedEdits.self).content
            let moves = g.moves.map { m -> AgentEdits.Move in
                let d: AgentEdits.Move.Destination = switch m.destination {
                case .dock: .dock
                case .page: .page
                case .folder: .folder
                }
                return AgentEdits.Move(item: m.item, destination: d, page: m.page, folder: m.folder)
            }
            return AgentEdits(summary: g.summary, moves: moves,
                              renames: g.renames.map { .init(folder: $0.folder, name: $0.name) })
        } catch let e as LanguageModelSession.GenerationError {
            switch e {
            case .exceededContextWindowSize: throw AgentError.tooLarge
            case .guardrailViolation, .refusal: throw AgentError.refused
            default: throw AgentError.unavailable(e.localizedDescription)
            }
        }
    }
}

// MARK: Running a request

extension AppStore {
    private var agentLimits: AgentLimits {
        AgentLimits(dockMax: metrics.dockMax, pageCells: pageCap, folderPageApps: folderCap, maxPages: metrics.maxPages)
    }

    /// Sends `aiRequest` to the chosen provider and applies the answer as one
    /// undo step. Nothing is written to the iPhone until Save.
    func runAssistant() {
        let request = aiRequest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .ready, !request.isEmpty, !aiRunning else { return }
        let provider = AIProvider.current
        let limits = agentLimits
        let d = AgentMapper.describe(arrangement) { [self] rid in
            guard let it = items[rid] else { return nil }
            return AgentIcon(id: rid, name: it.name, kind: it.isWidget ? .widget : .app, cells: slots(rid))
        }
        // the summary comes back in the language of the interface
        let language = Locale(identifier: "en").localizedString(forLanguageCode: L10n.language) ?? "English"
        let system = provider == .apple
            ? AgentPrompt.editSystem(limits: limits, language: language)
            : AgentPrompt.system(limits: limits, language: language)
        let user = AgentPrompt.user(icons: d.icons, layout: d.layout, request: request)
        let model = provider.cloud.map { UserDefaults.standard.string(forKey: AIProvider.modelKey($0)) ?? "" } ?? ""
        let unavailable = AppleModel.status.text
        aiRunning = true
        aiError = nil
        aiSummary = nil
        aiApplied = nil
        aiTask = Task { [weak self] in
            do {
                let plan = try await Self.ask(provider, model: model, system: system, user: user, unavailable: unavailable,
                                              layout: d.layout, icons: d.icons)
                guard !Task.isCancelled else { return }
                self?.applyPlan(plan, layout: d.layout, icons: d.icons, real: d.real, limits: limits)
            } catch {
                guard !Task.isCancelled else { return }
                self?.aiError = Self.message(error, provider)
            }
            self?.aiRunning = false
        }
    }

    func stopAssistant() {
        aiTask?.cancel()
        aiTask = nil
        aiRunning = false
    }

    /// Undoes the assistant's change, while it is the last edit.
    var canUndoAssistant: Bool { canUndo && aiApplied == model }

    func undoAssistant() {
        guard canUndoAssistant else { return }
        undo()
        aiApplied = nil
        aiSummary = nil
    }

    private nonisolated static func ask(_ provider: AIProvider, model: String, system: String, user: String,
                                        unavailable: String, layout: Arrangement, icons: [AgentIcon]) async throws -> AgentPlan {
        guard let cloud = provider.cloud else {
            let edits = try await AppleModel.edits(system: system, user: user, unavailable: unavailable)
            return edits.plan(from: layout, icons: icons)
        }
        let key: String
        switch Keychain.state(cloud.rawValue) {
        case .saved(let k): key = k
        case .none: throw AgentError.missingKey
        case .unreadable(let status): throw AgentError.unavailable(L("set.ai.key.unreadable", Keychain.describe(status)))
        }
        return try await cloud.plan(key: key, model: model, system: system, user: user)
    }

    private func applyPlan(_ plan: AgentPlan, layout: Arrangement, icons: [AgentIcon], real: [String: String], limits: AgentLimits) {
        guard phase == .ready else { return }
        let out = AgentMapper.apply(plan, onto: arrangement, layout: layout, icons: icons, real: real, limits: limits)
        let before = model
        mutate {
            model = HomeModel(dock: out.dock, pages: out.pages,
                              folders: out.folders.mapValues { Folder(name: $0.name, pages: $0.pages) })
            reflowHome(from: 0)
            cleanFolders()
        }
        let summary = plan.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if model == before {
            aiSummary = summary.isEmpty ? L("ai.unchanged") : summary + "\n" + L("ai.unchanged")
            return
        }
        selected.removeAll()
        if let f = openFolder, model.folders[f] == nil { openFolder = nil }
        aiApplied = model
        aiSummary = summary.isEmpty ? L("ai.done") : summary
        aiRequest = ""
    }

    static func message(_ error: Error, _ provider: AIProvider) -> String {
        guard let e = error as? AgentError else { return L("ai.err.network", error.localizedDescription) }
        switch e {
        case .missingKey: return L("ai.err.missingKey", provider.displayName)
        case .missingModel: return L("ai.err.missingModel", provider.displayName)
        case .badAnswer: return L("ai.err.badAnswer")
        case .refused: return L("ai.err.refused")
        case .truncated: return L("ai.err.truncated")
        case .http(let code, let text): return L("ai.err.http", code, text)
        case .network(let text): return L("ai.err.network", text)
        case .unavailable(let text): return text
        case .tooLarge: return L("ai.err.tooLarge")
        }
    }
}
