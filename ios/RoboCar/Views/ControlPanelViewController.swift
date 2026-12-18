//
//  ControlPanelViewController.swift
//  RoboCar
//
//  Created by Sammy Yousif on 2/6/26.
//

import UIKit

/// Brain settings, laid out like the Settings app: the paired controller, the ESP32 board, servos, manual drive and diagnostics.
class ControlPanelViewController: PanelViewController {
    var onResetMap: (() -> Void)?
    var onPairDevices: (() -> Void)?

    private let navigation = UINavigationController()
    private let ble = ESP32BLEManager.shared
    private let keyboardDriveState = KeyboardDriveState()

    private let servoListView = ServoControlListView()
    private let servoStatusLabel = UILabel()
    private let servoRangeField = UITextField()
    private var scannedServoIDs: [UInt8] = []
    private static let servosPageTag = 4412

    private let ssidField = UITextField()
    private let passwordField = UITextField()
    private var wifiStatus: (text: String, error: Bool)?
    private var wifiSending = false

    private let serverURLField = UITextField()
    private var telemetryConnected = false

    private let joystickView = JoystickView()
    private let motorLabel = UILabel()

    private static let cachedBatteryPercentKey = "cachedBatteryPercent"
    private static let cachedBatteryVoltageKey = "cachedBatteryVoltage"

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(dismissPanelTapped)),
            UIKeyCommand(input: "w", modifierFlags: .command, action: #selector(dismissPanelTapped))
        ]
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .systemGroupedBackground
        setupFields()
        setupServos()
        setupDrive()

        let root = SettingsListController(style: .insetGrouped) { [weak self] in self?.rootSections() ?? [] }
        root.title = "Settings"
        root.navigationItem.largeTitleDisplayMode = .always
        root.navigationItem.leftBarButtonItem = roleMenuItem(current: .robot)
        #if !targetEnvironment(macCatalyst)
        root.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismissPanelTapped() })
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

        ble.onStateChanged = { [weak self] state in
            DispatchQueue.main.async { self?.connectionChanged(state) }
        }
        ble.onBatteryUpdated = { [weak self] pct, volts in
            DispatchQueue.main.async {
                if pct > 0 || volts > 0 {
                    UserDefaults.standard.set(Int(pct), forKey: Self.cachedBatteryPercentKey)
                    UserDefaults.standard.set(volts, forKey: Self.cachedBatteryVoltageKey)
                }
                self?.reloadPages()
            }
        }
        ble.onWifiWriteResult = { [weak self] success in
            DispatchQueue.main.async {
                self?.wifiSending = false
                self?.wifiStatus = success ? ("Saved. The board joins this network next time it starts.", false) : ("Could not save the network.", true)
                self?.reloadPages()
            }
        }
        TelemetryService.shared.onConnectionStatusChanged = { [weak self] connected, _ in
            self?.telemetryConnected = connected
            self?.reloadPages()
        }
        for name in [Notification.Name.remotePeersChanged, .remoteConnectionHistoryChanged, .remoteCommsLogChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(reloadPages), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(appDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        connectionChanged(ble.connectionState)
    }

    @objc private func appDidEnterBackground() {
        servoListView.stopAllJogs()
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
        #if !targetEnvironment(macCatalyst)
        servoListView.stopAllJogs()
        #endif
    }

    override func panelVisibilityChanged(_ visible: Bool) {
        super.panelVisibilityChanged(visible)
        updateServoScreenActive(visible: visible)
    }

    override func panelResignedKey() {
        super.panelResignedKey()
        stopKeyboardDriveIfNeeded()
        servoListView.stopAllJogs()
        ble.stopAll()
    }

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

    @objc private func dismissPanelTapped() {
        PanelPresentation.close(self)
    }

    @objc private func reloadPages() {
        guard isViewLoaded else { return }
        for page in navigation.viewControllers.compactMap({ $0 as? SettingsListController }) { page.reload() }
    }

    private func push(_ page: UIViewController) {
        page.navigationItem.largeTitleDisplayMode = .never
        navigation.pushViewController(page, animated: true)
    }

    private func listPage(_ title: String, _ source: @escaping (ControlPanelViewController) -> [SettingsSection]) -> SettingsListController {
        let page = SettingsListController(style: .insetGrouped) { [weak self] in self.map(source) ?? [] }
        page.title = title
        return page
    }

    // MARK: - Root

    private var bleConnected: Bool { ble.connectionState == .connected }

    private var battery: (percent: Int, volts: Double)? {
        let percent = bleConnected && ble.batteryPercentage > 0 ? Int(ble.batteryPercentage) : UserDefaults.standard.integer(forKey: Self.cachedBatteryPercentKey)
        let volts = bleConnected && ble.batteryVoltage > 0 ? ble.batteryVoltage : UserDefaults.standard.double(forKey: Self.cachedBatteryVoltageKey)
        return percent > 0 ? (percent, volts) : nil
    }

    private func rootSections() -> [SettingsSection] {
        let peer = RemoteControlIrohSession.shared.connectedPeer
        let controllers = RemoteControlIrohSession.shared.store?.peers.filter { $0.role == .controller } ?? []
        let controller = SettingsRow(title: peer?.name ?? "No Controller Connected",
                                     subtitle: peer == nil ? Self.waitingText(RemoteControlIrohSession.shared.status) : "Connected",
                                     icon: "dot.radiowaves.left.and.right", color: peer == nil ? .systemGray : .systemGreen) { [weak self] in self?.showDevices() }
        let devices = SettingsRow(title: "Paired Devices", detail: controllers.isEmpty ? "None" : "\(controllers.count)",
                                  icon: "antenna.radiowaves.left.and.right", color: .systemBlue) { [weak self] in self?.showDevices() }
        let board = SettingsRow(title: "ESP32 Board", detail: bleConnected ? (ble.peripheralName ?? "Connected") : ble.connectionState.displayText,
                                icon: "cpu", color: bleConnected ? .systemGreen : .systemGray) { [weak self] in self?.showBoard() }
        let batteryRow = SettingsRow(title: "Battery", detail: battery.map { "\($0.percent)%" } ?? "—",
                                     icon: Self.batterySymbol(battery?.percent), color: Self.batteryColor(battery?.percent)) { [weak self] in self?.showBoard() }
        let servos = SettingsRow(title: "Servos", detail: scannedServoIDs.isEmpty ? nil : "\(scannedServoIDs.count)",
                                 icon: "slider.horizontal.3", color: .systemOrange) { [weak self] in self?.showServos() }
        let drive = SettingsRow(title: "Manual Drive", icon: "gamecontroller.fill", color: .systemPink) { [weak self] in self?.showDrive() }
        let model = SettingsRow(title: "3D Model", icon: "cube.fill", color: .systemTeal) { [weak self] in self?.showModel() }
        let telemetry = SettingsRow(title: "Telemetry Server", detail: telemetryConnected ? "Connected" : (TelemetryService.shared.isRunning ? "Connecting" : "Off"),
                                    icon: "server.rack", color: .systemPurple) { [weak self] in self?.showTelemetry() }
        let log = SettingsRow(title: "Communication Log", detail: "\(RemoteCommsLog.shared.entries.count)",
                              icon: "list.bullet.rectangle.portrait", color: .systemGray) { [weak self] in
            self?.push(CommsLogController())
        }
        let reset = SettingsRow(title: "Reset Map", destructive: true) { [weak self] in self?.confirmResetMap() }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return [
            SettingsSection(rows: [controller]),
            SettingsSection(header: "Controllers", rows: [devices]),
            SettingsSection(header: "Robot", rows: [board, batteryRow, servos, drive, model]),
            SettingsSection(header: "Network", rows: [telemetry]),
            SettingsSection(header: "Diagnostics", rows: [log]),
            SettingsSection(rows: [reset], footer: "Reset Map clears the grid and the starting position.\n\nTinyBot \(version) (\(build))")
        ]
    }

    /// The session's status, unless it only repeats the row's title.
    private static func waitingText(_ status: String) -> String {
        status.lowercased().hasPrefix("no controller") || status.isEmpty ? "Waiting for a paired controller" : status
    }

    private static func batterySymbol(_ percent: Int?) -> String {
        guard let percent else { return "battery.0percent" }
        return percent > 85 ? "battery.100percent" : percent > 60 ? "battery.75percent" : percent > 35 ? "battery.50percent" : percent > 10 ? "battery.25percent" : "battery.0percent"
    }

    private static func batteryColor(_ percent: Int?) -> UIColor {
        guard let percent else { return .systemGray }
        return percent > 50 ? .systemGreen : percent > 20 ? .systemYellow : .systemRed
    }

    private func confirmResetMap() {
        let alert = UIAlertController(title: "Reset Map", message: "This clears the grid and resets the starting position.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Reset", style: .destructive) { [weak self] _ in self?.onResetMap?() })
        present(alert, animated: true)
    }

    // MARK: - Paired devices

    private func showDevices() {
        push(listPage("Paired Devices") { panel in
            pairedDeviceSections(role: .controller, connectedID: RemoteControlIrohSession.shared.connectedPeer?.id, connect: nil,
                                 disconnect: { RemoteControlIrohSession.shared.disconnect(byUser: true) }) { [weak panel] in panel?.onPairDevices?() }
        })
    }

    // MARK: - ESP32 board

    private func showBoard() {
        push(listPage("ESP32 Board") { $0.boardSections() })
    }

    private func boardSections() -> [SettingsSection] {
        let state = ble.connectionState
        let status = SettingsRow(title: bleConnected ? (ble.peripheralName ?? "ESP32") : state.displayText,
                                 subtitle: bleConnected ? "Connected over Bluetooth" : "Drives the motors and servos",
                                 icon: "cpu", color: bleConnected ? .systemGreen : (state == .disconnected ? .systemGray : .systemYellow))
        let toggleTitle = switch state {
        case .disconnected: "Connect"
        case .scanning, .connecting: "Cancel"
        case .connected: "Disconnect"
        }
        let toggle = SettingsRow(title: toggleTitle, tint: state != .connected, destructive: state == .connected) { [weak self] in
            self?.ble.toggleConnection()
        }
        var sections = [SettingsSection(rows: [status, toggle])]
        #if targetEnvironment(macCatalyst)
        sections.append(SettingsSection(rows: [
            SettingsRow(title: "Firmware", icon: "memorychip", color: .systemIndigo) { [weak self] in self?.push(FirmwareUpdater.makePage()) }
        ], footer: "Update the board over USB."))
        #endif
        if let battery {
            let detail = battery.volts > 0 ? String(format: "%d%% · %.2f V", battery.percent, battery.volts) : "\(battery.percent)%"
            sections.append(SettingsSection(header: "Battery", rows: [
                SettingsRow(title: "Charge", detail: detail, icon: Self.batterySymbol(battery.percent), color: Self.batteryColor(battery.percent))
            ], footer: bleConnected ? nil : "Last reading while connected."))
        }
        ssidField.isEnabled = bleConnected
        passwordField.isEnabled = bleConnected
        let save = SettingsRow(title: wifiSending ? "Saving…" : "Save to Board", tint: true) { [weak self] in self?.sendWifi() }
        let footer = wifiStatus?.text ?? (bleConnected ? "The board joins this network the next time it starts." : "Connect the board to change its Wi-Fi network.")
        sections.append(SettingsSection(header: "Wi-Fi", rows: [
            SettingsRow(field: ssidField, icon: "wifi", color: .systemBlue),
            SettingsRow(field: passwordField, icon: "lock.fill", color: .systemGray),
            bleConnected && !wifiSending ? save : { var row = SettingsRow(title: save.title); row.disabled = true; return row }()
        ], footer: footer))
        return sections
    }

    private func setupFields() {
        for field in [ssidField, passwordField, serverURLField] {
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing
            field.font = .preferredFont(forTextStyle: .body)
            field.delegate = self
        }
        ssidField.placeholder = "Network Name"
        ssidField.returnKeyType = .next
        ssidField.textContentType = .none
        passwordField.placeholder = "Password"
        passwordField.isSecureTextEntry = true
        passwordField.returnKeyType = .send
        serverURLField.placeholder = "ws://192.168.1.100:8765"
        serverURLField.keyboardType = .URL
        serverURLField.returnKeyType = .go
        serverURLField.text = TelemetryService.shared.serverURL
    }

    private func sendWifi() {
        view.endEditing(true)
        let ssid = ssidField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !ssid.isEmpty else {
            wifiStatus = ("Enter a network name.", true)
            reloadPages()
            return
        }
        wifiSending = true
        wifiStatus = nil
        ble.setWiFiCredentials(ssid: ssid, password: passwordField.text ?? "")
        reloadPages()
    }

    // MARK: - Telemetry

    private func showTelemetry() {
        push(listPage("Telemetry Server") { $0.telemetrySections() })
    }

    private func telemetrySections() -> [SettingsSection] {
        let running = TelemetryService.shared.isRunning
        let status = telemetryConnected ? "Connected to \(TelemetryService.shared.serverURL)" : (running ? "Reconnecting…" : "Not connected")
        var rows = [SettingsRow(field: serverURLField, icon: "server.rack", color: .systemPurple),
                    SettingsRow(title: running ? "Reconnect" : "Connect", tint: true) { [weak self] in self?.connectTelemetry() }]
        if running {
            rows.append(SettingsRow(title: "Disconnect", destructive: true) { [weak self] in
                TelemetryService.shared.stop(reason: "user_stop")
                self?.telemetryConnected = false
                self?.reloadPages()
            })
        }
        return [SettingsSection(header: "Server", rows: rows, footer: status)]
    }

    private func connectTelemetry() {
        view.endEditing(true)
        let service = TelemetryService.shared
        if service.isRunning { service.stop(reason: "user_restart") }
        let url = serverURLField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !url.isEmpty else { return }
        service.serverURL = url
        service.start()
        reloadPages()
    }

    // MARK: - Servos

    private func setupServos() {
        servoListView.commander = ble
        servoListView.onStatus = { [weak self] text, isError in self?.setServoStatus(text, error: isError) }
        servoListView.presentConfirmation = { [weak self] title, message, action in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Confirm", style: .destructive) { _ in action() })
            self?.present(alert, animated: true)
        }
        setServoStatus("Scan to list servos")
        ble.onServoListUpdated = { [weak self] ids in
            DispatchQueue.main.async { self?.updateServoList(ids) }
        }
        ble.onServoStateUpdated = { [weak self] state in
            DispatchQueue.main.async { self?.servoListView.apply(state: state) }
        }
        ble.onServoPositionsUpdated = { [weak self] positions in
            DispatchQueue.main.async { self?.servoListView.apply(positions: positions) }
        }
        ble.onServoAxisStatusUpdated = { [weak self] status in
            DispatchQueue.main.async { self?.servoListView.apply(axisStatus: status) }
        }
        if bleConnected { updateServoList(ble.latestServoIDs) }
    }

    private func setServoStatus(_ text: String, error: Bool = false) {
        servoStatusLabel.text = text
        servoStatusLabel.textColor = error ? .systemRed : .secondaryLabel
    }

    private func updateServoList(_ ids: [UInt8]) {
        let unique = ids.reduce(into: [UInt8]()) { if !$0.contains($1) { $0.append($1) } }
        guard unique != scannedServoIDs else { return }
        scannedServoIDs = unique
        servoListView.setServoIDs(unique)
        servoListView.setControlsEnabled(bleConnected)
        setServoStatus(unique.isEmpty ? "No servos found" : "\(unique.count) servo\(unique.count == 1 ? "" : "s") found")
        refreshServoStates()
        reloadPages()
    }

    private func refreshServoStates(after delay: TimeInterval = 0.2) {
        for (index, id) in scannedServoIDs.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + Double(index) * 0.15) { [weak self] in
                self?.ble.refreshServoState(id: id)
            }
        }
    }

    private func showServos() {
        let page = ServoScanPageController(listView: servoListView, statusLabel: servoStatusLabel, rangeField: servoRangeField,
                                           torque: { [weak self] on in self?.setAllServoTorque(on) }) { [weak self] in self?.scanServos() }
        page.onDisappear = { [weak self] in
            DispatchQueue.main.async { self?.updateServoScreenActive() }
        }
        page.view.tag = Self.servosPageTag
        push(page)
        updateServoScreenActive()
    }

    private func updateServoScreenActive(visible: Bool = true) {
        let showing = navigation.viewControllers.contains { $0.isViewLoaded && $0.view.tag == Self.servosPageTag }
        servoListView.setScreenActive(visible && showing)
    }

    private func scanServos() {
        view.endEditing(true)
        let (from, to) = ServoScanPageController.range(in: servoRangeField)
        guard bleConnected else {
            setServoStatus("Connect the ESP32 board to scan", error: true)
            return
        }
        ble.rescanServos(from: from, to: to)
        setServoStatus(from == to ? "Looking for servo \(from)…" : "Scanning IDs \(from)–\(to)…")
    }

    private func setAllServoTorque(_ enabled: Bool) {
        guard bleConnected, !scannedServoIDs.isEmpty else {
            setServoStatus(bleConnected ? "Scan for servos first" : "Connect the ESP32 board first", error: true)
            return
        }
        scannedServoIDs.forEach { ble.setServoTorque(id: $0, enabled: enabled) }
        setServoStatus("Torque \(enabled ? "on" : "off") for \(scannedServoIDs.count) servo\(scannedServoIDs.count == 1 ? "" : "s")")
        refreshServoStates(after: 0.3)
    }

    // MARK: - Manual drive

    private func setupDrive() {
        motorLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        motorLabel.textColor = .secondaryLabel
        motorLabel.textAlignment = .center
        motorLabel.text = "L 0%   R 0%"
        joystickView.onMove = { [weak self] x, y in
            guard let self else { return }
            self.showPowers(self.ble.drive(x: x, y: y))
        }
        joystickView.onRelease = { [weak self] in
            self?.ble.stopAll()
            self?.showPowers(nil)
        }
        joystickView.onTouchStateChanged = { [weak self] touching in
            self?.isModalInPresentation = touching
            self?.setSheetGesturesEnabled(!touching)
        }
    }

    private func showPowers(_ powers: (left: Float, right: Float)?) {
        motorLabel.text = powers.map { String(format: "L %d%%   R %d%%", Int($0.left * 100), Int($0.right * 100)) } ?? "L 0%   R 0%"
    }

    private func showDrive() {
        let page = UIViewController()
        page.title = "Manual Drive"
        page.view.backgroundColor = .systemGroupedBackground
        let note = UILabel()
        note.font = .preferredFont(forTextStyle: .footnote)
        note.textColor = .secondaryLabel
        note.textAlignment = .center
        note.numberOfLines = 0
        note.text = bleConnected ? "Drag to drive. Arrow keys or WASD also work with a keyboard." : "Connect the ESP32 board to drive."
        joystickView.removeFromSuperview()
        joystickView.isUserInteractionEnabled = bleConnected
        joystickView.alpha = bleConnected ? 1 : 0.4
        let stack = UIStackView(arrangedSubviews: [joystickView, motorLabel, note])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        page.view.addSubview(stack)
        NSLayoutConstraint.activate([
            joystickView.widthAnchor.constraint(equalToConstant: 220),
            joystickView.heightAnchor.constraint(equalToConstant: 220),
            stack.centerXAnchor.constraint(equalTo: page.view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: page.view.safeAreaLayoutGuide.centerYAnchor),
            note.widthAnchor.constraint(lessThanOrEqualTo: page.view.widthAnchor, constant: -48)
        ])
        push(page)
    }

    private func handleKeyboardDrive(_ vector: KeyboardDriveVector?) -> Bool {
        guard let vector else { return false }
        if vector.isActive { showPowers(ble.drive(x: vector.x, y: vector.y)) } else { ble.stopAll(); showPowers(nil) }
        return true
    }

    private func stopKeyboardDriveIfNeeded() {
        _ = handleKeyboardDrive(keyboardDriveState.reset())
    }

    /// Stops the sheet from being dragged away while the joystick is held.
    private func setSheetGesturesEnabled(_ enabled: Bool) {
        var current = view.superview
        while let view = current {
            for gesture in view.gestureRecognizers ?? [] where gesture is UIPanGestureRecognizer { gesture.isEnabled = enabled }
            current = view.superview
        }
    }

    // MARK: - 3D model

    private func showModel() {
        servoListView.setScreenActive(false)
        let editor = RobotModelViewController(motors: .local())
        PanelPresentation.preparePush(editor)
        present(editor, animated: true)
    }

    // MARK: - Connection

    private func connectionChanged(_ state: ESP32ConnectionState) {
        let connected = state == .connected
        joystickView.isUserInteractionEnabled = connected
        joystickView.alpha = connected ? 1 : 0.4
        if !connected {
            scannedServoIDs.removeAll()
            servoListView.stopAllJogs()
            servoListView.setServoIDs([])
            if state == .disconnected { wifiSending = false }
        }
        servoListView.setControlsEnabled(connected)
        reloadPages()
    }
}

// MARK: - UITextFieldDelegate
extension ControlPanelViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === ssidField {
            passwordField.becomeFirstResponder()
        } else if textField === passwordField {
            sendWifi()
        } else if textField === serverURLField {
            connectTelemetry()
        }
        return true
    }
}
