import UIKit

class PanelViewController: UIViewController {
    var onPanelVisibilityChanged: ((Bool) -> Void)?
    var onPanelResignKey: (() -> Void)?
    #if targetEnvironment(macCatalyst)
    private var layoutRefreshPending = false
    #endif

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closePanel)),
            UIKeyCommand(input: "w", modifierFlags: .command, action: #selector(closePanel))
        ]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)), name: UIWindow.didResignKeyNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        panelVisibilityChanged(true)
        #if targetEnvironment(macCatalyst)
        scheduleLayoutRefresh()
        #endif
    }

    #if targetEnvironment(macCatalyst)
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        scheduleLayoutRefresh()
    }

    private func scheduleLayoutRefresh() {
        guard !layoutRefreshPending, viewIfLoaded?.window != nil else { return }
        layoutRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutRefreshPending = false
            guard let root = self.viewIfLoaded, root.window != nil else { return }
            self.invalidateLayout(in: root)
            root.layoutIfNeeded()
        }
    }

    private func invalidateLayout(in view: UIView) {
        guard !view.isHidden else { return }
        view.setNeedsLayout()
        for subview in view.subviews {
            invalidateLayout(in: subview)
        }
    }
    #endif

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        panelResignedKey()
        panelVisibilityChanged(false)
    }

    func panelVisibilityChanged(_ visible: Bool) {
        onPanelVisibilityChanged?(visible)
    }

    func panelResignedKey() {
        onPanelResignKey?()
    }

    @objc private func windowResignedKey(_ notification: Notification) {
        guard let window = notification.object as? UIWindow, window === viewIfLoaded?.window else { return }
        panelResignedKey()
    }

    @objc private func closePanel() {
        PanelPresentation.close(self)
    }
}

enum PanelPresentation {
    static func prepare(_ controller: UIViewController) {
        #if !targetEnvironment(macCatalyst)
        if UIDevice.current.userInterfaceIdiom == .pad {
            controller.modalPresentationStyle = .custom
            controller.transitioningDelegate = InsetPanelTransition.shared
        }
        #endif
    }

    /// Full-screen pages over their presenter. On iPhone a `HalfOpeningPage` first opens to the middle of the screen and drags up to full;
    /// anything else slides in from the trailing edge like a navigation push.
    static func preparePush(_ controller: UIViewController) {
        #if !targetEnvironment(macCatalyst)
        controller.modalPresentationStyle = .custom
        controller.transitioningDelegate = PushTransition.shared
        #endif
    }

    /// Lets a pushed page go back with a swipe from its leading edge.
    static func addEdgeSwipeBack(to controller: UIViewController) -> UIScreenEdgePanGestureRecognizer {
        let swipe = UIScreenEdgePanGestureRecognizer(target: PushTransition.shared, action: #selector(PushTransition.edgeSwiped(_:)))
        swipe.edges = controller.view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        controller.view.addGestureRecognizer(swipe)
        return swipe
    }

    static func close(_ controller: UIViewController, completion: (() -> Void)? = nil) {
        controller.view.endEditing(true)
        #if targetEnvironment(macCatalyst)
        if let scene = controller.view.window?.windowScene,
           scene.delegate is PanelSceneDelegate {
            PanelWindows.shared.close(scene)
            return
        }
        #endif
        controller.dismiss(animated: true, completion: completion)
    }
}

private final class InsetPanelTransition: NSObject, UIViewControllerTransitioningDelegate {
    static let shared = InsetPanelTransition()

    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?, source: UIViewController) -> UIPresentationController? {
        InsetPanelPresentationController(presentedViewController: presented, presenting: presenting)
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        InsetPanelAnimator(presenting: true)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        InsetPanelAnimator(presenting: false)
    }
}

private final class InsetPanelAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let presenting: Bool

    init(presenting: Bool) { self.presenting = presenting }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval { 0.2 }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        let key: UITransitionContextViewControllerKey = presenting ? .to : .from
        guard let controller = transitionContext.viewController(forKey: key) else {
            transitionContext.completeTransition(false)
            return
        }
        let panel = controller.view!
        if presenting {
            transitionContext.containerView.addSubview(panel)
            panel.frame = transitionContext.finalFrame(for: controller)
            panel.alpha = 0
        }
        UIView.animate(withDuration: transitionDuration(using: transitionContext), animations: {
            panel.alpha = self.presenting ? 1 : 0
        }, completion: { _ in
            panel.alpha = 1
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        })
    }
}

