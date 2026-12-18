//
//  AISettingsViewController.swift
//  RoboCar
//
//  Chat's AI settings: which model runs navigation commands, and the key or sign-in it needs.
//

import UIKit

final class AISettingsViewController: UITableViewController, UITextFieldDelegate {
    private enum Section {
        case provider, proxyAccount, key, model, proxyServer
    }

    private enum FieldTag: Int {
        case key = 1, model
    }

    private let store = AISettingsStore.shared
    private var proxyStatus: AIProxyStatus?
    private var proxyMessage: String?
    private var signingIn = false
    private var statusTask: Task<Void, Never>?

    private var sections: [Section] {
        switch store.provider {
        case .onDevice: return [.provider]
        case .aiProxy: return [.provider, .proxyAccount, .model, .proxyServer]
        case .openRouter, .anthropic: return [.provider, .key, .model]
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

    // MARK: - AI Proxy

    private func refreshProxyStatus() {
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
                self.proxyMessage = (error as? URLError) != nil ? "Couldn't reach AI Proxy." : error.localizedDescription
            }
            self?.tableView.reloadData()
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
        case .provider: return AIProviderKind.allCases.count
        case .proxyAccount: return store.key(for: .aiProxy) == nil ? 1 : 3
        case .key, .model, .proxyServer: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .provider: return "Navigation commands run on"
        case .proxyAccount: return store.proxyServer == .test ? "Account (Test server)" : "Account"
        case .key: return store.provider == .anthropic ? "Claude API key" : "OpenRouter key"
        case .model: return "Model"
        case .proxyServer: return "Developer"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section] {
        case .provider:
            return store.provider == .onDevice
                ? "Apple Intelligence on the robot's iPhone. Nothing leaves the robot."
                : "The robot sends each step's camera frame, position and your command to the model, so it needs an internet connection."
        case .proxyAccount:
            return proxyMessage ?? "One pay-as-you-go account for every model, billed daily to your card. No key to manage."
        case .key:
            let source = store.provider == .anthropic ? "platform.claude.com" : "openrouter.ai/keys"
            return "Create a key at \(source). It is kept in this device's Keychain and sent to the robot with each command over the encrypted connection. The robot doesn't keep it."
        case .model:
            return "Leave empty for \(store.provider.defaultModel). The model must accept images and tool calls."
        case .proxyServer:
            return "Test uses Stripe's test mode and separate accounts."
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch sections[indexPath.section] {
        case .provider:
            let kind = AIProviderKind.allCases[indexPath.row]
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = kind == .onDevice ? "On-Device" : kind == .openRouter ? "My OpenRouter Key" : kind == .anthropic ? "My Claude API Key" : "AI Proxy"
            content.secondaryText = providerDetail(kind)
            content.secondaryTextProperties.color = .secondaryLabel
            content.image = UIImage(systemName: providerIcon(kind))
            cell.contentConfiguration = content
            cell.accessoryType = kind == store.provider ? .checkmark : .none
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

        case .key:
            let kind = store.provider
            let cell = fieldCell(tag: .key, text: store.key(for: kind), placeholder: kind == .anthropic ? "sk-ant-…" : "sk-or-…")
            if let field = cell.contentView.subviews.first as? UITextField {
                field.isSecureTextEntry = true
                field.textContentType = .password
                field.accessibilityLabel = "API key"
            }
            return cell

        case .model:
            let kind = store.provider
            let model = store.model(for: kind)
            let cell = fieldCell(tag: .model, text: model == kind.defaultModel ? nil : model, placeholder: kind.defaultModel)
            (cell.contentView.subviews.first as? UITextField)?.accessibilityLabel = "Model name"
            return cell

        case .proxyServer:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = "AI Proxy Server"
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
        case .provider:
            view.endEditing(true)
            let kind = AIProviderKind.allCases[indexPath.row]
            guard kind != store.provider else { return }
            store.provider = kind
            refreshProxyStatus()
            tableView.reloadData()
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
        case .key, .model, .proxyServer:
            break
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
        }
    }

    private func providerIcon(_ kind: AIProviderKind) -> String {
        switch kind {
        case .onDevice: return "iphone"
        case .aiProxy: return "creditcard"
        case .openRouter, .anthropic: return "key"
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

    func textFieldDidEndEditing(_ textField: UITextField) {
        let kind = store.provider
        switch FieldTag(rawValue: textField.tag) {
        case .key:
            guard kind == .openRouter || kind == .anthropic else { return }
            store.setKey(textField.text, for: kind)
        case .model:
            guard kind != .onDevice else { return }
            store.setModel(textField.text ?? "", for: kind)
        case nil:
            return
        }
        // The provider rows show whether a key is saved and which model is in use.
        if let section = sections.firstIndex(of: .provider) {
            tableView.reloadSections(IndexSet(integer: section), with: .none)
        }
    }
}
