//
//  AIProvider.swift
//  RoboCar
//
//  Which model runs Chat's navigation commands, and the two request formats the cloud ones speak.
//  Foundation only, so Tests/AIProviderChecks.swift can compile it alone.
//

import Foundation

enum AIProviderKind: String, Codable, CaseIterable {
    case onDevice, aiProxy, openRouter, anthropic, local

    var title: String {
        switch self {
        case .onDevice: return "On-Device"
        case .aiProxy: return "Intelligram"
        case .openRouter: return "OpenRouter"
        case .anthropic: return "Claude"
        case .local: return "Local Server"
        }
    }

    var defaultModel: String {
        switch self {
        case .onDevice, .local: return ""
        case .aiProxy, .openRouter: return "anthropic/claude-opus-5.5"
        case .anthropic: return "claude-opus-5-5"
        }
    }
}

/// The models Intelligram's admin recommends for navigation (`GET /apps/tinybot/models`).
/// The first one the app can use is what an empty model field means; the rest lead the model list.
enum AIRecommendedModels {
    /// The `navigator` list in the admin's order, or nil when the reply can't be read.
    static func navigator(from data: Data) -> [String]? {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let slots = (json?["data"] as? [String: Any])?["models"] as? [String: Any],
              let list = slots["navigator"] as? [Any] else { return nil }
        var seen = Set<String>()
        return list.compactMap { item -> String? in
            guard let id = (item as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
                  seen.insert(id).inserted else { return nil }
            return id
        }
    }

    /// The first recommended model the server lists, or any first one while its list isn't known; else the built-in model.
    static func defaultModel(recommended: [String], listed: [String]?, builtIn: String) -> String {
        recommended.first { listed?.contains($0) ?? true } ?? builtIn
    }

    /// A model list with the recommended ones first, in the admin's order.
    static func ordered(_ models: [AIModelInfo], recommended: [String]) -> [AIModelInfo] {
        var seen = Set<String>()
        let first = recommended.compactMap { id in seen.insert(id).inserted ? models.first { $0.id == id } : nil }
        return first + models.filter { !seen.contains($0.id) }
    }
}

/// What the robot needs to call a cloud model for one command.
/// The controller sends it with the command; the robot uses it for that command and never stores it.
struct AIModelAccess: Codable, Equatable {
    enum Format: String, Codable {
        /// OpenRouter's chat completions, which Intelligram speaks too.
        case openAI
        /// Anthropic's Messages API.
        case anthropic
    }

    var format: Format
    /// API root without a trailing slash, e.g. `https://openrouter.ai/api/v1`.
    var baseURL: String
    var key: String
    var model: String
    /// The provider's name, for progress and error text.
    var label: String

    static let openRouterBaseURL = "https://openrouter.ai/api/v1"
    static let anthropicBaseURL = "https://api.anthropic.com/v1"

    /// Keys only ever leave for an https host. Plain http is for a server on the local network, such as LM Studio.
    var endpoint: URL? { url(format == .anthropic ? "/messages" : "/chat/completions") }

    private func url(_ path: String) -> URL? {
        guard let url = URL(string: baseURL + path), let host = url.host, !host.isEmpty else { return nil }
        if url.scheme == "https" { return url }
        return url.scheme == "http" && Self.isLocalHost(host) ? url : nil
    }

    /// The provider's own list of models. The key is sent only when there is one: OpenRouter's and Intelligram's lists are public.
    func modelsRequest() throws -> URLRequest {
        guard let url = url(format == .anthropic ? "/models?limit=1000" : "/models") else { throw AIModelError.badAddress(label) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        switch format {
        case .anthropic:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        case .openAI:
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
        return request
    }

    /// Reads a model list. Models the provider marks as unable to take images or tool calls are left out,
    /// since navigation needs both; a provider that doesn't say (a local server) lists everything.
    func models(from data: Data, status: Int) throws -> [AIModelInfo] {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let message = ((json?["error"] as? [String: Any])?["message"] as? String) ?? (json?["error"] as? String) ?? ""
            throw AIModelError.http(label: label, status: status, message: String(message.prefix(300)))
        }
        guard let list = json?["data"] as? [[String: Any]] else { throw AIModelError.unreadable(label) }
        var seen = Set<String>()
        return list.compactMap { item -> AIModelInfo? in
            guard let id = item["id"] as? String, !id.isEmpty, seen.insert(id).inserted else { return nil }
            if let inputs = (item["architecture"] as? [String: Any])?["input_modalities"] as? [String], !inputs.contains("image") { return nil }
            if let parameters = item["supported_parameters"] as? [String], !parameters.contains("tools") { return nil }
            // LM Studio and Ollama list embedding models beside chat models.
            if id.lowercased().contains("embed") { return nil }
            let name = (item["display_name"] as? String) ?? (item["name"] as? String) ?? id
            var price: AIModelInfo.Price?
            if let pricing = item["pricing"] as? [String: Any],
               let input = Self.perMillion(pricing["prompt"]), let output = Self.perMillion(pricing["completion"]) {
                price = AIModelInfo.Price(input: input, output: output)
            }
            return AIModelInfo(id: id, name: name, price: price)
        }
    }

    private static func perMillion(_ value: Any?) -> Double? {
        let number = (value as? String).flatMap(Double.init) ?? (value as? NSNumber)?.doubleValue
        guard let number, number >= 0 else { return nil }
        return number * 1_000_000
    }

    /// This device, a `.local` or single-word name, or a private, link-local or carrier-grade NAT (Tailscale) IPv4 address.
    static func isLocalHost(_ host: String) -> Bool {
        let host = host.lowercased()
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 1 { return !host.contains(":") }
        let octets = parts.compactMap { UInt8($0) }
        guard parts.count == 4, octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31), (100, 64...127): return true
        default: return false
        }
    }

