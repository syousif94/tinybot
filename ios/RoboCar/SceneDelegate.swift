//
//  SceneDelegate.swift
//  RoboCar
//
//  Created by Sammy Yousif on 1/3/26.
//

import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?
    private var currentRole: RoboCarAppRole?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = (scene as? UIWindowScene) else { return }
        
        #if targetEnvironment(macCatalyst)
        if let titlebar = windowScene.titlebar {
            titlebar.titleVisibility = .hidden
            titlebar.toolbar = nil
            titlebar.separatorStyle = .none
        }
        #endif
        
        window = UIWindow(windowScene: windowScene)
        NotificationCenter.default.addObserver(self, selector: #selector(handleAppRoleSwitchRequested(_:)), name: .appRoleSwitchRequested, object: nil)
        installInitialRootViewController()
        window?.makeKeyAndVisible()
        importRobotDocuments(connectionOptions.urlContexts)
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        importRobotDocuments(URLContexts)
    }

    private func importRobotDocuments(_ contexts: Set<UIOpenURLContext>) {
        for context in contexts where RobotModelArchive.isDocument(context.url) {
            do {
                let revision = try RobotModelArchive.importFile(context.url, library: RobotModelStorage.library)
                UserDefaults.standard.set(revision.document.assetHash, forKey: "RobotModel.lastAsset")
                UserDefaults.standard.set(revision.id, forKey: "RobotModel.lastRevision")
                let alert = UIAlertController(title: "Model Imported", message: "\(revision.name) is available in the model library.", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                window?.rootViewController?.present(alert, animated: true)
            } catch {
                let alert = UIAlertController(title: "Import Failed", message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                window?.rootViewController?.present(alert, animated: true)
            }
        }
    }

    private func installInitialRootViewController() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--model-sync-checks") {
            window?.rootViewController = UIViewController()
            Task {
                do { try await RobotModelSyncService.runChecks(); exit(0) }
                catch { print("FAIL: model sync checks: \(error)"); exit(1) }
            }
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--controller-checks") {
            window?.rootViewController = RemoteControlViewController()
            return
        }
        #if targetEnvironment(macCatalyst)
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--mac-panel-checks"), arguments.indices.contains(index + 1), let scene = window?.windowScene {
            window?.rootViewController = UIViewController()
            Task {
                do { try await RobotModelViewController.runMacPanelChecks(document: URL(fileURLWithPath: arguments[index + 1]), from: scene); exit(0) }
                catch { print("FAIL: Mac panel checks: \(error)"); exit(1) }
            }
            return
        }
        #endif
        if ProcessInfo.processInfo.arguments.contains("--robot-rig-checks") {
            window?.rootViewController = RobotModelViewController.makeRuntimeChecks()
            return
        }
        #endif
        if let rawRole = UserDefaults.standard.string(forKey: RoboCarAppRole.userDefaultsKey),
           let role = RoboCarAppRole(rawValue: rawRole) {
            setRoot(for: role)
            return
        }

        let selection = RoleSelectionViewController()
        selection.onRoleSelected = { [weak self] role in
            UserDefaults.standard.set(role.rawValue, forKey: RoboCarAppRole.userDefaultsKey)
            self?.setRoot(for: role)
        }
        window?.rootViewController = selection
    }

    private func setRoot(for role: RoboCarAppRole) {
        #if targetEnvironment(macCatalyst)
        if let session = window?.windowScene?.session {
            PanelWindows.shared.closeAll(ownerID: session.persistentIdentifier)
        }
        #endif
        if currentRole == .robot || role == .controller {
            RemoteControlHostService.shared.stop()
        }
        RemoteControlIrohSession.shared.stop()
        TelemetryService.shared.stop(reason: "mode_switch")
        currentRole = role
        switch role {
        case .robot:
            window?.rootViewController = LiDARViewController()
        case .controller:
            window?.rootViewController = RemoteControlViewController()
        }
    }

    @objc private func handleAppRoleSwitchRequested(_ notification: Notification) {
        guard let rawRole = notification.userInfo?["role"] as? String,
              let role = RoboCarAppRole(rawValue: rawRole) else { return }
        UserDefaults.standard.set(role.rawValue, forKey: RoboCarAppRole.userDefaultsKey)
        setRoot(for: role)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        #if targetEnvironment(macCatalyst)
        PanelWindows.shared.closeAll(ownerID: scene.session.persistentIdentifier)
        #endif
        // Called as the scene is being released by the system.
        // This occurs shortly after the scene enters the background, or when its session is discarded.
        // Release any resources associated with this scene that can be re-created the next time the scene connects.
        // The scene may re-connect later, as its session was not necessarily discarded (see `application:didDiscardSceneSessions` instead).
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard currentRole == .controller,
              let controller = window?.rootViewController as? RemoteControlViewController else { return }
        controller.resumeRemoteConnection()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        // Called when the scene will move from an active state to an inactive state.
        // This may occur due to temporary interruptions (ex. an incoming phone call).
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        guard currentRole == .robot else { return }
        // Auto-connect BLE if not already connected
        ESP32BLEManager.shared.autoConnect()
        // Resume voice listening if permissions were previously granted
        VoiceAssistantManager.shared.startIfPermitted()
        RemoteControlHostService.shared.start()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        #if targetEnvironment(macCatalyst)
        if PanelWindows.shared.hasForegroundPanels(ownerID: scene.session.persistentIdentifier) { return }
        #endif
        // Stop telemetry when app backgrounds
        TelemetryService.shared.stop(reason: "background")
        RemoteControlIrohSession.shared.stop()
        guard currentRole == .robot else { return }
        RemoteControlHostService.shared.stop()
    }


}

