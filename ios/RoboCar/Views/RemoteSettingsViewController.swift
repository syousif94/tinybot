import UIKit

/// Controller settings laid out like the Settings app: a list of pages with icons, inside its own navigation stack.
final class RemoteControlSettingsViewController: PanelViewController, ModeSettings {
    enum Mode { case combined, settings, servos }
    private let mode: Mode
    private let client: RemoteControlClientService
    private var discoveredHosts: [RemotePeer]
    private let keyboardDriveState = KeyboardDriveState()
    let navigation = UINavigationController()
    private let servoListView = ServoControlListView()
    private let servoStatusLabel = UILabel()
    private let servoRangeField = UITextField()
    private let servoCommander: RemoteServoCommander
    private var servoIDs: [UInt8] = []
    private var connected = false
    private weak var rootPage: SettingsListController?
    private weak var devicesPage: SettingsListController?

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(doneTapped)),
            UIKeyCommand(input: "w", modifierFlags: .command, action: #selector(doneTapped))
        ]
    }

    init(client: RemoteControlClientService, discoveredHosts: [RemotePeer], mode: Mode = .combined) {
        self.client = client
        self.discoveredHosts = discoveredHosts
        self.mode = mode
        servoCommander = RemoteServoCommander(client: client)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .systemGroupedBackground
        setupServos()
        let root: UIViewController
        if mode == .servos {
            root = makeServosPage()
        } else {
            let page = SettingsListController(style: .insetGrouped) { [weak self] in self?.rootSections() ?? [] }
            page.title = "Settings"
            page.navigationItem.largeTitleDisplayMode = .always
            page.navigationItem.leftBarButtonItem = modeMenuItem(current: .controller)
            rootPage = page
            root = page
        }
        #if !targetEnvironment(macCatalyst)
        root.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.doneTapped() })
        #endif
        navigation.navigationBar.prefersLargeTitles = true
        navigation.setViewControllers([root], animated: false)
        addChild(navigation)
        navigation.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(navigation.view)
        NSLayoutConstraint.activate([
            navigation.view.topAnchor.constraint(equalTo: view.topAnchor),
            navigation.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            navigation.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            navigation.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        navigation.didMove(toParent: self)
        for name in [Notification.Name.remotePeersChanged, .remoteConnectionHistoryChanged, .remoteCommsLogChanged, .esp32ConnectionChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(reloadPages), name: name, object: nil)
        }
        #if targetEnvironment(macCatalyst)
        NotificationCenter.default.addObserver(self, selector: #selector(reloadPages), name: .macUpdaterChanged, object: nil)
        #endif
        setConnected(client.isConnected)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        updateServoScreenActive()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopKeyboardDriveIfNeeded()
        servoListView.setScreenActive(false)
    }

    override func panelVisibilityChanged(_ visible: Bool) {
        super.panelVisibilityChanged(visible)
        updateServoScreenActive(visible: visible)
    }

    override func panelResignedKey() {
        stopKeyboardDriveIfNeeded()
        if mode != .servos { client.sendStopDrive() }
        servoListView.stopAllJogs()
    }

    // MARK: - Data from the home screen

    func setConnected(_ connected: Bool) {
        guard isViewLoaded else { return }
        self.connected = connected
        servoListView.setControlsEnabled(connected)
        if !connected {
            servoListView.setServoIDs([])
            setServoStatus("Disconnected")
        } else if servoIDs.isEmpty {
            setServoStatus("Scan to list servos")
        }
        reloadPages()
    }

    func updateDiscoveredHosts(_ hosts: [RemotePeer]) {
        discoveredHosts = hosts
        if isViewLoaded { reloadPages() }
    }

    func seedServoData(ids: [UInt8], positions: [UInt8: UInt16], states: [UInt8: ServoState], axisStatuses: [UInt8: ServoAxisStatus]) {
        loadViewIfNeeded()
        servoIDs = ids
        servoListView.setServoIDs(ids)
        if !positions.isEmpty { servoListView.apply(positions: positions) }
        states.values.forEach { servoListView.apply(state: $0) }
        axisStatuses.values.forEach { servoListView.apply(axisStatus: $0) }
        reloadPages()
    }

    func updateServoIDs(_ ids: [UInt8]) {
        guard isViewLoaded else { return }
        servoIDs = ids
        servoListView.setServoIDs(ids)
        setServoStatus(ids.isEmpty ? "No servos found" : "\(ids.count) servo\(ids.count == 1 ? "" : "s") found")
        reloadPages()
    }

    func applyServoPositions(_ positions: [UInt8: UInt16]) {
        guard isViewLoaded else { return }
        servoListView.apply(positions: positions)
    }

    func applyServoState(_ state: ServoState) {
        guard isViewLoaded else { return }
        servoListView.apply(state: state)
    }

    func applyServoAxisStatus(_ status: ServoAxisStatus) {
        guard isViewLoaded else { return }
        servoListView.apply(axisStatus: status)
    }

    // MARK: - Keyboard driving

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !view.hasFirstResponderTextInput, handleKeyboardDrive(keyboardDriveState.pressesBegan(presses)) { return }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !view.hasFirstResponderTextInput, handleKeyboardDrive(keyboardDriveState.pressesEnded(presses)) { return }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !view.hasFirstResponderTextInput, handleKeyboardDrive(keyboardDriveState.pressesEnded(presses)) { return }
        super.pressesCancelled(presses, with: event)
    }

    private func handleKeyboardDrive(_ vector: KeyboardDriveVector?) -> Bool {
        guard let vector else { return false }
        if vector.isActive { client.sendDrive(x: vector.x, y: vector.y) } else { client.sendStopDrive() }
        return true
    }

    private func stopKeyboardDriveIfNeeded() {
        _ = handleKeyboardDrive(keyboardDriveState.reset())
    }

    // MARK: - Pages

    @objc private func reloadPages() {
        guard isViewLoaded else { return }
        for page in navigation.viewControllers.compactMap({ $0 as? SettingsListController }) { page.reload() }
    }

    private var connectedPeer: RemotePeer? { connected ? RemoteControlIrohSession.shared.connectedPeer : nil }

    private func rootSections() -> [SettingsSection] {
        let peer = connectedPeer
        let robot = SettingsRow(title: peer?.name ?? "No Robot Connected",
                                subtitle: peer == nil ? RemoteControlIrohSession.shared.status : "Connected",
                                icon: "dot.radiowaves.left.and.right", color: peer == nil ? .systemGray : .systemGreen) { [weak self] in self?.showDevices() }
        let devices = SettingsRow(title: "Paired Devices", detail: discoveredHosts.isEmpty ? "None" : "\(discoveredHosts.count)",
                                  icon: "antenna.radiowaves.left.and.right", color: .systemBlue) { [weak self] in self?.showDevices() }
        let servos = SettingsRow(title: "Servos", detail: servoIDs.isEmpty ? nil : "\(servoIDs.count)",
                                 icon: "slider.horizontal.3", color: .systemOrange) { [weak self] in self?.showServos() }
        let log = SettingsRow(title: "Communication Log", detail: "\(RemoteCommsLog.shared.entries.count)",
                              icon: "list.bullet.rectangle.portrait", color: .systemGray) { [weak self] in self?.showLog() }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let ble = ESP32BLEManager.shared
        let board = SettingsRow(title: "ESP32 Board", detail: ble.connectionState == .disconnected ? "Not Connected" : ble.connectionState.displayText,
                                icon: "cpu", color: ble.connectionState == .disconnected ? .systemGray : .systemYellow) { [weak self] in
            self?.navigation.pushViewController(ESP32BoardViewController(), animated: true)
        }
        var robotRows = [devices, servos]
        var deviceRows = [board]
        #if targetEnvironment(macCatalyst)
        robotRows.append(SettingsRow(title: "Firmware", icon: "memorychip", color: .systemIndigo) { [weak self] in
            self?.navigation.pushViewController(FirmwareUpdater.makePage(), animated: true)
        })
        deviceRows.append(MacUpdater.shared.settingsRow { [weak self] in self?.navigation.pushViewController($0, animated: true) })
        #endif
        return [
            SettingsSection(rows: [robot]),
            SettingsSection(header: "Robot", rows: robotRows),
            SettingsSection(header: "This Device", rows: deviceRows, footer: "Connect the robot's board over Bluetooth to make this device its brain."),
            SettingsSection(header: "Diagnostics", rows: [log], footer: "TinyBot \(version) (\(build))")
        ]
    }

    private func showDevices() {
        if navigation.topViewController === devicesPage { return }
        let page = SettingsListController(style: .insetGrouped) { [weak self] in self?.deviceSections() ?? [] }
        page.title = "Paired Devices"
        page.navigationItem.largeTitleDisplayMode = .never
        devicesPage = page
        navigation.pushViewController(page, animated: true)
    }

    private func deviceSections() -> [SettingsSection] {
        pairedDeviceSections(connectedID: connectedPeer?.id, connect: { [weak self] host in self?.client.connect(to: host) }) { [weak self] in
            guard let self else { return }
            self.client.sendStopDrive()
            RemotePairingViewController.show(from: self)
        }
    }

    private func showServos() {
        navigation.pushViewController(makeServosPage(), animated: true)
        updateServoScreenActive()
    }

    private func showLog() {
        navigation.pushViewController(CommsLogController(), animated: true)
    }

    // MARK: - Servos

    private func setupServos() {
        servoListView.commander = servoCommander
        servoListView.onStatus = { [weak self] text, isError in self?.setServoStatus(text, error: isError) }
        servoListView.presentConfirmation = { [weak self] title, message, action in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Confirm", style: .destructive) { _ in action() })
            self?.present(alert, animated: true)
        }
        servoStatusLabel.text = "Scan to list servos"
    }

    private func setServoStatus(_ text: String, error: Bool = false) {
        servoStatusLabel.text = text
        servoStatusLabel.textColor = error ? .systemRed : .secondaryLabel
    }

    private func updateServoScreenActive(visible: Bool = true) {
        let showing = navigation.viewControllers.contains { $0.view.tag == Self.servosPageTag }
        servoListView.setScreenActive(visible && showing)
    }

    private static let servosPageTag = 4411

    private func makeServosPage() -> UIViewController {
        let page = ServoScanPageController(listView: servoListView, statusLabel: servoStatusLabel, rangeField: servoRangeField) { [weak self] in
            self?.scanServos()
        }
        page.navigationItem.largeTitleDisplayMode = mode == .servos ? .always : .never
        page.onDisappear = { [weak self] in
            DispatchQueue.main.async { self?.updateServoScreenActive() }
        }
        page.view.tag = Self.servosPageTag
        return page
    }

    /// Accepts "1-20", "1–20", "1 20" or a single ID.
    private func scanServos() {
        view.endEditing(true)
        let (from, to) = ServoScanPageController.range(in: servoRangeField)
        guard connected else {
            setServoStatus("Connect to a robot to scan", error: true)
            return
        }
        servoCommander.rescanServos(from: from, to: to)
        setServoStatus(from == to ? "Looking for servo \(from)…" : "Scanning IDs \(from)–\(to)…")
    }

    @objc private func doneTapped() {
        PanelPresentation.close(self)
    }
}