    /// Turns what someone types for a local server ("192.168.1.20:1234") into an API root ("http://192.168.1.20:1234/v1").
    static func localBaseURL(from text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard var components = URLComponents(string: text), components.host?.isEmpty == false else { return nil }
        if components.path.isEmpty { components.path = "/v1" }
        return components.string
    }
}

struct AIModelInfo: Equatable {
    /// Dollars per million tokens.
    struct Price: Equatable {
        var input: Double
        var output: Double

        var isFree: Bool { input == 0 && output == 0 }
        var inputText: String { Self.dollars(input) }
        var outputText: String { Self.dollars(output) }

        /// Whole dollars without cents, small prices with enough digits to tell them apart.
        static func dollars(_ value: Double) -> String {
            if value >= 1, value == value.rounded() { return String(format: "$%.0f", value) }
            return value > 0 && value < 0.01 ? String(format: "$%.3f", value) : String(format: "$%.2f", value)
        }
    }

    var id: String
    var name: String
    /// When the provider publishes one.
    var price: Price?
}

struct AITool {
    struct Parameter {
        var name: String
        /// JSON Schema type: "string" or "number".
        var type: String
        var description: String
    }

    var name: String
    var description: String
    var parameters: [Parameter]

    var schema: [String: Any] {
        var properties: [String: Any] = [:]
        for parameter in parameters {
            properties[parameter.name] = ["type": parameter.type, "description": parameter.description]
        }
        return ["type": "object", "properties": properties, "required": parameters.map(\.name)]
    }
}

struct AIToolCall {
    var id: String
    var name: String
    var arguments: [String: Any]

    func string(_ key: String) -> String? { arguments[key] as? String }

    /// Models sometimes send numbers as strings.
    func number(_ key: String) -> Double? {
        if let value = arguments[key] as? Double { return value.isFinite ? value : nil }
        if let value = arguments[key] as? NSNumber { return value.doubleValue }
        if let text = arguments[key] as? String, let value = Double(text), value.isFinite { return value }
        return nil
    }
}

struct AIReply {
    var text: String
    var toolCalls: [AIToolCall]
}

enum AIModelError: LocalizedError, Equatable {
    case badAddress(String)
    case http(label: String, status: Int, message: String)
    case refused(String)
    case cutOff(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .badAddress(let label):
            return "\(label): the address must be https, or http for a server on the local network."
        case .http(let label, let status, let message):
            switch status {
            case 401:
                return label == AIProviderKind.aiProxy.title
                    ? "Intelligram signed this device out. Sign in again in Chat's AI settings."
                    : "\(label) rejected the API key. Check it in Chat's AI settings."
            case 0:
                return "\(label) didn't answer."
            case 402, 429:
                return "\(label): \(message.isEmpty ? "the request was refused (\(status))." : message)"
            default:
                return "\(label) error \(status)\(message.isEmpty ? "." : ": \(message)")"
            }
        case .refused(let label): return "\(label): the model declined this request."
        case .cutOff(let label): return "\(label): the reply was cut off before it finished."
        case .unreadable(let label): return "\(label) sent a reply that couldn't be read."
        }
    }
}

/// One command's conversation with a cloud model. History is only ever appended to, and the
/// model's replies go back exactly as they arrived, which thinking models require.
struct AINavigationConversation {
    let access: AIModelAccess
    let system: String
    let tools: [AITool]
    private(set) var messages: [[String: Any]] = []

    init(access: AIModelAccess, system: String, tools: [AITool]) {
        self.access = access
        self.system = system
        self.tools = tools
    }

    /// Adds the next step's prompt, with the camera frame when there is one.
    mutating func addUser(text: String, jpeg: Data?) {
        var blocks: [[String: Any]] = [["type": "text", "text": text]]
        if let jpeg {
            let base64 = jpeg.base64EncodedString()
            switch access.format {
            case .anthropic:
                blocks.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": base64]])
            case .openAI:
                blocks.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(base64)"]])
            }
        }
        appendUser(blocks)
    }

