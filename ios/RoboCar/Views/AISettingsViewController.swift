//
//  AISettingsViewController.swift
//  RoboCar
//
//  Chat's AI settings: which model runs navigation commands, and the key or sign-in it needs.
//

import UIKit

final class AISettingsViewController: UITableViewController, UITextFieldDelegate {
    private enum Section {
        case provider, proxyAccount, address, key, model, proxyServer
    }

    private enum FieldTag: Int {
        case key = 1, model, address
    }

    private let store = AISettingsStore.shared
    private var proxyStatus: AIProxyStatus?
    private var proxyMessage: String?
    private var signingIn = false
    private var statusTask: Task<Void, Never>?
    private var editingField = false

    private var sections: [Section] {
        switch store.provider {
        case .onDevice: return [.provider]
        case .aiProxy: return [.provider, .proxyAccount, .model, .proxyServer]
        case .openRouter, .anthropic: return [.provider, .key, .model]
        case .local: return [.provider, .address, .model, .key]
        }
    }

    init() {
        super.init(style: .insetGrouped)
        title = "AI Model"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
        guard store.provider == .aiProxy, let key = store.key(for: .aiProxy) else { return }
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
        case .provider, .address, .key, .proxyServer: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .provider: return nil
        case .proxyAccount: return store.proxyServer == .test ? "Account (Test server)" : "Account"
        case .address: return "Server address"
        case .key: return store.provider == .anthropic ? "Claude API key" : store.provider == .local ? "API key (optional)" : "OpenRouter key"
        case .model: return "Model"
        case .proxyServer: return "Developer"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section] {
        case .provider:
            switch store.provider {
            case .onDevice:
                return "Navigation commands run on Apple Intelligence on the robot's iPhone. Nothing leaves the robot."
            case .local:
                return "The robot sends each step's camera frame, position and your command to a model server on your network, such as LM Studio or Ollama."
            case .aiProxy, .openRouter, .anthropic:
                return "The robot sends each step's camera frame, position and your command to the model, so it needs an internet connection."
            }
        case .address:
            return "The robot calls this address, so use the computer's network name or IP address, not localhost. In LM Studio, start the server and turn on Serve on Local Network. /v1 is added if you leave the path out."
        case .proxyAccount:
            return proxyMessage ?? "• One bill for every model in multiple apps\n• Login with just your email\n• Requests can finish streaming in the background"
        case .key:
            if store.provider == .local { return "Only if your server asks for one." }
            let source = store.provider == .anthropic ? "platform.claude.com" : "openrouter.ai/keys"
            return "Create a key at \(source). It is kept in this device's Keychain and sent to the robot with each command over the encrypted connection. The robot doesn't keep it."
        case .model:
            if store.provider == .local { return "Type the model's name as the server lists it, or choose it from the server's list. It must accept images and tool calls." }
            return "Leave empty for \(store.defaultModel(for: store.provider)), type a model's name, or choose from the provider's list."
        case .proxyServer:
            return "Test uses Stripe's test mode and separate accounts."
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch sections[indexPath.section] {
        case .provider:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = "Provider"
            cell.contentConfiguration = content
            cell.selectionStyle = .none
            var configuration = UIButton.Configuration.plain()
            configuration.title = menuTitle(store.provider)
            configuration.image = UIImage(systemName: "chevron.up.chevron.down")
            configuration.imagePlacement = .trailing
            configuration.imagePadding = 6
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(scale: .small)
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 0)
            let button = UIButton(configuration: configuration)
            button.accessibilityLabel = "Provider: \(menuTitle(store.provider))"
            button.showsMenuAsPrimaryAction = true
            button.menu = UIMenu(children: AIProviderKind.allCases.map { kind in
                UIAction(title: menuTitle(kind), subtitle: providerDetail(kind), image: UIImage(systemName: providerIcon(kind)),
                         state: kind == store.provider ? .on : .off) { [weak self] _ in
                    self?.select(kind)
                }
            })
            button.sizeToFit()
            cell.accessoryView = button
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
            let kind = store.provider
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
            let kind = store.provider
            let model = store.model(for: kind)
            let cell = fieldCell(tag: .model, text: model == store.defaultModel(for: kind) ? nil : model,
                                 placeholder: kind == .local ? "qwen/qwen3-vl-8b" : store.defaultModel(for: kind))
            (cell.contentView.subviews.first as? UITextField)?.accessibilityLabel = "Model name"
            return cell

        case .proxyServer:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = "Intelligram Server"
            cell.contentConfiguration = content
            cell.selectionStyle = .none
            let control = UISegmentedControl(items: AIProxyServer.allCases.map(\.title))
            control.selectedSegmentIndex = AIProxyServer.allCases.firstIndex(of: store.proxyServer) ?? 0
            control.addAction(UIAction { [weak self] action in
                guard let self, let control = action.sender as? UISegmentedControl else { return }
                self.view.endEditing(true)
                self.store.proxyServer = AIProxyServer.allCases[control.selectedSegmentIndex]
                self.refreshProxyStatus()
                self.tableView.reloadData()
            }, for: .valueChanged)
            cell.accessoryView = control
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
                store.signOutOfProxy()
                refreshProxyStatus()
                tableView.reloadData()
            }
        case .model:
            guard indexPath.row == 1 else { return }
            // Save a key or address still being typed, since the list is fetched with them.
            view.endEditing(true)
            present(AIModelPickerViewController.makeSheet(kind: store.provider) { [weak self] in
                self?.tableView.reloadData()
            }, animated: true)
        case .provider, .address, .key, .proxyServer:
            break
        }
    }

    private func select(_ kind: AIProviderKind) {
        view.endEditing(true)
        guard kind != store.provider else { return }
        store.provider = kind
        refreshProxyStatus()
        tableView.reloadData()
    }

    private func menuTitle(_ kind: AIProviderKind) -> String {
        switch kind {
        case .onDevice: return "On-Device"
        case .aiProxy: return "Intelligram"
        case .openRouter: return "OpenRouter Key"
        case .anthropic: return "Claude API Key"
        case .local: return "Local Server"
        }
    }

    private func providerDetail(_ kind: AIProviderKind) -> String {
        switch kind {
        case .onDevice:
            return "Apple Intelligence on the robot"
        case .aiProxy:
            let badge = store.proxyServer == .test ? " · TEST" : ""
            return (store.key(for: .aiProxy) == nil ? "Not signed in" : store.proxyEmail ?? "Signed in") + badge
        case .openRouter, .anthropic:
            return store.key(for: kind) == nil ? "No key yet" : store.model(for: kind)
        case .local:
            return store.localAddress.isEmpty ? "LM Studio, Ollama…" : store.model(for: .local).isEmpty ? "No model yet" : store.model(for: .local)
        }
    }

    private func providerIcon(_ kind: AIProviderKind) -> String {
        switch kind {
        case .onDevice: return "iphone"
        case .aiProxy: return "creditcard"
        case .openRouter, .anthropic: return "key"
        case .local: return "desktopcomputer"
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
        let kind = store.provider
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
        // The provider menu shows whether each one is set up.
        if let section = sections.firstIndex(of: .provider) {
            tableView.reloadSections(IndexSet(integer: section), with: .none)
        }
    }
}