// MARK: - Settings list

/// A small pull-down at the top of Settings that switches what this device is.
func modeMenuItem(current: ModeViewController.Mode) -> UIBarButtonItem {
    let controller = current == .controller
    let menu = UIMenu(title: "Use This Device As", children: [
        UIAction(title: "Controller", subtitle: "Drives a robot from here", image: UIImage(systemName: "gamecontroller"), state: controller ? .on : .off) { _ in
            ModeViewController.current?.choose(.controller)
        },
        UIAction(title: "Brain", subtitle: "Rides on the robot", image: UIImage(systemName: "cpu"), state: controller ? .off : .on) { _ in
            ModeViewController.current?.choose(.brain)
        }
    ])
    var configuration = UIButton.Configuration.plain()
    configuration.title = controller ? "Controller" : "Brain"
    configuration.image = UIImage(systemName: "chevron.up.chevron.down")
    configuration.imagePlacement = .trailing
    configuration.imagePadding = 4
    configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
    let button = UIButton(configuration: configuration)
    button.menu = menu
    button.showsMenuAsPrimaryAction = true
    button.accessibilityLabel = "Device mode: " + (controller ? "Controller" : "Brain")
    return UIBarButtonItem(customView: button)
}

struct SettingsRow {
    var title: String
    var subtitle: String?
    var detail: String?
    var icon: String?
    var color: UIColor = .systemGray
    var checked = false
    var tint = false
    var destructive = false
    var selectable = true
    var action: (() -> Void)?
    /// Shown dimmed and not tappable, like an unavailable Settings action.
    var disabled = false
    /// Swipe action, such as Forget for a paired device.
    var swipe: (title: String, action: () -> Void)?
    /// An editable field shown across the row, kept by its owner so typing survives reloads.
    var field: UITextField?