private final class InsetPanelPresentationController: UIPresentationController {
    private let dimmingView = UIControl()

    override var shouldRemovePresentersView: Bool { false }

    override var frameOfPresentedViewInContainerView: CGRect {
        guard let containerView else { return .zero }
        let available = containerView.bounds.inset(by: containerView.safeAreaInsets)
        let inset: CGFloat = available.width < 600 || available.height < 500 ? 8 : 20
        return available.insetBy(dx: inset, dy: inset)
    }

    override func presentationTransitionWillBegin() {
        guard let containerView else { return }
        dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        dimmingView.addTarget(self, action: #selector(dismissPanel), for: .touchUpInside)
        containerView.insertSubview(dimmingView, at: 0)
        presentedView?.layer.cornerRadius = 16
        presentedView?.clipsToBounds = true
        presentedView?.accessibilityViewIsModal = true
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        dimmingView.frame = containerView?.bounds ?? .zero
        presentedView?.frame = frameOfPresentedViewInContainerView
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        if completed { dimmingView.removeFromSuperview() }
    }

    @objc private func dismissPanel() {
        PanelPresentation.close(presentedViewController)
    }
}

#if targetEnvironment(macCatalyst)
@MainActor
final class PanelWindows {
    static let shared = PanelWindows()
    static let activityType = "com.robocar.utility-panel"

    enum Kind: String {
        case settings, servos, chat, model, library

        var title: String {
            switch self {
            case .settings: return "Settings"
            case .servos: return "Servos"
            case .chat: return "Chat"
            case .model: return "3D Model"
            case .library: return "Model Library"
            }
        }

        var size: CGSize {
            switch self {
            case .settings: return CGSize(width: 620, height: 760)
            case .servos: return CGSize(width: 720, height: 800)
            case .chat: return CGSize(width: 560, height: 640)
            case .model: return CGSize(width: 1100, height: 800)
            case .library: return CGSize(width: 480, height: 560)
            }
        }

        /// Transient panels are rebuilt on each open instead of reusing the last controller.
        var isTransient: Bool { self == .servos || self == .library }
    }

    private final class Entry {
        weak var owner: UIWindowScene?
        let controller: PanelViewController
        let kind: Kind
        let onClose: (() -> Void)?
        var session: UISceneSession?
        var pending = false

        init(owner: UIWindowScene, kind: Kind, controller: PanelViewController, onClose: (() -> Void)?) {
            self.owner = owner
            self.kind = kind
            self.controller = controller
            self.onClose = onClose
        }
    }

    private var entries: [String: Entry] = [:]

    func owner(of scene: UIWindowScene) -> UIWindowScene? {
        if let delegate = scene.delegate as? PanelSceneDelegate {
            return delegate.panelKey.flatMap { entries[$0]?.owner }
        }
        return scene
    }

    @discardableResult
    func focus(_ kind: Kind, from scene: UIWindowScene) -> Bool {
        guard let owner = owner(of: scene),
              let entry = entries[key(owner, kind)], entry.session != nil || entry.pending else { return false }
        activate(entry, key: key(owner, kind), from: scene)
        return true
    }

    func open(_ kind: Kind, from scene: UIWindowScene, onClose: (() -> Void)? = nil, makeController: () -> PanelViewController) {
        guard let owner = owner(of: scene) else { return }
        let panelKey = key(owner, kind)
        let entry: Entry
        if let existing = entries[panelKey] {
            entry = existing
        } else {
            entry = Entry(owner: owner, kind: kind, controller: makeController(), onClose: onClose)
            entries[panelKey] = entry
        }
        activate(entry, key: panelKey, from: scene)
    }

    private func key(_ owner: UIWindowScene, _ kind: Kind) -> String {
        "\(owner.session.persistentIdentifier):\(kind.rawValue)"
    }

