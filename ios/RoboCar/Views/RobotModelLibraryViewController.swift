import UIKit

final class RobotModelLibraryViewController: UITableViewController {
    private let library: RobotModelLibrary
    private let currentRevisionID: () -> String?
    private let onOpen: (RobotModelRevision) -> Void
    private let onDelete: (String) -> Void
    private var versions: [RobotModelRevision] = []
    private lazy var editItem = UIBarButtonItem(title: "Edit", style: .plain, target: self, action: #selector(toggleEditing))

    init(library: RobotModelLibrary, currentRevisionID: @escaping () -> String?,
         onOpen: @escaping (RobotModelRevision) -> Void, onDelete: @escaping (String) -> Void) {
        self.library = library
        self.currentRevisionID = currentRevisionID
        self.onOpen = onOpen
        self.onDelete = onDelete
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Navigation-wrapped library hosted in a panel (Catalyst window or iOS sheet).
    static func panel(library: RobotModelLibrary, currentRevisionID: @escaping () -> String?,
                      onOpen: @escaping (RobotModelRevision) -> Void, onDelete: @escaping (String) -> Void) -> PanelViewController {
        let list = RobotModelLibraryViewController(library: library, currentRevisionID: currentRevisionID, onOpen: onOpen, onDelete: onDelete)
        let navigation = UINavigationController(rootViewController: list)
        let panel = PanelViewController()
        panel.addChild(navigation)
        navigation.view.frame = panel.view.bounds
        navigation.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        panel.view.addSubview(navigation.view)
        navigation.didMove(toParent: panel)
        panel.preferredContentSize = CGSize(width: 480, height: 560)
        return panel
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        #if targetEnvironment(macCatalyst)
        navigationItem.rightBarButtonItem = editItem
        #else
        title = "Model Library"
        navigationItem.leftBarButtonItem = editItem
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            PanelPresentation.close(self.navigationController?.parent ?? self)
        })
        #endif
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "model")
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .robotModelLibraryChanged, object: nil)
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    @objc private func toggleEditing() { setEditing(!isEditing, animated: true) }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        editItem.title = editing ? "Done" : "Edit"
    }

    @objc private func reload() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.reload() }
            return
        }
        do {
            try library.migrate()
            versions = RobotModelRevision.heads(try library.revisions()).sorted {
                let left = library.displayName($0), right = library.displayName($1)
                return left.localizedStandardCompare(right) == .orderedAscending
                    || (left == right && $0.createdAt > $1.createdAt)
            }
        } catch {
            versions = []
            showError(error.localizedDescription)
        }
        tableView.reloadData()
        updateEmptyState()
    }

    private func updateEmptyState() {
        guard versions.isEmpty else { tableView.backgroundView = nil; return }
        var content = UIListContentConfiguration.cell()
        content.text = "No models"
        content.secondaryText = "Import a GLB or .robocar file to add one."
        content.textProperties.alignment = .center
        content.secondaryTextProperties.alignment = .center
        content.textProperties.color = .secondaryLabel
        tableView.backgroundView = UIListContentView(configuration: content)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { versions.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let version = versions[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "model", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.image = UIImage(systemName: "cube")
        content.text = library.displayName(version) + (hasConflict(version) ? " (conflict)" : "")
        // Root imports use a fixed epoch timestamp so identical imports hash identically.
        let date = version.createdAt.timeIntervalSince1970 == 0 ? "" : " · " + version.createdAt.formatted(date: .abbreviated, time: .shortened)
        content.secondaryText = version.author + date
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = version.id == currentRevisionID() ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let version = versions[indexPath.row]
        onOpen(version)
        PanelPresentation.close(navigationController?.parent ?? self)
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        if editingStyle == .delete { confirmDelete(versions[indexPath.row]) }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let version = versions[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
            self?.confirmDelete(version)
            done(false)
        }
        delete.image = UIImage(systemName: "trash")
        let rename = UIContextualAction(style: .normal, title: "Rename") { [weak self] _, _, done in
            self?.rename(version)
            done(true)
        }
        rename.image = UIImage(systemName: "pencil")
        rename.backgroundColor = .systemBlue
        let copy = UIContextualAction(style: .normal, title: "Duplicate") { [weak self] _, _, done in
            self?.duplicate(version)
            done(true)
        }
        copy.image = UIImage(systemName: "plus.square.on.square")
        copy.backgroundColor = .systemIndigo
        return UISwipeActionsConfiguration(actions: [delete, rename, copy])
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let version = versions[indexPath.row]
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "Rename", image: UIImage(systemName: "pencil")) { _ in self?.rename(version) },
                UIAction(title: "Duplicate", image: UIImage(systemName: "plus.square.on.square")) { _ in self?.duplicate(version) },
                UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in self?.confirmDelete(version) }
            ])
        })
    }

    private func duplicate(_ version: RobotModelRevision) {
        do { try library.duplicate(version, author: UIDevice.current.name) }
        catch { showError(error.localizedDescription) }
    }

    private func hasConflict(_ version: RobotModelRevision) -> Bool {
        versions.filter { $0.documentID == version.documentID }.count > 1
    }

    private func rename(_ version: RobotModelRevision) {
        let alert = UIAlertController(title: "Rename Model", message: nil, preferredStyle: .alert)
        alert.addTextField { [library] field in
            field.placeholder = "Name"
            field.text = library.displayName(version)
            field.clearButtonMode = .whileEditing
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
            guard let self, let name = alert?.textFields?.first?.text else { return }
            do { try self.library.rename(documentID: version.documentID, to: name) }
            catch { self.showError(error.localizedDescription) }
        })
        present(alert, animated: true)
    }

    private func confirmDelete(_ version: RobotModelRevision) {
        let name = library.displayName(version)
        let conflict = hasConflict(version) ? " Other versions of this model are kept." : ""
        let alert = UIAlertController(title: "Delete \"\(name)\"?",
            message: "This version and its edit history will be removed from this device.\(conflict)", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                try self.library.delete(head: version)
                self.onDelete(version.id)
            } catch { self.showError(error.localizedDescription) }
        })
        present(alert, animated: true)
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(title: "Model Library", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