    init(title: String, subtitle: String? = nil, detail: String? = nil, icon: String? = nil, color: UIColor = .systemGray,
         checked: Bool = false, tint: Bool = false, destructive: Bool = false, selectable: Bool = true, action: (() -> Void)? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.icon = icon
        self.color = color
        self.checked = checked
        self.tint = tint
        self.destructive = destructive
        self.selectable = selectable && action != nil
        self.action = action
    }

    init(field: UITextField, icon: String? = nil, color: UIColor = .systemGray) {
        self.init(title: "", icon: icon, color: color)
        self.field = field
    }
}

struct SettingsSection {
    var header: String?
    var rows: [SettingsRow]
    var footer: String?
}

/// A grouped list of rows with Settings-style icon tiles, rebuilt from its source on reload.
class SettingsListController: UITableViewController {
    var source: () -> [SettingsSection]
    private var sections: [SettingsSection] = []

    init(style: UITableView.Style, source: @escaping () -> [SettingsSection]) {
        self.source = source
        super.init(style: style)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.keyboardDismissMode = .interactive
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    func reload() {
        guard isViewLoaded else { return }
        sections = source()
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].header }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        cell.contentView.subviews.filter { $0 is UITextField }.forEach { $0.removeFromSuperview() }
        if let field = row.field {
            var content = UIListContentConfiguration.cell()
            if let icon = row.icon {
                content.image = Self.tile(icon, color: row.color)
                content.imageToTextPadding = 14
            }
            content.text = " "
            cell.contentConfiguration = content
            field.removeFromSuperview()
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(field)
            field.alpha = field.isEnabled ? 1 : 0.5
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor, constant: row.icon == nil ? 0 : 44),
                field.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                field.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            ])
            cell.accessoryType = .none
            cell.selectionStyle = .none
            return cell
        }
        var content = row.subtitle == nil ? UIListContentConfiguration.valueCell() : UIListContentConfiguration.subtitleCell()
        content.text = row.title
        content.secondaryText = row.subtitle ?? row.detail
        if row.subtitle != nil { content.secondaryTextProperties.color = .secondaryLabel }
        if let icon = row.icon {
            content.image = Self.tile(icon, color: row.color)
            content.imageProperties.cornerRadius = 7
            content.imageToTextPadding = 14
        }
        if row.disabled { content.textProperties.color = .tertiaryLabel }
        else if row.destructive { content.textProperties.color = .systemRed; content.textProperties.alignment = .center }
        else if row.tint { content.textProperties.color = .tintColor }
        cell.contentConfiguration = content
        cell.accessoryType = row.checked ? .checkmark : (row.selectable && !row.tint && !row.destructive ? .disclosureIndicator : .none)
        if row.checked { cell.accessoryType = .checkmark }
        cell.selectionStyle = row.selectable ? .default : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        sections[indexPath.section].rows[indexPath.row].selectable
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let swipe = sections[indexPath.section].rows[indexPath.row].swipe else { return nil }
        return UISwipeActionsConfiguration(actions: [UIContextualAction(style: .destructive, title: swipe.title) { _, _, done in
            swipe.action()
            done(true)
        }])
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        sections[indexPath.section].rows[indexPath.row].action?()
    }

    private static var tiles: [String: UIImage] = [:]

    /// A white symbol on a rounded colored square, like the Settings app's icons.
    static func tile(_ symbol: String, color: UIColor) -> UIImage {
        let key = symbol + color.description
        if let cached = tiles[key] { return cached }
        let size = CGSize(width: 30, height: 30)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 7).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            guard let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?.withTintColor(.white, renderingMode: .alwaysOriginal) else { return }
            let scale = min(20 / glyph.size.width, 20 / glyph.size.height, 1)
            let drawn = CGSize(width: glyph.size.width * scale, height: glyph.size.height * scale)
            glyph.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2, width: drawn.width, height: drawn.height))
        }
        tiles[key] = image
        return image
    }
}

