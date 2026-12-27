//
//  ModeViewController.swift
//  RoboCar
//

import UIKit

/// The screen of one mode, kept inside `ModeViewController`.
protocol DeviceModeScreen: UIViewController {
    func makeSettings() -> ModeSettings
    /// The motors the 3D model editor reads and moves in this mode.
    func attach(_ editor: RobotModelViewController)
    /// Lets go of the camera, the connection and the motors before the other mode takes over.
    func leaveMode()
}

/// The app's root. The device is a controller, except while the robot's ESP32 board is connected to it over Bluetooth, when it is the brain.
/// An iPhone or iPad with LiDAR also starts as the brain, unless it last controlled another robot.
/// The menu at the top of Settings changes the mode by hand, and the choice is kept for the next launch.
/// Modes change by a crossfade underneath whatever is open; Settings and the 3D model editor carry over.
final class ModeViewController: UIViewController {
    enum Mode { case controller, brain }

    private(set) static weak var current: ModeViewController?

    /// A device that can map is most likely the one on the robot.
    static var startsAsBrain: Bool {
        #if targetEnvironment(macCatalyst)
        return false
        #else
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--mode-checks") { return false }
        #endif
        return LiveCameraView.isSupported && LastConnection.current != .brain
        #endif
    }

    private(set) var mode = Mode.controller
    /// The board has been connected in this spell as the brain. Until then the brain stays, whatever the search for a board does.
    private var hadBoard = false
    /// The brain with no board yet.
    var isBrainWithoutBoard: Bool { mode == .brain && !hadBoard }
    /// Kept for the app's lifetime, so chats and the map are still there after a spell as the brain.
    private let controller = RemoteControlViewController()
    private var brain: LiDARViewController?
    /// Made while the board connects, so that switching to it doesn't stall.
    private var preparedBrain: LiDARViewController?
    private let ble = ESP32BLEManager.shared
    private var lossTimer: Timer?
    /// A dropped link keeps the brain, with its map, for this long while Bluetooth reconnects.
    static var lossGrace: TimeInterval = 15

    private var screen: DeviceModeScreen { mode == .brain ? brain ?? controller : controller }

    override var childForStatusBarHidden: UIViewController? { screen }
    override var childForHomeIndicatorAutoHidden: UIViewController? { screen }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        Self.current = self
        if Self.startsAsBrain {
            let brain = LiDARViewController()
            self.brain = brain
            mode = .brain
            embed(brain)
            brain.didMove(toParent: self)
        } else {
            embed(controller)
            controller.didMove(toParent: self)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(boardChanged), name: .esp32ConnectionChanged, object: nil)
    }

    private func embed(_ screen: UIViewController) {
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(screen.view)
    }

    // MARK: - Following the board

    @objc private func boardChanged() {
        // Bluetooth is in the middle of its own change here, so act on where it settles.
        DispatchQueue.main.async { [weak self] in self?.followBoard() }
    }

    private func followBoard() {
        switch ble.connectionState {
        case .connected:
            stopLossTimer()
            hadBoard = true
            change(to: .brain)
        case .disconnected:
            stopLossTimer()
            preparedBrain = nil
            // A search that found no board leaves the starting brain as it is.
            if mode == .brain, !hadBoard { return }
            change(to: .controller)
        case .reconnecting:
            if mode == .brain, hadBoard, lossTimer == nil { startLossTimer() }
        case .connecting:
            if mode == .controller, preparedBrain == nil { preparedBrain = LiDARViewController() }
        case .scanning:
            break
        }
    }

    private func startLossTimer() {
        stopLossTimer()
        lossTimer = Timer.scheduledTimer(withTimeInterval: Self.lossGrace, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lossTimer = nil
                if self.ble.connectionState != .connected { self.change(to: .controller) }
            }
        }
    }

    private func stopLossTimer() {
        lossTimer?.invalidate()
        lossTimer = nil
    }

    // MARK: - Changing mode

    /// Makes this device what the user chose in Settings' menu. A controller lets go of the board and stops looking for it;
    /// a brain looks for the board it remembers. The choice is what the app starts as next time.
    func choose(_ next: Mode) {
        guard next != mode else { return }
        stopLossTimer()
        switch next {
        case .controller:
            LastConnection.current = .brain
            if ble.connectionState == .connected { ble.disconnect() } else { ble.cancelReconnect(); ble.stopScanning() }
            preparedBrain = nil
            change(to: .controller)
        case .brain:
            LastConnection.current = .board
            hadBoard = ble.connectionState == .connected
            change(to: .brain)
            ble.autoConnect()
        }
    }

    private func change(to next: Mode) {
        guard next != mode else { return }
        if next == .controller { hadBoard = false }
        let old = screen
        old.leaveMode()
        TelemetryService.shared.stop(reason: "mode_switch")
        #if targetEnvironment(macCatalyst)
        if let session = view.window?.windowScene?.session {
            PanelWindows.shared.closeAll(ownerID: session.persistentIdentifier, keeping: [.settings, .model, .library])
        }
        #endif
        mode = next
        brain = next == .brain ? preparedBrain ?? LiDARViewController() : nil
        preparedBrain = nil
        let new = screen
        if let alert = presentedViewController as? UIAlertController { alert.dismiss(animated: true) }
        embed(new)
        if next == .controller { controller.enterMode() }
        SettingsPanelViewController.current?.show(new.makeSettings())
        if let editor = RobotModelViewController.current { new.attach(editor) }

        old.willMove(toParent: nil)
        new.view.alpha = 0
        UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut, .allowUserInteraction], animations: {
            new.view.alpha = 1
            self.setNeedsStatusBarAppearanceUpdate()
            self.setNeedsUpdateOfHomeIndicatorAutoHidden()
        }, completion: { _ in
            new.didMove(toParent: self)
            // The board may have changed again during the fade.
            guard old !== self.screen else { return }
            old.view.removeFromSuperview()
            old.removeFromParent()
        })
        UIAccessibility.post(notification: .announcement, argument: next == .brain ? "Board connected. This device is the robot's brain." : "This device is a controller.")
    }

    // MARK: - Scene events

    func sceneBecameActive() {
        if mode == .controller { controller.resumeRemoteConnection() }
    }

    func sceneWillEnterForeground() {
        switch mode {
        case .controller:
            // Pick up the user's board again, unless this device is already driving another robot.
            if !RemoteControlIrohSession.shared.isConnected { ble.autoConnect() }
        case .brain:
            if lossTimer != nil { startLossTimer() }
            // The starting brain picks up the user's board.
            if !hadBoard { ble.autoConnect() }
            VoiceAssistantManager.shared.resumeIfEnabled()
            RemoteControlHostService.shared.start()
        }
    }

    func sceneEnteredBackground() {
        TelemetryService.shared.stop(reason: "background")
        RemoteControlIrohSession.shared.stop()
        if mode == .brain { RemoteControlHostService.shared.stop() }
    }
}