    private func activate(_ entry: Entry, key: String, from scene: UIWindowScene) {
        guard !entry.pending else { return }
        entry.pending = true
        let activity = NSUserActivity(activityType: Self.activityType)
        activity.userInfo = ["panelKey": key]
        let options = UIScene.ActivationRequestOptions()
        options.requestingScene = scene
        options.collectionJoinBehavior = .disallowed
        UIApplication.shared.requestSceneSessionActivation(entry.session, userActivity: activity, options: options) { [weak self, weak scene] error in
            entry.pending = false
            if entry.session == nil, entry.kind.isTransient {
                entry.onClose?()
                self?.entries.removeValue(forKey: key)
            }
            let alert = UIAlertController(title: "Unable to Open Window", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            let root = scene?.windows.first(where: \.isKeyWindow)?.rootViewController
            (root?.presentedViewController ?? root)?.present(alert, animated: true)
        }
    }

    func connect(key: String, scene: UIWindowScene) -> PanelViewController? {
        guard let entry = entries[key], entry.owner != nil,
              entry.session == nil || entry.session?.persistentIdentifier == scene.session.persistentIdentifier else { return nil }
        entry.session = scene.session
        entry.pending = false
        scene.title = entry.kind.title
        scene.titlebar?.titleVisibility = entry.kind == .model ? .hidden : .visible
        if entry.kind == .model {
            scene.titlebar?.toolbar = nil
            scene.titlebar?.separatorStyle = .none
        }
        scene.sizeRestrictions?.minimumSize = CGSize(width: 440, height: 420)
        entry.controller.preferredContentSize = entry.kind.size
        return entry.controller
    }

    func activated(key: String) { entries[key]?.pending = false }

    func hasForegroundPanels(ownerID: String) -> Bool {
        UIApplication.shared.connectedScenes.contains { scene in
            guard let delegate = scene.delegate as? PanelSceneDelegate,
                  delegate.panelKey?.hasPrefix(ownerID + ":") == true else { return false }
            return scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive
        }
    }

    func close(_ scene: UIWindowScene) {
        (scene.delegate as? PanelSceneDelegate)?.prepareToClose()
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil) { error in
            (scene.delegate as? PanelSceneDelegate)?.restoreAfterFailedClose()
            print("[Panels] Could not close window: \(error)")
        }
    }

    func disconnected(key: String, session: UISceneSession) {
        guard let entry = entries[key], entry.session?.persistentIdentifier == session.persistentIdentifier else { return }
        entry.session = nil
        entry.pending = false
        entry.onClose?()
        if entry.kind.isTransient { entries.removeValue(forKey: key) }
    }