/// Paired devices with a way to pair more, then recent connections. A controller taps one to connect to it.
func pairedDeviceSections(connectedID: String?, connect: ((RemotePeer) -> Void)?, disconnect: (() -> Void)? = nil,
                          pairNew: @escaping () -> Void) -> [SettingsSection] {
    let dates = DateFormatter()
    dates.dateStyle = .medium
    dates.timeStyle = .none
    let peers = RemoteControlIrohSession.shared.store?.peers ?? []
    var rows = peers.map { peer in
        let connected = connectedID == peer.id
        let last = RemoteConnectionHistory.shared.lastConnected(peer.id).map { "Last connected " + relativeDate($0) } ?? "Paired \(dates.string(from: peer.pairedAt))"
        var row = SettingsRow(title: peer.name, subtitle: connected ? "Connected" : last,
                              icon: peer.role == .robot ? "car.side.fill" : "iphone", color: connected ? .systemGreen : .systemBlue,
                              checked: connected, action: connect.map { connect in { connect(peer) } })
        row.swipe = ("Forget", { try? RemoteControlIrohSession.shared.removePeer(peer.id) })
        return row
    }
    if connectedID != nil, let disconnect {
        rows.append(SettingsRow(title: "Disconnect", icon: "xmark", color: .systemRed, tint: true, action: disconnect))
    }
    rows.append(SettingsRow(title: "Pair New Device…", icon: "qrcode.viewfinder", color: .systemIndigo,
                            tint: true, action: pairNew))
    let footer = peers.isEmpty
        ? "Scan the other device's QR code, or show it this one's."
        : (connect == nil ? "Swipe a device to forget it." : "Tap the device on your robot to connect to it, or swipe to forget one.")
    var sections = [SettingsSection(header: "Devices", rows: rows, footer: footer)]
    let history = RemoteConnectionHistory.shared.entries.prefix(50).map { entry in
        SettingsRow(title: entry.name, subtitle: (entry.connected ? "Connected " : "Disconnected ") + relativeDate(entry.date),
                    icon: entry.connected ? "link" : "link.badge.plus", color: entry.connected ? .systemGreen : .systemGray)
    }
    if history.isEmpty {
        sections.append(SettingsSection(header: "History", rows: [], footer: "Connections appear here."))
    } else {
        sections.append(SettingsSection(header: "History", rows: Array(history)))
        sections.append(SettingsSection(rows: [SettingsRow(title: "Clear History", destructive: true) { RemoteConnectionHistory.shared.clear() }]))
    }
    return sections
}

