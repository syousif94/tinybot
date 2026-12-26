//
//  AIModelPickerViewController.swift
//  RoboCar
//
//  A bottom sheet listing the models a provider offers, read from the provider's own API.
//

import UIKit

final class AIModelPickerViewController: UITableViewController, UISearchResultsUpdating {
    private enum State {
        case loading
        case failed(String)
        case loaded
    }

    private let kind: AIProviderKind
    private let store = AISettingsStore.shared
    private var state = State.loading
    private var models: [AIModelInfo] = []
    private var shown: [AIModelInfo] = []
    private var loadTask: Task<Void, Never>?
    /// Called after a model is chosen and saved.
    var onPick: (() -> Void)?

    init(kind: AIProviderKind) {
        self.kind = kind
        super.init(style: .insetGrouped)
        title = "\(kind.title) Models"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The picker as a half-height sheet that drags up to full height.
    static func makeSheet(kind: AIProviderKind, onPick: @escaping () -> Void) -> UINavigationController {
        let picker = AIModelPickerViewController(kind: kind)
        picker.onPick = onPick
        let navigation = UINavigationController(rootViewController: picker)
        navigation.overrideUserInterfaceStyle = .dark
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            // The sheet's own glass follows the window, not the controller's dark override, and light glass washes out the list.
            sheet.traitOverrides.userInterfaceStyle = .dark
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        }
        return navigation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Search models"
        search.searchBar.autocapitalizationType = .none
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        refreshControl = UIRefreshControl()
        refreshControl?.addAction(UIAction { [weak self] _ in self?.load() }, for: .valueChanged)
        load()
    }

    deinit { loadTask?.cancel() }

    private func load() {
        loadTask?.cancel()
        let access: AIModelAccess
        switch store.listingAccess(for: kind) {
        case .success(let value): access = value
        case .failure(let problem):
            show(.failed(problem.message))
            return
        }
        if models.isEmpty { show(.loading) }
        loadTask = Task { [weak self] in
            do {
                let (data, response) = try await URLSession.shared.data(for: access.modelsRequest())
                let found = try access.models(from: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
                guard let self, !Task.isCancelled else { return }
                // Intelligram's recommended models lead the list.
                self.models = AIRecommendedModels.ordered(found, recommended: self.kind == .aiProxy ? self.store.recommendedModels : [])
                self.show(found.isEmpty ? .failed("\(access.label) lists no models that take images and tool calls.") : .loaded)
            } catch {
                guard let self, !Task.isCancelled else { return }
                let offline = (error as? URLError).map { _ in
                    self.kind == .local
                        ? "Couldn't reach the server from this device. You can still type the model's name."
                        : "Couldn't reach \(access.label). Check the connection and pull to try again."
                }
                self.show(.failed(offline ?? error.localizedDescription))
            }
        }
    }

    private func show(_ state: State) {
        self.state = state
        refreshControl?.endRefreshing()
        filter()
    }

    private func filter() {
        let words = (navigationItem.searchController?.searchBar.text ?? "").lowercased().split(separator: " ")
        shown = words.isEmpty ? models : models.filter { model in
            let text = "\(model.name) \(model.id)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        tableView.reloadData()
    }

    func updateSearchResults(for searchController: UISearchController) { filter() }

    // MARK: - Table

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if case .loaded = state { return shown.count }
        return 1
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard case .loaded = state else { return nil }
        if shown.isEmpty { return "No model matches." }
        return kind == .local ? "Pick one that takes images and tool calls." : "Only models that take images and tool calls are listed."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        switch state {
        case .loading:
            content.text = "Loading models…"
            content.textProperties.color = .secondaryLabel
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            cell.accessoryView = spinner
            cell.selectionStyle = .none
        case .failed(let message):
            content.text = message
            content.textProperties.color = .secondaryLabel
            content.image = UIImage(systemName: "exclamationmark.triangle")
            content.imageProperties.tintColor = .systemOrange
            cell.selectionStyle = .none
        case .loaded:
            let model = shown[indexPath.row]
            let row = AIModelCell(style: .default, reuseIdentifier: nil)
            row.show(model, selected: model.id == store.model(for: kind))
            return row
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard case .loaded = state, shown.indices.contains(indexPath.row) else { return }
        store.setModel(shown[indexPath.row].id, for: kind)
        onPick?()
        // The search controller sits on top while it is active, so close from the presenter.
        (presentingViewController ?? self).dismiss(animated: true)
    }
}

/// A model's name, its id in small monospaced type, and its price on a line of its own.
private final class AIModelCell: UITableViewCell {
    private let nameLabel = UILabel()
    private let idLabel = UILabel()
    private let priceLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        nameLabel.font = .preferredFont(forTextStyle: .body)
        nameLabel.numberOfLines = 2
        idLabel.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
        idLabel.textColor = .secondaryLabel
        idLabel.lineBreakMode = .byTruncatingMiddle
        for label in [nameLabel, idLabel, priceLabel] { label.adjustsFontForContentSizeCategory = true }
        let stack = UIStackView(arrangedSubviews: [nameLabel, idLabel, priceLabel])
        stack.axis = .vertical
        stack.spacing = 3
        stack.setCustomSpacing(7, after: idLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -11),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ model: AIModelInfo, selected: Bool) {
        nameLabel.text = model.name
        idLabel.text = model.id
        idLabel.isHidden = model.id == model.name
        accessoryType = selected ? .checkmark : .none
        priceLabel.isHidden = model.price == nil
        guard let price = model.price else {
            accessibilityLabel = model.name
            return
        }
        let size = UIFont.preferredFont(forTextStyle: .footnote).pointSize
        let strong: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold), .foregroundColor: UIColor.label]
        let quiet: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size), .foregroundColor: UIColor.secondaryLabel]
        let faint: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size), .foregroundColor: UIColor.tertiaryLabel]
        let text = NSMutableAttributedString()
        if price.isFree {
            text.append(NSAttributedString(string: "Free", attributes: [.font: UIFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: UIColor.systemGreen]))
            accessibilityLabel = "\(model.name), free"
        } else {
            text.append(NSAttributedString(string: price.inputText, attributes: strong))
            text.append(NSAttributedString(string: " in", attributes: quiet))
            text.append(NSAttributedString(string: "   ·   ", attributes: faint))
            text.append(NSAttributedString(string: price.outputText, attributes: strong))
            text.append(NSAttributedString(string: " out", attributes: quiet))
            text.append(NSAttributedString(string: "   per 1M tokens", attributes: faint))
            accessibilityLabel = "\(model.name), \(price.inputText) in, \(price.outputText) out per million tokens"
        }
        priceLabel.attributedText = text
    }
}