    func closeAll(ownerID: String, keeping kept: Set<Kind> = []) {
        let keys = entries.filter { $0.key.hasPrefix(ownerID + ":") && !kept.contains($0.value.kind) }.map(\.key)
        for key in keys {
            guard let entry = entries.removeValue(forKey: key) else { continue }
            entry.controller.panelResignedKey()
            entry.controller.panelVisibilityChanged(false)
            entry.onClose?()
            if let session = entry.session {
                UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
            }
        }
    }
}

final class PanelSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private(set) var panelKey: String?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene,
              let activity = connectionOptions.userActivities.first(where: { $0.activityType == PanelWindows.activityType }),
              let key = activity.userInfo?["panelKey"] as? String,
              let controller = PanelWindows.shared.connect(key: key, scene: windowScene) else {
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
            return
        }
        panelKey = key
        window = UIWindow(windowScene: windowScene)
        window?.rootViewController = controller
        window?.makeKeyAndVisible()
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        if let panelKey { PanelWindows.shared.activated(key: panelKey) }
        window?.makeKeyAndVisible()
        if let windowScene = scene as? UIWindowScene { updateLayout(in: windowScene) }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        if let panelKey { PanelWindows.shared.activated(key: panelKey) }
        if let windowScene = scene as? UIWindowScene { updateLayout(in: windowScene) }
        (window?.rootViewController as? PanelViewController)?.panelVisibilityChanged(true)
    }

    func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry) {
        updateLayout(in: windowScene)
    }

    private func updateLayout(in scene: UIWindowScene) {
        guard let window else { return }
        logLayout(in: scene, phase: "before")
        window.setNeedsLayout()
        window.layoutIfNeeded()
        window.rootViewController?.view.setNeedsLayout()
        window.rootViewController?.view.layoutIfNeeded()
        logLayout(in: scene, phase: "after")
    }

    private func logLayout(in scene: UIWindowScene, phase: String) {
        guard let window, let root = window.rootViewController?.viewIfLoaded else { return }
        print("[PanelLayout] \(scene.title ?? "Panel") \(phase) scene=\(scene.effectiveGeometry.coordinateSpace.bounds) window=\(window.frame) root=\(root.frame) bounds=\(root.bounds) safe=\(root.safeAreaInsets) keyboard=\(root.keyboardLayoutGuide.layoutFrame) ambiguous=\(root.hasAmbiguousLayout)")
        logScrollLayout(in: root)
    }

    private func logScrollLayout(in view: UIView) {
        guard !view.isHidden else { return }
        if let scroll = view as? UIScrollView {
            print("[PanelLayout] scroll frame=\(scroll.frame) bounds=\(scroll.bounds) offset=\(scroll.contentOffset) size=\(scroll.contentSize) inset=\(scroll.adjustedContentInset) content=\(scroll.contentLayoutGuide.layoutFrame) ambiguous=\(scroll.hasAmbiguousLayout)")
        }
        for subview in view.subviews {
            logScrollLayout(in: subview)
        }
    }

    func sceneWillResignActive(_ scene: UIScene) { prepareToClose() }

    func sceneDidEnterBackground(_ scene: UIScene) { prepareToClose() }

    func prepareToClose() {
        let panel = window?.rootViewController as? PanelViewController
        panel?.panelResignedKey()
        panel?.panelVisibilityChanged(false)
    }

    func restoreAfterFailedClose() {
        (window?.rootViewController as? PanelViewController)?.panelVisibilityChanged(true)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        prepareToClose()
        window?.rootViewController = nil
        window = nil
        if let panelKey { PanelWindows.shared.disconnected(key: panelKey, session: scene.session) }
    }
}
#endif
/// Slides a full-screen page over its presenter and back out again, so dismissing never leaves the presenter blank.
final class PushTransition: NSObject, UIViewControllerTransitioningDelegate {
    static let shared = PushTransition()
    private var interaction: UIPercentDrivenInteractiveTransition?

    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?, source: UIViewController) -> UIPresentationController? {
        PagePresentationController(presentedViewController: presented, presenting: presenting)
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PushAnimator(presenting: true)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PushAnimator(presenting: false)
    }

    func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
        interaction
    }

    @objc func edgeSwiped(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard let view = gesture.view else { return }
        let sign: CGFloat = gesture.edges == .right ? -1 : 1
        let progress = min(max(sign * gesture.translation(in: view).x / max(view.bounds.width, 1), 0), 1)
        switch gesture.state {
        case .began:
            guard let controller = view.next as? UIViewController, controller.presentingViewController != nil else { return }
            interaction = UIPercentDrivenInteractiveTransition()
            interaction?.completionCurve = .easeOut
            PanelPresentation.close(controller)
        case .changed:
            interaction?.update(progress)
        case .ended, .cancelled, .failed:
            guard let interaction else { return }
            let velocity = sign * gesture.velocity(in: view).x
            if gesture.state == .ended && (progress > 0.4 || velocity > 600) && velocity > -200 { interaction.finish() } else { interaction.cancel() }
            self.interaction = nil
        default: break
        }
    }
}

/// A page that can rest with only its top half on screen. It is always laid out at full size and slid down, so it never resizes mid-drag.
protocol HalfOpeningPage: UIViewController {
    /// `hidden` is how much of the page is below the screen; `progress` runs from 0 at full screen to 1 at half.
    func pageMoved(hidden: CGFloat, progress: CGFloat)
    /// Height from the page's top that drags a full-screen page back down.
    var pageHandleHeight: CGFloat { get }
}

private final class PagePresentationController: UIPresentationController, UIGestureRecognizerDelegate {
    let dim = UIView()
    private let grabber = UIButton(type: .system)
    private let grabberBar = UIView()
    private let pan = UIPanGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    private var isHalf: Bool
    private var offset: CGFloat = 0
    private var dragStart: CGFloat?
    private var leaving = false
    /// Opens from the bottom edge rather than sliding in from the side.
    let opensFromBottom: Bool
    private var halfPage: HalfOpeningPage? { opensFromBottom ? presentedViewController as? HalfOpeningPage : nil }

