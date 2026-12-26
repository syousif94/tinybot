//
//  AISettingsStore.swift
//  RoboCar
//
//  The controller's choice of model for Chat. Keys live in this device's Keychain;
//  the provider, model names and Intelligram email are ordinary preferences.
//

import Foundation
import Security

extension Notification.Name {
    static let aiSettingsChanged = Notification.Name("aiSettingsChanged")
}

struct AIListingProblem: Error {
    var message: String
}

enum AIProxyServer: String, CaseIterable {
    case live, test

    var host: String {
        switch self {
        case .live: return "https://intelligram.org"
        case .test: return "https://dev.intelligram.org"
        }
    }

    var baseURL: String { host + "/api/v1" }
    var title: String { self == .live ? "Live" : "Test" }
}

final class AISettingsStore {
    static let shared = AISettingsStore()

    private let defaults: UserDefaults
    private let keychainService: String

    init(defaults: UserDefaults = .standard, keychainService: String = "com.robocar.ai") {
        self.defaults = defaults
        self.keychainService = keychainService
    }

    // MARK: - Choices

    var provider: AIProviderKind {
        get { defaults.string(forKey: "ai.provider").flatMap(AIProviderKind.init) ?? .onDevice }
        set { defaults.set(newValue.rawValue, forKey: "ai.provider"); changed() }
    }

    /// The model name the user typed for a provider, or that provider's default.
    func model(for kind: AIProviderKind) -> String {
        let saved = defaults.string(forKey: "ai.model.\(kind.rawValue)")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? defaultModel(for: kind) : saved
    }

    /// What an empty model field means: on Intelligram the admin's first usable model, otherwise the built-in one.
    func defaultModel(for kind: AIProviderKind) -> String {
        guard kind == .aiProxy else { return kind.defaultModel }
        return AIRecommendedModels.defaultModel(recommended: recommendedModels,
                                                listed: defaults.stringArray(forKey: "ai.proxy.listed.\(proxyServer.rawValue)"),
                                                builtIn: kind.defaultModel)
    }

    /// The models the current Intelligram server's admin recommends, in their order, as last fetched.
    var recommendedModels: [String] {
        defaults.stringArray(forKey: "ai.proxy.recommended.\(proxyServer.rawValue)") ?? []
    }

    /// Asks the current Intelligram server for its recommended models and its model list, and keeps the answers per server.
    /// A failed fetch changes nothing. Returns whether anything changed.
    @discardableResult
    func refreshRecommendedModels() async -> Bool {
        let server = proxyServer
        guard provider == .aiProxy, case .success(let access) = listingAccess(for: .aiProxy),
              let listRequest = try? access.modelsRequest(),
              let url = URL(string: "\(server.baseURL)/apps/\(AIProxyAccount.appID)/models") else { return false }
        let request = URLRequest(url: url, timeoutInterval: 20)
        async let recommendedReply = try? URLSession.shared.data(for: request)
        async let listReply = try? URLSession.shared.data(for: listRequest)
        var answers: [String: [String]] = [:]
        if let (data, response) = await recommendedReply, (response as? HTTPURLResponse)?.statusCode == 200 {
            answers["ai.proxy.recommended.\(server.rawValue)"] = AIRecommendedModels.navigator(from: data)
        }
        if let (data, response) = await listReply,
           let models = try? access.models(from: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0) {
            answers["ai.proxy.listed.\(server.rawValue)"] = models.map(\.id)
        }
        var different = false
        for (key, ids) in answers where defaults.stringArray(forKey: key) != ids {
            defaults.set(ids, forKey: key)
            different = true
        }
        if different { changed() }
        return different
    }

