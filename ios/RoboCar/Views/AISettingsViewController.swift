//
//  AISettingsViewController.swift
//  RoboCar
//
//  Chat's AI settings: which model runs navigation commands, and the key or sign-in it needs.
//  The providers are cards, as in Traces and Nurby (ProviderCards.swift); each card's gear opens that provider's own page.
//

import SwiftUI
import UIKit

/// What the cards show that isn't in `AISettingsStore`, and the way back to the screen that presents the sheets.
@Observable
final class AISettingsModel {
    /// Counts the store's changes, so the cards are drawn again.
    var revision = 0
    var signingIn = false
    var message: String?
    @ObservationIgnored weak var host: AISettingsViewController?
}

/// The AI Model screen: the provider cards, in a navigation stack with a Done button.
final class AISettingsViewController: UIHostingController<AISettingsView> {
    private let model = AISettingsModel()
    private let store = AISettingsStore.shared

    init() {
        super.init(rootView: AISettingsView(model: model))
        model.host = self
        title = "AI Model"
    }

    @MainActor @preconcurrency required dynamic init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The settings in a navigation stack with a Done button, ready to present.
    static func makeSheet() -> UINavigationController {
        let navigation = UINavigationController(rootViewController: AISettingsViewController())
        navigation.overrideUserInterfaceStyle = .dark
        navigation.modalPresentationStyle = .formSheet
        navigation.presentationController?.traitOverrides.userInterfaceStyle = .dark
        return navigation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .aiSettingsChanged, object: nil)
        refreshRecommendedModels()
    }

    @objc private func settingsChanged() { model.revision += 1 }

    /// Intelligram's default model may have changed; the store says so when it has.
    private func refreshRecommendedModels() {
        Task { [store] in await store.refreshRecommendedModels() }
    }

    func use(_ kind: AIProviderKind) {
        guard kind != store.provider else { return }
        model.message = nil
        store.provider = kind
        refreshRecommendedModels()
    }

    func useServer(_ server: AIProxyServer) {
        guard server != store.proxyServer else { return }
        model.message = nil
        store.proxyServer = server
        refreshRecommendedModels()
    }

    /// The card's model button: the provider's list, or its page while the list can't be asked for yet.
    func pickModel(_ kind: AIProviderKind) {
        let ready: Bool = switch kind {
        case .onDevice: false
        case .aiProxy: true
        case .openRouter, .anthropic: store.key(for: kind) != nil
        case .local: !store.localAddress.isEmpty
        }
        guard ready else { return configure(kind) }
        present(AIModelPickerViewController.makeSheet(kind: kind) {}, animated: true)
    }

    /// The card's gear.
    func configure(_ kind: AIProviderKind) {
        present(AIProviderSettingsViewController.makeSheet(kind: kind), animated: true)
    }

    /// The Intelligram card's Sign In, while nobody is signed in.
    func signIn() {
        guard !model.signingIn else { return }
        model.signingIn = true
        model.message = nil
        let server = store.proxyServer
        Task { [weak self] in
            var message: String?
            do {
                _ = try await AIProxyAccount.shared.signIn(server: server, from: self?.view.window)
            } catch {
                message = error.localizedDescription
            }
            guard let self else { return }
            self.model.signingIn = false
            self.model.message = message
            self.refreshRecommendedModels()
        }
    }
}

struct AISettingsView: View {
    let model: AISettingsModel
    private let store = AISettingsStore.shared

