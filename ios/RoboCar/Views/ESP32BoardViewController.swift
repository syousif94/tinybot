//
//  ESP32BoardViewController.swift
//  RoboCar
//

import UIKit

/// The ESP32 Board page of Settings: the Bluetooth connection, battery and Wi-Fi.
/// Both modes show the same page, so it stays on screen while connecting or disconnecting the board switches between them.
final class ESP32BoardViewController: SettingsListController, UITextFieldDelegate {
    private let ble = ESP32BLEManager.shared
    private let ssidField = UITextField()
    private let passwordField = UITextField()
    private var wifiStatus: String?
    private var wifiSending = false

    init() {
        super.init(style: .insetGrouped) { [] }
        source = { [weak self] in self?.sections() ?? [] }
        title = "ESP32 Board"
        navigationItem.largeTitleDisplayMode = .never
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        for field in [ssidField, passwordField] {
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing
            field.font = .preferredFont(forTextStyle: .body)
            field.delegate = self
        }
        ssidField.placeholder = "Network Name"
        ssidField.returnKeyType = .next
        passwordField.placeholder = "Password"
        passwordField.isSecureTextEntry = true
        passwordField.returnKeyType = .send
        super.viewDidLoad()
        ble.onWifiWriteResult = { [weak self] success in
            self?.wifiSending = false
            self?.wifiStatus = success ? "Saved. The board joins this network next time it starts." : "Could not save the network."
            self?.reload()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(connectionChanged), name: .esp32ConnectionChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(batteryChanged), name: .esp32BatteryChanged, object: nil)
    }

    @objc private func connectionChanged() {
        if ble.connectionState != .connected { wifiSending = false }
        reload()
    }

    @objc private func batteryChanged() { reload() }

    private func sections() -> [SettingsSection] {
        let state = ble.connectionState
        let connected = state == .connected
        let subtitle = switch state {
        case .connected: "Connected over Bluetooth"
        case .reconnecting: "Waiting for \(ble.peripheralName ?? "the board") to come back"
        default: "Drives the motors and servos"
        }
        let status = SettingsRow(title: connected ? (ble.peripheralName ?? "ESP32") : state.displayText, subtitle: subtitle,
                                 icon: "cpu", color: connected ? .systemGreen : (state == .disconnected ? .systemGray : .systemYellow))
        let toggleTitle = switch state {
        case .disconnected: "Connect"
        case .scanning, .connecting, .reconnecting: "Cancel"
        case .connected: "Disconnect"
        }
        let toggle = SettingsRow(title: toggleTitle, tint: !connected, destructive: connected) { [weak self] in
            self?.ble.toggleConnection()
        }
        let waitingBrain = ModeViewController.current?.isBrainWithoutBoard == true
        let explanation = connected
            ? "This device is the robot's brain. Disconnect to use it as a controller."
            : waitingBrain
            ? "This device is the robot's brain. Connect the robot's board, or use this device as a controller for another robot."
            : "This device becomes the robot's brain while the board is connected, and a controller otherwise."
        let problem = state == .disconnected ? ble.connectProblem.map { $0 + "\n\n" } ?? "" : ""
        var rows = [status, toggle]
        if waitingBrain {
            rows.append(SettingsRow(title: "Use as Controller", tint: true) { ModeViewController.current?.choose(.controller) })
        }
        var sections = [SettingsSection(rows: rows, footer: problem + explanation)]
        #if targetEnvironment(macCatalyst)
        sections.append(SettingsSection(rows: [
            SettingsRow(title: "Firmware", icon: "memorychip", color: .systemIndigo) { [weak self] in
                self?.navigationController?.pushViewController(FirmwareUpdater.makePage(), animated: true)
            }
        ], footer: "Update the board over USB."))
        #endif
        if let battery = ble.lastBattery {
            let detail = battery.volts > 0 ? String(format: "%d%% · %.2f V", battery.percent, battery.volts) : "\(battery.percent)%"
            sections.append(SettingsSection(header: "Battery", rows: [
                SettingsRow(title: "Charge", detail: detail, icon: Self.batterySymbol(battery.percent), color: Self.batteryColor(battery.percent))
            ], footer: connected ? nil : "Last reading while connected."))
        }
        ssidField.isEnabled = connected
        passwordField.isEnabled = connected
        var save = SettingsRow(title: wifiSending ? "Saving…" : "Save to Board", tint: true) { [weak self] in self?.sendWifi() }
        if !connected || wifiSending {
            save = SettingsRow(title: save.title)
            save.disabled = true
        }
        sections.append(SettingsSection(header: "Wi-Fi", rows: [
            SettingsRow(field: ssidField, icon: "wifi", color: .systemBlue),
            SettingsRow(field: passwordField, icon: "lock.fill", color: .systemGray),
            save
        ], footer: wifiStatus ?? (connected ? "The board joins this network the next time it starts." : "Connect the board to change its Wi-Fi network.")))
        return sections
    }

    static func batterySymbol(_ percent: Int?) -> String {
        guard let percent else { return "battery.0percent" }
        return percent > 85 ? "battery.100percent" : percent > 60 ? "battery.75percent" : percent > 35 ? "battery.50percent" : percent > 10 ? "battery.25percent" : "battery.0percent"
    }

    static func batteryColor(_ percent: Int?) -> UIColor {
        guard let percent else { return .systemGray }
        return percent > 50 ? .systemGreen : percent > 20 ? .systemYellow : .systemRed
    }

    private func sendWifi() {
        view.endEditing(true)
        let ssid = ssidField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !ssid.isEmpty else {
            wifiStatus = "Enter a network name."
            reload()
            return
        }
        wifiSending = true
        wifiStatus = nil
        ble.setWiFiCredentials(ssid: ssid, password: passwordField.text ?? "")
        reload()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === ssidField { passwordField.becomeFirstResponder() } else { sendWifi() }
        return true
    }
}