func relativeDate(_ date: Date) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .full
    return Date().timeIntervalSince(date) < 60 ? "just now" : formatter.localizedString(for: date, relativeTo: Date())
}

/// Scan an ID range, optionally switch torque for every found servo, and control each servo below.
final class ServoScanPageController: UIViewController {
    var onDisappear: (() -> Void)?
    private let listView: ServoControlListView
    private let statusLabel: UILabel
    private let rangeField: UITextField
    private let scan: () -> Void
    private let torque: ((Bool) -> Void)?

    init(listView: ServoControlListView, statusLabel: UILabel, rangeField: UITextField, torque: ((Bool) -> Void)? = nil, scan: @escaping () -> Void) {
        self.listView = listView
        self.statusLabel = statusLabel
        self.rangeField = rangeField
        self.torque = torque
        self.scan = scan
        super.init(nibName: nil, bundle: nil)
        title = "Servos"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Reads "1-20", "1–20", "1 20" or a single ID, and tidies the field to match.
    static func range(in field: UITextField) -> (UInt8, UInt8) {
        let numbers = (field.text ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { UInt8($0) }
        let from = numbers.first ?? 1
        let to = max(numbers.count > 1 ? numbers[1] : from, from)
        field.text = from == to ? "\(from)" : "\(from)-\(to)"
        return (from, to)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onDisappear?()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        rangeField.placeholder = "IDs, e.g. 1–20"
        if rangeField.text?.isEmpty ?? true { rangeField.text = "1-20" }
        rangeField.keyboardType = .numbersAndPunctuation
        rangeField.returnKeyType = .search
        rangeField.clearButtonMode = .whileEditing
        rangeField.font = .systemFont(ofSize: 17)
        rangeField.textColor = .label
        rangeField.backgroundColor = .clear
        rangeField.textAlignment = .natural
        rangeField.accessibilityLabel = "Servo IDs to scan"
        rangeField.addAction(UIAction { [weak self] _ in self?.scan() }, for: .editingDidEndOnExit)
        var scanConfiguration = UIButton.Configuration.borderedProminent()
        scanConfiguration.title = "Scan"
        scanConfiguration.image = UIImage(systemName: "magnifyingglass")
        scanConfiguration.imagePadding = 6
        scanConfiguration.cornerStyle = .capsule
        let scanButton = UIButton(configuration: scanConfiguration, primaryAction: UIAction { [weak self] _ in self?.scan() })
        scanButton.setContentHuggingPriority(.required, for: .horizontal)
        rangeField.removeFromSuperview()
        let row = UIStackView(arrangedSubviews: [rangeField, scanButton])
        row.spacing = 12
        row.alignment = .center
        var arranged: [UIView] = [card(row, leading: 20)]
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .natural
        statusLabel.removeFromSuperview()
        let status = UIStackView(arrangedSubviews: [statusLabel])
        status.isLayoutMarginsRelativeArrangement = true
        status.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)
        arranged.append(status)
        if let torque {
            func button(_ title: String, _ symbol: String, _ on: Bool) -> UIButton {
                var configuration = UIButton.Configuration.gray()
                configuration.title = title
                configuration.image = UIImage(systemName: symbol)
                configuration.imagePadding = 6
                configuration.cornerStyle = .capsule
                configuration.baseForegroundColor = on ? .systemGreen : .systemRed
                return UIButton(configuration: configuration, primaryAction: UIAction { _ in torque(on) })
            }
            let torqueRow = UIStackView(arrangedSubviews: [button("Torque On", "bolt.fill", true), button("Torque Off", "bolt.slash", false)])
            torqueRow.spacing = 10
            torqueRow.distribution = .fillEqually
            arranged.append(card(torqueRow, leading: 8))
        }
        listView.removeFromSuperview()
        arranged.append(listView)
        let stack = UIStackView(arrangedSubviews: arranged)
        stack.axis = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(16, after: status)
        if arranged.count > 3 { stack.setCustomSpacing(20, after: arranged[2]) }
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16)
        ])
    }

    private func card(_ content: UIView, leading: CGFloat) -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 26
        card.layer.cornerCurve = .continuous
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: leading),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            card.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        ])
        return card
    }
}