    override init(presentedViewController: UIViewController, presenting: UIViewController?) {
        opensFromBottom = presentedViewController is HalfOpeningPage && UIDevice.current.userInterfaceIdiom == .phone
        isHalf = opensFromBottom
        super.init(presentedViewController: presentedViewController, presenting: presenting)
    }

    // Keep the presenter in the window so it is there to slide back to.
    override var shouldRemovePresentersView: Bool { false }

    private var size: CGSize { containerView?.bounds.size ?? .zero }
    /// Half of a phone on its side is too short to show anything, so there the page is always full.
    private var halfOffset: CGFloat { size.height >= 500 ? (size.height * 0.5).rounded() : 0 }
    private var restingOffset: CGFloat { isHalf ? halfOffset : 0 }

    override var frameOfPresentedViewInContainerView: CGRect { CGRect(origin: CGPoint(x: 0, y: restingOffset), size: size) }

    override func presentationTransitionWillBegin() {
        guard let containerView, let page = presentedView else { return }
        dim.frame = containerView.bounds
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        dim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dimTapped)))
        containerView.insertSubview(dim, at: 0)
        page.accessibilityViewIsModal = true
        guard halfPage != nil else { return }
        page.layer.cornerCurve = .continuous
        page.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        grabberBar.backgroundColor = UIColor.white.withAlphaComponent(0.35)
        grabberBar.layer.cornerRadius = 2.5
        grabberBar.isUserInteractionEnabled = false
        grabber.addSubview(grabberBar)
        grabber.accessibilityLabel = "Open Full Screen"
        grabber.addAction(UIAction { [weak self] _ in self?.settle(half: false) }, for: .touchUpInside)
        page.addSubview(grabber)
        pan.maximumNumberOfTouches = 1
        pan.addTarget(self, action: #selector(panned(_:)))
        tap.addTarget(self, action: #selector(pageTapped))
        for gesture in [pan, tap] {
            gesture.delegate = self
            page.addGestureRecognizer(gesture)
        }
    }

    override func dismissalTransitionWillBegin() { leaving = true }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        leaving = false
        if completed { dim.removeFromSuperview() } else { containerView?.setNeedsLayout() }
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        if dragStart == nil, !leaving { offset = restingOffset }
        place()
    }

    /// Gives the page a fixed frame. With a flexible one its contents can decide its size, since UIKit doesn't always tie the container
    /// to the window, and it settles wrong when the screen rotates or folds mid-slide. Uses the centre, as the slide sets a transform.
    private func place() {
        guard let page = presentedView, size.width > 0, size.height > 0 else { return }
        dim.frame = CGRect(origin: .zero, size: size)
        page.autoresizingMask = []
        let bounds = CGRect(origin: .zero, size: size)
        if page.bounds != bounds { page.bounds = bounds }
        page.center = CGPoint(x: size.width / 2, y: size.height / 2 + offset)
        guard let halfPage else { return }
        let progress = halfOffset > 0 ? min(offset / halfOffset, 1) : 0
        page.layer.cornerRadius = 30 * min(offset / 60, 1)
        page.clipsToBounds = offset > 0
        grabber.bounds = CGRect(x: 0, y: 0, width: 120, height: 22)
        grabber.center = CGPoint(x: size.width / 2, y: 11)
        grabberBar.frame = CGRect(x: 42, y: 7, width: 36, height: 5)
        grabber.alpha = progress
        grabber.isUserInteractionEnabled = progress == 1
        for gesture in page.gestureRecognizers ?? [] where gesture is UIScreenEdgePanGestureRecognizer { gesture.isEnabled = offset == 0 }
        halfPage.pageMoved(hidden: offset, progress: progress)
    }

    private func settle(half: Bool, velocity: CGFloat = 0) {
        isHalf = half
        let distance = max(abs(restingOffset - offset), 1)
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: min(abs(velocity) / distance, 8),
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.offset = self.restingOffset
            self.place()
            self.presentedView?.layoutIfNeeded()
        }
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    @objc private func dimTapped() { PanelPresentation.close(presentedViewController) }
    @objc private func pageTapped() { settle(half: false) }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began: dragStart = offset
        case .changed:
            guard let dragStart else { return }
            offset = min(max(dragStart + gesture.translation(in: containerView).y, 0), size.height)
            UIView.performWithoutAnimation {
                place()
                presentedView?.layoutIfNeeded()
            }
        case .ended, .cancelled, .failed:
            guard dragStart != nil else { return }
            dragStart = nil
            let velocity = gesture.state == .ended ? gesture.velocity(in: containerView).y : 0
            let target = offset + velocity * 0.15
            if target > halfOffset + (size.height - halfOffset) * 0.4 {
                PanelPresentation.close(presentedViewController)
            } else {
                settle(half: target > halfOffset / 2, velocity: velocity)
            }
        default: break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let page = presentedView, let halfPage, halfOffset > 0, !leaving else { return false }
        if offset == 0 { return gestureRecognizer === pan && touch.location(in: page).y < halfPage.pageHandleHeight }
        guard gestureRecognizer === tap else { return true }
        var view = touch.view
        while let item = view, item !== page {
            if item is UIControl { return false }
            view = item.superview
        }
        return true
    }

    /// Up and down moves the page; sideways still orbits the model.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pan else { return true }
        let velocity = pan.velocity(in: containerView)
        return abs(velocity.y) > abs(velocity.x) && (offset > 0 || velocity.y > 0)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other !== pan && other !== tap && other.view !== presentedView
    }
}