    /// Answers every tool call of the last reply. Anthropic wants them all in one user message.
    mutating func addToolResults(_ results: [(call: AIToolCall, text: String)]) {
        switch access.format {
        case .anthropic:
            appendUser(results.map { ["type": "tool_result", "tool_use_id": $0.call.id, "content": $0.text] })
        case .openAI:
            for result in results {
                messages.append(["role": "tool", "tool_call_id": result.call.id, "content": result.text])
            }
        }
    }

    /// Anthropic's tool results and the following prompt share one user message; it hasn't been sent yet when merged.
    private mutating func appendUser(_ blocks: [[String: Any]]) {
        if access.format == .anthropic, let last = messages.last, last["role"] as? String == "user",
           let existing = last["content"] as? [[String: Any]] {
            messages[messages.count - 1]["content"] = existing + blocks
        } else {
            messages.append(["role": "user", "content": blocks])
        }
    }

    func request() throws -> URLRequest {
        guard let url = access.endpoint else { throw AIModelError.badAddress(access.label) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": access.model]
        switch access.format {
        case .anthropic:
            request.setValue(access.key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            body["max_tokens"] = 16000
            body["system"] = system
            body["messages"] = messages
            body["tools"] = tools.map { ["name": $0.name, "description": $0.description, "input_schema": $0.schema] }
            let model = access.model
            // Each step is one short decision while the robot waits, so keep thinking brief.
            if !model.hasPrefix("claude-haiku-4"), !model.hasPrefix("claude-sonnet-4-5") {
                body["output_config"] = ["effort": "low"]
            }
            // If a safety classifier declines, the API reruns the request on another model in the same call.
            if ["claude-opus-5", "claude-fable-5", "claude-sonnet-5-5"].contains(where: model.hasPrefix) {
                request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
                body["fallbacks"] = "default"
            }
        case .openAI:
            // A local server usually needs no key.
            if !access.key.isEmpty { request.setValue("Bearer \(access.key)", forHTTPHeaderField: "Authorization") }
            request.setValue("TinyBot", forHTTPHeaderField: "X-Title")
            body["max_tokens"] = 4000
            body["messages"] = [["role": "system", "content": system]] + messages
            body["tools"] = tools.map {
                ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": $0.schema]]
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Reads a response and appends the model's turn to the history.
    mutating func addReply(_ data: Data, status: Int) throws -> AIReply {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let error = json?["error"] as? [String: Any]
            let message = (error?["message"] as? String) ?? (json?["error"] as? String) ?? ""
            throw AIModelError.http(label: access.label, status: status, message: String(message.prefix(300)))
        }
        guard let json else { throw AIModelError.unreadable(access.label) }
        switch access.format {
        case .anthropic:
            guard let content = json["content"] as? [[String: Any]] else { throw AIModelError.unreadable(access.label) }
            let stop = json["stop_reason"] as? String
            if stop == "refusal" { throw AIModelError.refused(access.label) }
            if stop == "max_tokens" { throw AIModelError.cutOff(access.label) }
            messages.append(["role": "assistant", "content": content])
            var reply = AIReply(text: "", toolCalls: [])
            for block in content {
                switch block["type"] as? String {
                case "text":
                    reply.text += block["text"] as? String ?? ""
                case "tool_use":
                    guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                    reply.toolCalls.append(AIToolCall(id: id, name: name, arguments: block["input"] as? [String: Any] ?? [:]))
                default:
                    break
                }
            }
            return reply
        case .openAI:
            guard let choice = (json["choices"] as? [[String: Any]])?.first,
                  let message = choice["message"] as? [String: Any] else {
                // OpenRouter reports some upstream failures with status 200 and an error body.
                if let error = json["error"] as? [String: Any] {
                    throw AIModelError.http(label: access.label, status: (error["code"] as? Int) ?? 502,
                                            message: String((error["message"] as? String ?? "").prefix(300)))
                }
                throw AIModelError.unreadable(access.label)
            }
            let finish = choice["finish_reason"] as? String
            if finish == "content_filter" { throw AIModelError.refused(access.label) }
            if finish == "length" { throw AIModelError.cutOff(access.label) }
            messages.append(message)
            var reply = AIReply(text: message["content"] as? String ?? "", toolCalls: [])
            for call in message["tool_calls"] as? [[String: Any]] ?? [] {
                guard let id = call["id"] as? String, let function = call["function"] as? [String: Any],
                      let name = function["name"] as? String else { continue }
                let raw = function["arguments"] as? String ?? "{}"
                let arguments = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
                reply.toolCalls.append(AIToolCall(id: id, name: name, arguments: arguments ?? [:]))
            }
            return reply
        }
    }
}