#if DEBUG
extension ModeViewController {
    /// Drives the modes with a simulated board: connecting from Settings, a short drop, a long drop and disconnecting.
    func runModeChecks() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ModeChecks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func capture(_ name: String) throws {
            guard let window = view.window else { preconditionFailure("No window") }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            try image.pngData()?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        func settle(_ seconds: Double = 1) async { try? await Task.sleep(for: .seconds(seconds)) }
        Self.lossGrace = 2
        await settle()
        precondition(mode == .controller && children == [controller])
        try capture("1-controller")

        SettingsPanelViewController.open(controller.makeSettings(), from: controller)
        await settle()
        guard let panel = SettingsPanelViewController.current else { preconditionFailure("Settings did not open") }
        try capture("2-controller-settings")
        let board = ESP32BoardViewController()
        panel.content.navigation.pushViewController(board, animated: false)
        await settle()
        try capture("3-board-page")

        ble.simulate(.scanning)
        ble.simulate(.connecting)
        await settle(0.3)
        precondition(mode == .controller)
        precondition(preparedBrain != nil)
        ble.simulate(.connected)
        await settle(2)
        precondition(mode == .brain && children.count == 1 && children.first === brain)
        precondition(SettingsPanelViewController.current === panel && panel.view.window != nil, "Settings stays open")
        precondition(panel.content is ControlPanelViewController && panel.content.navigation.topViewController === board, "The board page stays on screen")
        precondition(RemoteControlIrohSession.shared.role == .robot)
        try capture("4-brain-board-page")
        panel.content.navigation.popToRootViewController(animated: false)
        await settle(0.5)
        try capture("5-brain-settings")
        PanelPresentation.close(panel)
        await settle()
        try capture("6-brain")

        weak var first = brain
        ble.simulate(.reconnecting)
        await settle()
        precondition(mode == .brain, "A short drop keeps the brain")
        ble.simulate(.connected)
        await settle(3)
        precondition(mode == .brain && brain === first, "Reconnecting keeps the same brain and map")

        let editor = RobotModelViewController(motors: .local())
        present(editor, animated: false)
        await settle()
        ble.simulate(.reconnecting)
        await settle(3.5)
        precondition(mode == .controller && children == [controller] && brain == nil, "A long drop goes back to the same controller")
        precondition(editor.view.window != nil, "The model editor stays open")
        precondition(RemoteControlIrohSession.shared.role == .controller)
        editor.dismiss(animated: false)
        await settle(1.5)
        precondition(controller.showsPairingCode, "Pairing starts once the editor closes")
        try capture("7-controller-again")

        // Flips faster than the fade.
        ble.simulate(.connected)
        await settle(0.1)
        ble.simulate(.disconnected)
        await settle(0.1)
        ble.simulate(.connected)
        await settle(2)
        precondition(mode == .brain && children.count == 1 && children.first === brain && brain?.view.superview === view)
        ble.simulate(.disconnected)
        await settle()
        precondition(mode == .controller && children == [controller] && controller.view.superview === view && controller.view.alpha == 1)
        await settle()
        precondition(first == nil, "A brain that was left is released")

        // The menu at the top of Settings.
        let last = LastConnection.current
        SettingsPanelViewController.open(controller.makeSettings(), from: controller)
        await settle()
        guard let menuPanel = SettingsPanelViewController.current else { preconditionFailure("Settings did not open") }
        precondition(menuPanel.content.navigation.viewControllers.first?.navigationItem.leftBarButtonItem != nil, "Settings has the mode menu")
        try capture("8-controller-settings-menu")
        choose(.brain)
        await settle(2)
        precondition(mode == .brain && isBrainWithoutBoard && LastConnection.current == .board, "Brain chosen without a board")
        precondition(menuPanel.content is ControlPanelViewController && menuPanel.view.window != nil, "Settings follows the chosen mode")
        precondition(menuPanel.content.navigation.viewControllers.first?.navigationItem.leftBarButtonItem != nil, "The brain's Settings has the mode menu")
        try capture("9-brain-settings-menu")
        choose(.controller)
        await settle(2)
        precondition(mode == .controller && children == [controller] && LastConnection.current == .brain, "Controller chosen again")
        precondition(menuPanel.content is RemoteControlSettingsViewController)
        PanelPresentation.close(menuPanel)
        LastConnection.current = last
        await settle()
        do { try await RemoteControlIrohSession.runBoardChecks() }
        catch RemotePairingError.storage(let status) { print("SKIP: pairing checks need Keychain access (\(status))") }
        print("MODE_CHECKS_COMPLETE \(folder.path)")
    }
}
#endif
