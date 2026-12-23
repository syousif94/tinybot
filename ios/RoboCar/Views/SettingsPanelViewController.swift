//
//  SettingsPanelViewController.swift
//  RoboCar
//

import UIKit

/// The Settings pages of one mode.
protocol ModeSettings: PanelViewController {
    var navigation: UINavigationController { get }
}

/// The open Settings panel. It outlives a change of mode: the pages are exchanged inside it, and the ESP32 Board page stays where it is.
final class SettingsPanelViewController: PanelViewController {
    /// The panel on screen or, on Mac, the one its window reopens.
    private(set) static weak var current: SettingsPanelViewController?
    private(set) var content: ModeSettings

    /// The pages inside handle the keyboard.
    override var canBecomeFirstResponder: Bool { false }
    override var keyCommands: [UIKeyCommand]? { nil }

    init(content: ModeSettings) {
        self.content = content
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 620, height: 760)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func open(_ content: @autoclosure () -> ModeSettings, from owner: UIViewController) {
        #if targetEnvironment(macCatalyst)
        guard let scene = owner.view.window?.windowScene else { return }
        PanelWindows.shared.open(.settings, from: scene) {
            let panel = SettingsPanelViewController(content: content())
            current = panel
            return panel
        }
        #else
        let panel = SettingsPanelViewController(content: content())
        current = panel
        panel.modalPresentationStyle = .pageSheet
        PanelPresentation.prepare(panel)
        owner.present(panel, animated: true)
        #endif
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .systemGroupedBackground
        embed(content)
    }

    private func embed(_ content: ModeSettings) {
        addChild(content)
        content.view.frame = view.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(content.view)
        content.didMove(toParent: self)
    }

    /// Exchanges the pages for those of the new mode.
    func show(_ next: ModeSettings) {
        let old = content
        content = next
        isModalInPresentation = false
        guard isViewLoaded else { return }
        // Pairing sheets and alerts belong to the old mode. The model editor moves to the new one.
        if let presented = presentedViewController, !(presented is RobotModelViewController) { presented.dismiss(animated: true) }
        next.loadViewIfNeeded()
        let board = old.navigation.viewControllers.first { $0 is ESP32BoardViewController }
        if let board, let oldRoot = old.navigation.viewControllers.first, let root = next.navigation.viewControllers.first {
            old.navigation.setViewControllers([oldRoot], animated: false)
            next.navigation.setViewControllers([root, board], animated: false)
        }
        let swap = {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
            self.embed(next)
        }
        // The board page looks the same before and after, so only other pages need a fade.
        if board != nil || view.window == nil { UIView.performWithoutAnimation(swap) }
        else { UIView.transition(with: view, duration: 0.3, options: .transitionCrossDissolve, animations: swap) }
    }

    override func panelVisibilityChanged(_ visible: Bool) {
        super.panelVisibilityChanged(visible)
        content.panelVisibilityChanged(visible)
    }

    override func panelResignedKey() {
        super.panelResignedKey()
        content.panelResignedKey()
    }
}