    var body: some View {
        // The store isn't observable: the screen counts its changes.
        let _ = model.revision
        Form {
            Section {
                ProviderStack(providers: cards, active: store.provider.rawValue,
                              tint: (Color(red: 0.16, green: 0.50, blue: 1.0), Color(red: 0.36, green: 0.22, blue: 0.86)),
                              model: { modelName(kind($0)) }, prompt: { prompt(kind($0)) },
                              use: { model.host?.use(kind($0)) },
                              pickModel: { model.host?.pickModel(kind($0)) },
                              settings: { model.host?.configure(kind($0)) },
                              // Signed out, Intelligram's card has Sign In where the gear is: straight to the browser.
                              needsSignIn: { kind($0) == .aiProxy && store.key(for: .aiProxy) == nil },
                              signIn: { _ in model.host?.signIn() }, signingIn: model.signingIn)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } header: { Text("Chat") } footer: {
                Text("Navigation commands run on the one with the blue ring: tap a card to use it. Each keeps its own model and key.")
            }
            if let message = model.message {
                Section { Label("Couldn't sign in: \(message)", systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red) }
            }
            Section {
                Picker("Intelligram Server", selection: Binding(get: { store.proxyServer }, set: { model.host?.useServer($0) })) {
                    ForEach(AIProxyServer.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Intelligram server")
            } header: { Text("Developer") } footer: {
                Text("Test uses Stripe's test mode and separate accounts.")
            }
        }
        .formStyle(.grouped)
    }

    private func kind(_ id: String) -> AIProviderKind { AIProviderKind(rawValue: id) ?? .onDevice }

    /// The providers' cards, in list order.
    private var cards: [ProviderCardInfo] {
        [
            ProviderCardInfo(id: AIProviderKind.aiProxy.rawValue, title: "Intelligram", tagline: "Every model, no API keys", look: .house,
                             note: store.proxyServer == .test ? "TEST SERVER" : nil,
                             points: ["One bill for every model in multiple apps",
                                      "Login with just your email",
                                      "Requests can finish streaming in the background"]),
            ProviderCardInfo(id: AIProviderKind.onDevice.rawValue, title: "On-Device", tagline: "Apple Intelligence on the robot. Nothing leaves it.", look: .chip),
            ProviderCardInfo(id: AIProviderKind.openRouter.rawValue, title: "OpenRouter", tagline: "Any model that sees and calls tools, on your own key", look: .routes),
            ProviderCardInfo(id: AIProviderKind.anthropic.rawValue, title: "Claude", tagline: "Claude, straight from Anthropic", look: .clay),
            ProviderCardInfo(id: AIProviderKind.local.rawValue, title: "Local Server", tagline: "LM Studio, Ollama or another server on your network", look: .lan),
        ]
    }

    /// The provider's model by name, or nil while it has none to show.
    private func modelName(_ kind: AIProviderKind) -> String? {
        switch kind {
        case .onDevice: return "Apple Intelligence"
        case .aiProxy: return store.model(for: kind)
        case .openRouter, .anthropic: return store.key(for: kind) == nil ? nil : store.model(for: kind)
        case .local: return store.localAddress.isEmpty || store.model(for: kind).isEmpty ? nil : store.model(for: kind)
        }
    }

    private func prompt(_ kind: AIProviderKind) -> String {
        switch kind {
        case .openRouter, .anthropic: return "Add a key"
        case .local: return store.localAddress.isEmpty ? "Add a server" : "Choose a model"
        case .onDevice, .aiProxy: return "Choose a model"
        }
    }
}

/// One provider's settings, behind its card's gear: the key, address or account, and the model's name.
final class AIProviderSettingsViewController: UITableViewController, UITextFieldDelegate {
    private enum Section {
        case about, proxyAccount, address, key, model
    }

    private enum FieldTag: Int {
        case key = 1, model, address
    }

    private let kind: AIProviderKind
    private let store = AISettingsStore.shared
    private var proxyStatus: AIProxyStatus?
    private var proxyMessage: String?
    private var signingIn = false
    private var statusTask: Task<Void, Never>?
    private var editingField = false

    private var sections: [Section] {
        switch kind {
        case .onDevice: return [.about]
        case .aiProxy: return [.proxyAccount, .model]
        case .openRouter, .anthropic: return [.key, .model]
        case .local: return [.address, .model, .key]
        }
    }

    init(kind: AIProviderKind) {
        self.kind = kind
        super.init(style: .insetGrouped)
        title = kind.title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The page in a navigation stack with a Done button, ready to present.
    static func makeSheet(kind: AIProviderKind) -> UINavigationController {
        let navigation = UINavigationController(rootViewController: AIProviderSettingsViewController(kind: kind))
        navigation.overrideUserInterfaceStyle = .dark
        navigation.modalPresentationStyle = .formSheet
        navigation.presentationController?.traitOverrides.userInterfaceStyle = .dark
        return navigation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.keyboardDismissMode = .interactive
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.view.endEditing(true)
            self?.dismiss(animated: true)
        })
        refreshProxyStatus()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        view.endEditing(true)
    }

    // MARK: - Intelligram

    private func refreshProxyStatus() {
        refreshRecommendedModels()
        statusTask?.cancel()
        proxyStatus = nil
        proxyMessage = nil
        guard kind == .aiProxy, let key = store.key(for: .aiProxy) else { return }
        let server = store.proxyServer
        statusTask = Task { [weak self] in
            do {
                let status = try await AIProxyAccount.shared.status(server: server, key: key)
                guard let self, !Task.isCancelled else { return }
                self.proxyStatus = status
            } catch AIProxyError.signedOut {
                guard let self, !Task.isCancelled else { return }
                // The key was revoked from the dashboard.
                if self.store.proxyServer == server { self.store.signOutOfProxy() }
                self.proxyMessage = "You were signed out. Sign in again."
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.proxyMessage = (error as? URLError) != nil ? "Couldn't reach Intelligram." : error.localizedDescription
            }
            self?.tableView.reloadData()
        }
    }

    /// The admin's default model may have changed. A field being typed in is left alone; it shows the new default when next drawn.
    private func refreshRecommendedModels() {
        Task { [weak self] in
            guard let self, await self.store.refreshRecommendedModels(), !self.editingField else { return }
            self.tableView.reloadData()
        }
    }

    private func signIn() {
        guard !signingIn else { return }
        signingIn = true
        proxyMessage = nil
        tableView.reloadData()
        let server = store.proxyServer
        Task { [weak self] in
            var message: String?
            do {
                _ = try await AIProxyAccount.shared.signIn(server: server, from: self?.view.window)
            } catch {
                message = error.localizedDescription
            }
            guard let self else { return }
            self.signingIn = false
            self.refreshProxyStatus()
            self.proxyMessage = message
            self.tableView.reloadData()
        }
    }

    private func manageAccount() {
        guard let key = store.key(for: .aiProxy) else { return }
        let manage = AIProxyManageViewController(server: store.proxyServer, key: key)
        manage.onClose = { [weak self] in
            self?.refreshProxyStatus()
            self?.tableView.reloadData()
        }
        let navigation = UINavigationController(rootViewController: manage)
        navigation.modalPresentationStyle = .pageSheet
        present(navigation, animated: true)
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .proxyAccount: return store.key(for: .aiProxy) == nil ? 1 : 3
        case .model: return 2
        case .about, .address, .key: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .about: return nil
        case .proxyAccount: return store.proxyServer == .test ? "Account (Test server)" : "Account"
        case .address: return "Server address"
        case .key: return kind == .anthropic ? "Claude API key" : kind == .local ? "API key (optional)" : "OpenRouter key"
        case .model: return "Model"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section] {
        case .about:
            return "Navigation commands run on Apple Intelligence on the robot's iPhone. Nothing leaves the robot, and there is nothing to set up."
        case .address:
            return "The robot calls this address, so use the computer's network name or IP address, not localhost. In LM Studio, start the server and turn on Serve on Local Network. /v1 is added if you leave the path out."
        case .proxyAccount:
            return proxyMessage ?? (store.key(for: .aiProxy) == nil
                ? "Sign in with your email. The robot sends each step's camera frame, position and your command to the model, so it needs an internet connection."
                : "Card, receipts, daily limit and usage are in Manage Account. Sign Out forgets this device's key.")
        case .key:
            if kind == .local { return "Only if your server asks for one." }
            let source = kind == .anthropic ? "platform.claude.com" : "openrouter.ai/keys"
            return "Create a key at \(source). It is kept in this device's Keychain and sent to the robot with each command over the encrypted connection. The robot doesn't keep it."
        case .model:
            if kind == .local { return "Type the model's name as the server lists it, or choose it from the server's list. It must accept images and tool calls." }
            return "Leave empty for \(store.defaultModel(for: kind)), type a model's name, or choose from the provider's list."
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch sections[indexPath.section] {
        case .about:
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = "Apple Intelligence"
            content.secondaryText = "On the robot's iPhone"
            content.secondaryTextProperties.color = .secondaryLabel
            content.image = UIImage(systemName: "iphone")
            cell.contentConfiguration = content
            cell.selectionStyle = .none
            return cell

        case .proxyAccount:
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            if store.key(for: .aiProxy) == nil {
                content.text = signingIn ? "Signing In…" : "Sign In with Email…"
                content.textProperties.color = signingIn ? .secondaryLabel : view.tintColor
            } else if indexPath.row == 0 {
                content.text = proxyStatus?.email ?? store.proxyEmail ?? "Signed in"
                content.secondaryText = proxyStatus?.summary
                content.secondaryTextProperties.color = proxyStatus?.billingStatus == "active" ? .secondaryLabel : .systemOrange
                cell.selectionStyle = .none
            } else if indexPath.row == 1 {
                content.text = "Manage Account"
                cell.accessoryType = .disclosureIndicator
            } else {
                content.text = "Sign Out"
                content.textProperties.color = .systemRed
            }
            cell.contentConfiguration = content
            return cell

        case .address:
            let cell = fieldCell(tag: .address, text: store.localAddress, placeholder: "http://192.168.1.20:1234/v1")
            if let field = cell.contentView.subviews.first as? UITextField {
                field.keyboardType = .URL
                field.accessibilityLabel = "Server address"
            }
            return cell

        case .key:
            let cell = fieldCell(tag: .key, text: store.key(for: kind),
                                 placeholder: kind == .anthropic ? "sk-ant-…" : kind == .local ? "None" : "sk-or-…")
            if let field = cell.contentView.subviews.first as? UITextField {
                field.isSecureTextEntry = true
                field.textContentType = .password
                field.accessibilityLabel = "API key"
            }
            return cell

        case .model where indexPath.row == 1:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = "Choose from Available Models…"
            content.textProperties.color = view.tintColor
            content.image = UIImage(systemName: "list.bullet")
            cell.contentConfiguration = content
            return cell

        case .model:
            let model = store.model(for: kind)
            let cell = fieldCell(tag: .model, text: model == store.defaultModel(for: kind) ? nil : model,
                                 placeholder: kind == .local ? "qwen/qwen3-vl-8b" : store.defaultModel(for: kind))
            (cell.contentView.subviews.first as? UITextField)?.accessibilityLabel = "Model name"
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section] {
        case .proxyAccount:
            if store.key(for: .aiProxy) == nil {
                signIn()
            } else if indexPath.row == 1 {
                manageAccount()
            } else if indexPath.row == 2 {
                // Back to the card, which has Sign In.
                store.signOutOfProxy()
                dismiss(animated: true)
            }
        case .model:
            guard indexPath.row == 1 else { return }
            // Save a key or address still being typed, since the list is fetched with them.
            view.endEditing(true)
            present(AIModelPickerViewController.makeSheet(kind: kind) { [weak self] in
                self?.tableView.reloadData()
            }, animated: true)
        case .about, .address, .key:
            break
        }
    }

    // MARK: - Text fields

    private func fieldCell(tag: FieldTag, text: String?, placeholder: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let field = UITextField()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.tag = tag.rawValue
        field.text = text
        field.placeholder = placeholder
        field.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.delegate = self
        cell.contentView.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
            field.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
            field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        return cell
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        editingField = true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        editingField = false
        switch FieldTag(rawValue: textField.tag) {
        case .key:
            guard kind == .openRouter || kind == .anthropic || kind == .local else { return }
            store.setKey(textField.text, for: kind)
        case .address:
            guard kind == .local else { return }
            store.localAddress = textField.text ?? ""
            textField.text = store.localAddress
        case .model:
            guard kind != .onDevice else { return }
            store.setModel(textField.text ?? "", for: kind)
        case nil:
            return
        }
    }
}