    func setModel(_ model: String, for kind: AIProviderKind) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == defaultModel(for: kind) {
            defaults.removeObject(forKey: "ai.model.\(kind.rawValue)")
        } else {
            defaults.set(trimmed, forKey: "ai.model.\(kind.rawValue)")
        }
        changed()
    }

    var proxyServer: AIProxyServer {
        get { defaults.string(forKey: "ai.proxy.server").flatMap(AIProxyServer.init) ?? .live }
        set { defaults.set(newValue.rawValue, forKey: "ai.proxy.server"); changed() }
    }

    /// The local server's API root as typed, e.g. `http://192.168.1.20:1234/v1`.
    var localAddress: String {
        get { defaults.string(forKey: "ai.local.address") ?? "" }
        set {
            defaults.set(AIModelAccess.localBaseURL(from: newValue) ?? "", forKey: "ai.local.address")
            changed()
        }
    }

    // MARK: - Keys

    /// The saved key for a provider. Intelligram keeps one per server, so switching servers doesn't sign out.
    func key(for kind: AIProviderKind) -> String? {
        account(for: kind).flatMap(readKey)
    }

    func setKey(_ key: String?, for kind: AIProviderKind) {
        guard let account = account(for: kind) else { return }
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        writeKey(trimmed.isEmpty ? nil : trimmed, account: account)
        changed()
    }

    var proxyEmail: String? { defaults.string(forKey: "ai.proxy.email.\(proxyServer.rawValue)") }

    func signInToProxy(key: String, email: String?) {
        defaults.set(email, forKey: "ai.proxy.email.\(proxyServer.rawValue)")
        setKey(key, for: .aiProxy)
    }

    func signOutOfProxy() {
        defaults.removeObject(forKey: "ai.proxy.email.\(proxyServer.rawValue)")
        setKey(nil, for: .aiProxy)
    }

    // MARK: - What Chat sends

    /// What to send the robot with a command, or nil for the on-device model.
    var access: AIModelAccess? {
        let kind = provider
        if kind == .local {
            guard setupProblem == nil else { return nil }
            return AIModelAccess(format: .openAI, baseURL: localAddress, key: key(for: .local) ?? "", model: model(for: .local), label: kind.title)
        }
        guard kind != .onDevice, let key = key(for: kind) else { return nil }
        switch kind {
        case .onDevice, .local:
            return nil
        case .aiProxy:
            return AIModelAccess(format: .openAI, baseURL: proxyServer.baseURL, key: key, model: model(for: kind), label: kind.title)
        case .openRouter:
            return AIModelAccess(format: .openAI, baseURL: AIModelAccess.openRouterBaseURL, key: key, model: model(for: kind), label: kind.title)
        case .anthropic:
            return AIModelAccess(format: .anthropic, baseURL: AIModelAccess.anthropicBaseURL, key: key, model: model(for: kind), label: kind.title)
        }
    }

    /// What's needed to ask a provider for its model list, or the reason it can't be asked yet.
    func listingAccess(for kind: AIProviderKind) -> Result<AIModelAccess, AIListingProblem> {
        let key = key(for: kind) ?? ""
        switch kind {
        case .onDevice:
            return .failure(AIListingProblem(message: "The on-device model is the only one."))
        case .aiProxy:
            return .success(AIModelAccess(format: .openAI, baseURL: proxyServer.baseURL, key: key, model: "", label: kind.title))
        case .openRouter:
            return .success(AIModelAccess(format: .openAI, baseURL: AIModelAccess.openRouterBaseURL, key: key, model: "", label: kind.title))
        case .anthropic:
            guard !key.isEmpty else { return .failure(AIListingProblem(message: "Add your Claude API key first to see its models.")) }
            return .success(AIModelAccess(format: .anthropic, baseURL: AIModelAccess.anthropicBaseURL, key: key, model: "", label: kind.title))
        case .local:
            guard !localAddress.isEmpty else { return .failure(AIListingProblem(message: "Add the server's address first to see its models.")) }
            return .success(AIModelAccess(format: .openAI, baseURL: localAddress, key: key, model: "", label: kind.title))
        }
    }

    /// Why the chosen provider can't be used yet, so a command isn't quietly run by a different model.
    var setupProblem: String? {
        switch provider {
        case .onDevice: return nil
        case .aiProxy: return key(for: .aiProxy) == nil ? "Sign in to Intelligram in AI settings, or choose another model." : nil
        case .openRouter: return key(for: .openRouter) == nil ? "Add your OpenRouter key in AI settings, or choose another model." : nil
        case .anthropic: return key(for: .anthropic) == nil ? "Add your Claude API key in AI settings, or choose another model." : nil
        case .local:
            let access = AIModelAccess(format: .openAI, baseURL: localAddress, key: "", model: "", label: "")
            if localAddress.isEmpty { return "Add your local server's address in AI settings, or choose another model." }
            if access.endpoint == nil { return "The local server's address must be on your network (or https). Fix it in AI settings." }
            return model(for: .local).isEmpty ? "Add the local server's model name in AI settings, or choose another model." : nil
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: .aiSettingsChanged, object: self)
    }

    // MARK: - Keychain

    private func account(for kind: AIProviderKind) -> String? {
        switch kind {
        case .onDevice: return nil
        case .aiProxy: return "aiproxy-\(proxyServer.rawValue)"
        case .openRouter: return "openrouter"
        case .anthropic: return "anthropic"
        case .local: return "local"
        }
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    private func readKey(_ account: String) -> String? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func writeKey(_ key: String?, account: String) {
        SecItemDelete(query(account) as CFDictionary)
        guard let key else { return }
        var attributes = query(account)
        attributes[kSecValueData as String] = Data(key.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }
}