private final class PushAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let presenting: Bool
    init(presenting: Bool) { self.presenting = presenting }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval { 0.4 }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        let key: UITransitionContextViewControllerKey = presenting ? .to : .from
        guard let controller = transitionContext.viewController(forKey: key) else {
            transitionContext.completeTransition(false)
            return
        }
        let container = transitionContext.containerView
        let page = controller.view!
        let presentation = controller.presentationController as? PagePresentationController
        let dim = presentation?.dim
        // A swipe from the leading edge always slides the page back toward the trailing one.
        let vertical = presentation?.opensFromBottom == true && !transitionContext.isInteractive
        let under = vertical ? nil : transitionContext.view(forKey: presenting ? .from : .to)
            ?? transitionContext.viewController(forKey: presenting ? .from : .to)?.view
        let width = container.bounds.width
        let direction: CGFloat = container.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        if presenting {
            container.addSubview(page)
            page.frame = transitionContext.finalFrame(for: controller)
            container.setNeedsLayout()
            container.layoutIfNeeded()
        }
        if !vertical {
            page.layer.shadowColor = UIColor.black.cgColor
            page.layer.shadowOpacity = 0.3
            page.layer.shadowRadius = 12
        }
        let away = vertical ? CGAffineTransform(translationX: 0, y: container.bounds.height - page.center.y + page.bounds.height / 2)
            : CGAffineTransform(translationX: width * direction, y: 0)
        let behind = CGAffineTransform(translationX: -width * 0.3 * direction, y: 0)
        page.transform = presenting ? away : .identity
        under?.transform = presenting ? .identity : behind
        dim?.alpha = presenting ? 0 : 1
        let animations = {
            page.transform = self.presenting ? .identity : away
            under?.transform = self.presenting ? behind : .identity
            dim?.alpha = self.presenting ? 1 : 0
        }
        let finish = {
            let cancelled = transitionContext.transitionWasCancelled
            page.transform = .identity
            under?.transform = .identity
            page.layer.shadowOpacity = 0
            dim?.alpha = 1
            // Out of the way until UIKit removes it, so it can't flash back.
            page.isHidden = !self.presenting && !cancelled
            transitionContext.completeTransition(!cancelled)
            page.isHidden = false
        }
        if transitionContext.isInteractive {
            UIView.animate(withDuration: transitionDuration(using: transitionContext), delay: 0, options: [.curveLinear], animations: animations) { _ in finish() }
        } else {
            UIView.animate(withDuration: transitionDuration(using: transitionContext), delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                           options: [], animations: animations) { _ in finish() }
        }
    }
}
