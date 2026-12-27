//
//  SceneDelegate.swift
//  RoboCar
//
//  Created by Sammy Yousif on 1/3/26.
//

import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?
    private var modes: ModeViewController?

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
        installInitialRootViewController()
        window?.makeKeyAndVisible()
        importRobotDocuments(connectionOptions.urlContexts)
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        importRobotDocuments(URLContexts)
    }

    private func importRobotDocuments(_ contexts: Set<UIOpenURLContext>) {
        // "Open TinyBot" in the sign-in email (tinybot://signin?code=…): the code goes on the clipboard.
        for context in contexts { AIProxyAccount.receiveSignInCode(context.url) }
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
        if ProcessInfo.processInfo.arguments.contains("--ai-settings-checks") {
            // The AI Model screen by itself, to look at.
            window?.overrideUserInterfaceStyle = .dark
            window?.rootViewController = AISettingsViewController.makeSheet()
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--controller-checks") {
            window?.rootViewController = RemoteControlViewController()
            return
        }
        #if targetEnvironment(macCatalyst)
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--update-page-checks"), let window {
            Task {
                do { try await MacUpdater.runPageChecks(in: window); exit(0) }
                catch { print("FAIL: update page checks: \(error)"); exit(1) }
            }
            return
        }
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
        let root = ModeViewController()
        modes = root
        window?.rootViewController = root
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--mode-checks") {
            Task {
                do { try await root.runModeChecks(); exit(0) }
                catch { print("FAIL: mode checks: \(error)"); exit(1) }
            }
        }
        #endif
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
        modes?.sceneBecameActive()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        // Called when the scene will move from an active state to an inactive state.
        // This may occur due to temporary interruptions (ex. an incoming phone call).
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        modes?.sceneWillEnterForeground()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        #if targetEnvironment(macCatalyst)
        if PanelWindows.shared.hasForegroundPanels(ownerID: scene.session.persistentIdentifier) { return }
        #endif
        modes?.sceneEnteredBackground()
    }
}
