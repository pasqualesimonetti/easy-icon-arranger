import Foundation

/// Cloud language models reached with the user's own API key. Each request
/// asks for JSON that follows `AgentPlan.schema`.
public enum CloudProvider: String, CaseIterable, Sendable, Identifiable {
    case anthropic, openai, gemini

    public var id: String { rawValue }

    public var defaultModel: String {
        switch self {
        case .anthropic: "claude-opus-5-5"
        case .openai: "gpt-6.2-astra"
        case .gemini: "gemini-3.6-flash"
        }
    }

    /// Where the user creates a key.
    public var keyPage: URL {
        switch self {
        case .anthropic: URL(string: "https://platform.claude.com/settings/keys")!
        case .openai: URL(string: "https://platform.openai.com/api-keys")!
        case .gemini: URL(string: "https://aistudio.google.com/apikey")!
        }
    }

    public var displayName: String {
        switch self {
        case .anthropic: "Claude (Anthropic)"
        case .openai: "OpenAI"
        case .gemini: "Gemini (Google)"
        }
    }

    /// The HTTP request for one plan.
    public func request(key: String, model: String, system: String, user: String) throws -> URLRequest {
        let model = model.trimmingCharacters(in: .whitespaces).isEmpty ? defaultModel : model.trimmingCharacters(in: .whitespaces)
        var body: [String: Any]
        var req: URLRequest
        switch self {
        case .anthropic:
            req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            var output: [String: Any] = ["format": ["type": "json_schema", "schema": AgentPlan.schema]]
            body = [
                "model": model,
                "max_tokens": 16000,
                "system": system,
                "messages": [["role": "user", "content": user]],
            ]
            // Current models: set the effort, and let the API retry on
            // another model if a safety check declines the request.
            if ["claude-opus-5", "claude-sonnet-5", "claude-fable-5"].contains(where: model.hasPrefix) {
                output["effort"] = "medium"
                body["fallbacks"] = "default"
                req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            }
            body["output_config"] = output
        case .openai:
            req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = [
                "model": model,
                "instructions": system,
                "input": user,
                "text": ["format": ["type": "json_schema", "name": "home_screen_layout", "schema": AgentPlan.schema, "strict": true]],
            ]
        case .gemini:
            let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
            req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent")!)
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            body = [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": [["text": user]]]],
                "generationConfig": ["responseMimeType": "application/json", "responseJsonSchema": AgentPlan.schema],
            ]
        }
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    /// A cheap request that checks the key and the model without generating
    /// anything: it reads the model's description from the provider.
    public func checkRequest(key: String, model: String) -> URLRequest {
        let model = model.trimmingCharacters(in: .whitespaces).isEmpty ? defaultModel : model.trimmingCharacters(in: .whitespaces)
        let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        var req: URLRequest
        switch self {
        case .anthropic:
            req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models/\(name)")!)
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        case .openai:
            req = URLRequest(url: URL(string: "https://api.openai.com/v1/models/\(name)")!)
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .gemini:
            req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name)")!)
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        req.timeoutInterval = 30
        return req
    }

    /// Checks that the provider accepts the key and knows the model.
    public func check(key: String, model: String, session: URLSession = .shared) async throws {
        guard !key.trimmingCharacters(in: .whitespaces).isEmpty else { throw AgentError.missingKey }
        let data: Data, resp: URLResponse
        do {
            (data, resp) = try await session.data(for: checkRequest(key: key, model: model))
        } catch {
            throw AgentError.network(error.localizedDescription)
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let err = obj?["error"] as? [String: Any]
            let msg = err?["message"] as? String ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw AgentError.http(status, msg)
        }
    }

    /// The model's text from a reply, or the reason there is none.
    public func text(from data: Data, status: Int) throws -> String {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let err = obj?["error"] as? [String: Any]
            let msg = err?["message"] as? String ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw AgentError.http(status, msg)
        }
        guard let obj else { throw AgentError.badAnswer }
        switch self {
        case .anthropic:
            switch obj["stop_reason"] as? String {
            case "refusal": throw AgentError.refused
            case "max_tokens": throw AgentError.truncated
            default: break
            }
            let blocks = obj["content"] as? [[String: Any]] ?? []
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            guard !text.isEmpty else { throw AgentError.badAnswer }
            return text
        case .openai:
            if obj["status"] as? String == "incomplete" { throw AgentError.truncated }
            var text = ""
            for item in obj["output"] as? [[String: Any]] ?? [] where item["type"] as? String == "message" {
                for c in item["content"] as? [[String: Any]] ?? [] {
                    if c["type"] as? String == "refusal" { throw AgentError.refused }
                    if c["type"] as? String == "output_text", let t = c["text"] as? String { text += t }
                }
            }
            guard !text.isEmpty else { throw AgentError.badAnswer }
            return text
        case .gemini:
            let cand = (obj["candidates"] as? [[String: Any]])?.first
            switch cand?["finishReason"] as? String {
            case "MAX_TOKENS": throw AgentError.truncated
            case "SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST": throw AgentError.refused
            default: break
            }
            let parts = (cand?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            let text = parts.compactMap { $0["text"] as? String }.joined()
            guard !text.isEmpty else {
                if (obj["promptFeedback"] as? [String: Any])?["blockReason"] != nil { throw AgentError.refused }
                throw AgentError.badAnswer
            }
            return text
        }
    }

    /// Asks the model for a plan.
    public func plan(key: String, model: String, system: String, user: String,
                     session: URLSession = .shared) async throws -> AgentPlan {
        guard !key.trimmingCharacters(in: .whitespaces).isEmpty else { throw AgentError.missingKey }
        let req = try request(key: key, model: model, system: system, user: user)
        let data: Data, resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            throw AgentError.network(error.localizedDescription)
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return try AgentPlan.parse(text(from: data, status: status))
    }
}