// MARK: - Communication log

/// Messages to and from the robot, newest first.
final class CommsLogController: UITableViewController {
    private var showsTelemetry = false
    private var entries: [RemoteCommsLog.Entry] = []
    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    init() { super.init(style: .insetGrouped) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Communication Log"
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "entry")
        tableView.allowsSelection = false
        updateMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .remoteCommsLogChanged, object: nil)
        reload()
    }

    private func updateMenu() {
        let menu = UIMenu(children: [
            UIAction(title: "Show Telemetry", image: UIImage(systemName: "waveform.path.ecg"), state: showsTelemetry ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.showsTelemetry.toggle()
                self.updateMenu()
                self.reload()
            },
            UIAction(title: "Clear Log", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in RemoteCommsLog.shared.clear() }
        ])
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: menu)
        navigationItem.rightBarButtonItem?.accessibilityLabel = "Log Options"
    }

    @objc private func reload() {
        entries = RemoteCommsLog.shared.entries.filter { showsTelemetry || !$0.telemetry }
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if entries.isEmpty { return showsTelemetry ? "Nothing sent or received yet." : "No commands yet. Show Telemetry to include the robot's status stream." }
        return "Keeps the latest 1,000 messages since the app opened. ↑ sent, ↓ received."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let entry = entries[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        let arrow = entry.type == "connection" ? "•" : (entry.outgoing ? "↑" : "↓")
        content.text = "\(arrow) \(entry.type)"
        content.textProperties.font = .monospacedSystemFont(ofSize: 14, weight: .semibold)
        content.textProperties.color = entry.type == "connection" ? .systemYellow : (entry.outgoing ? .systemBlue : .systemGreen)
        content.secondaryText = Self.time.string(from: entry.date) + (entry.summary.isEmpty ? "" : "  " + entry.summary)
        content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        return cell
    }
}
