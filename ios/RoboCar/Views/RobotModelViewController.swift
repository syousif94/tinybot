import UIKit
import UniformTypeIdentifiers
import SceneKit
import GLTFKit2
import RobotCollisionQueries

/// Lets touches through to the 3D view wherever no floating control is under them.
private final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

private final class PassthroughStackView: UIStackView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// The tab bar's scrolling row. It places its buttons itself: as a stack view, its width, the bar's and UIKit's own rules for fitting the titles
/// formed a loop that could leave the layout engine holding infinities, which emptied the bar and crashed when the editor closed.
private final class ToolRowView: UIScrollView {
    var buttons: [UIButton] = [] {
        didSet {
            oldValue.forEach { $0.removeFromSuperview() }
            buttons.forEach(addSubview)
            widths = buttons.map { max(54, $0.intrinsicContentSize.width.rounded(.up)) }
        }
    }
    private var widths: [CGFloat] = []
    var contentWidth: CGFloat { widths.reduce(0, +) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: contentWidth, height: bounds.height)
        if contentSize != size { contentSize = size }
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var x: CGFloat = 0
        for (button, width) in zip(buttons, widths) {
            // Pressed buttons are scaled, so set the centre rather than the frame.
            button.bounds = CGRect(x: 0, y: 0, width: width, height: max(bounds.height - 8, 0))
            button.center = CGPoint(x: rtl ? size.width - x - width / 2 : x + width / 2, y: bounds.height / 2)
            x += width
        }
    }
}

final class RobotModelViewController: PanelViewController, HalfOpeningPage, UIDocumentPickerDelegate, UITableViewDataSource, UITableViewDelegate, UITableViewDragDelegate, UITableViewDropDelegate, UIGestureRecognizerDelegate {
    private(set) var motors: RobotRigMotorController
    /// The open editor or, on Mac, the one its window reopens.
    private(set) static weak var current: RobotModelViewController?
    private var viewport = RobotModelSceneView()
    private let viewportHost = UIView()
    private let table = UITableView(frame: .zero, style: .plain)
    private let search = UISearchTextField()
    private let status = StatusLabel()
    private let headerBar = PassthroughView()
    private let headerTitle = UILabel()
    private let headerSubtitle = UILabel()
    /// Every tool in one scrolling glass bar along the bottom, like a tab bar.
    private let toolsScroll = ToolRowView()
    private let tabBar = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    /// Shows the inspector again; floats above the tab bar while the inspector is hidden.
    private let showSidebarGlass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private var showSidebarAboveJoint: NSLayoutConstraint?
    private var showSidebarAboveCrumb: NSLayoutConstraint?
    private let sidebarSwipe = UIPanGestureRecognizer()
    private var backSwipe: UIScreenEdgePanGestureRecognizer?
    private var headerTop: NSLayoutConstraint?
    private var backPill: UIView?
    private var titleLeading: NSLayoutConstraint?
    /// While the editor is open half-way on iPhone: how much of it is below the screen, and 0 at full screen to 1 at half.
    private var pageHidden: CGFloat = 0
    private var pageProgress: CGFloat = 0
    /// True while the inspector slides away, so refreshes don't hide it mid-animation.
    private var sidebarHiding = false
    private var historyTools = UIStackView()
    private var sidebarTools = UIStackView()
    private let sidebar = UIStackView()
    private enum SidebarTab: Int, CaseIterable { case parts, motion, ik }
    private var sidebarTabViews: [UIStackView] = []
    private var sections: [(header: UIButton, content: UIStackView)] = []
    private var hiddenParts: Set<String> = []
    private var sidebarVisible = true
    private let breadcrumbBar = UIVisualEffectView()
    private let breadcrumbLabel = UILabel()
    private let excludedCountLabel = UILabel()
    private let ikHelperValue = UILabel()
    private let ikRootValue = UILabel()
    private let ikForwardValue = UILabel()
    private let ikSpacingValue = UILabel()
    private let ikFootnote = UILabel()
    /// Position, Reset and Move for the selected joint. Pinned under the inspector's header, or floating while the inspector is hidden.
    private let jointBar = UIStackView()
    private let jointBarGlass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let jointBarTitle = UILabel()
    private let jointBarSlider = UISlider()
    private let jointBarValue = UILabel()
    private let jointBarReset = UIButton(type: .system)
    private let jointBarMove = UIButton(type: .system)
    /// On narrow screens the inspector is a bottom sheet that rests at one of these heights.
    private enum SheetDetent: CaseIterable { case collapsed, medium, full }
    private var sheetDetent = SheetDetent.medium
    private var sheetDragStart: CGFloat?
    private var refreshAfterSheetDrag = false
    private var sheetHeight: NSLayoutConstraint?
    private var sheetSides: (left: NSLayoutConstraint, right: NSLayoutConstraint)?
    private let sheetGrabber = UIButton(type: .system)
    private let sheetPan = UIPanGestureRecognizer()
    private var isSheet = false
    private var wasUsingViewport = false
    private let groupRow = UIStackView()
    private let topOverlay = PassthroughStackView()
    private static let iconButtonTag = 7301
    private let angle = UISlider()
    private let angleLabel = UILabel()
    private let groupButton = UIButton(type: .system)
    private let mode = UISegmentedControl(items: ["Preview", "Live"])
    private let motionKind = UISegmentedControl(items: ["Rotation", "Linear"])
    private let mechanismLabel = UILabel()
    private let sidebarGlass = UIVisualEffectView()
    private let inspector = UIStackView()
    private let inspectorScroll = UIScrollView()
    private let axisStateLabel = UILabel()
    private let selectionLabel = UILabel()
    private let collisionSelectionSwitch = UISwitch()
    private let collisionSelectionLabel = UILabel()
    private let viewportModeLabel = BadgeLabel()
    private let errorBanner = UIStackView()
    private let errorLabel = UILabel()
    private var errorTimer: Timer?
    private var errorBottom: NSLayoutConstraint?
    private var errorDeadline: Date?
    private var actionButtons: [Selector: UIButton] = [:]
    private var document = RobotRigDocument(assetHash: "")
    private var revision: RobotModelRevision?
    private var assetURL: URL?
    private var selected = Set<String>()
    private var activeGroupID: UUID?
    private var angles: [UUID: Float] = [:]
    private var isolated = false
    private var mirroring = false
    private let jointCard = UIStackView()
    private let jointCardTitle = UILabel()
    private let jointCardID = UIButton(type: .system)
    private let jointCardField = UITextField()
    private let jointCardDirection = UISegmentedControl(items: ["↻ Normal", "↺ Reversed"])
    private let jointCardReading = UILabel()
    private let jointCardDetails = UILabel()
    private var arrowDragStart: (sourceID: UUID, value: Float, previous: [UUID: Float])?
    private var editingJointID: UUID?
    private var pickingAxis = false {
        didSet { if !pickingAxis { pendingJaws = nil } }
    }
    /// Two jaws (existing group or loose parts each) waiting for a travel-axis face pick.
    private var pendingJaws: (units: [(groupID: UUID?, parts: Set<String>)], minimum: Double, maximum: Double, scale: Float)?
    private var movingAxis = false
    private var pickingIK = false
    private var ikTarget: SIMD3<Float>?
    private var ikDragAngles: [UUID: Float]?
    private var ikBaseline: [UUID: Float]?
    private var collisionPreparation: Task<RigCollisionWorld, Never>?
    private var collisionCheck: Task<RigCollisionWorld.Outcome, Never>?
    private var pendingIKMove: (target: SIMD3<Float>, state: UIGestureRecognizer.State)?
    private var ikDisplayLink: CADisplayLink?
    private final class IKFrameTarget {
        weak var editor: RobotModelViewController?
        init(_ editor: RobotModelViewController) { self.editor = editor }
        @objc func tick() { editor?.processIKFrame() }
    }
    private var collisionGeneration = UUID()
    private var collisionPartIDs = Set<String>()
    private var ikMessage: String?
    private let ikStateLabel = UILabel()
    private let ikMovementCost = UISlider()
    private let ikMovementCostLabel = UILabel()
    private let targetFollowSwitch = UISwitch()
    private var pendingSurface: (String, RobotRigSurface)?
    private var hoveredTreeNodeID: String?
    private var undoStack: [RobotRigDocument] = []
    private var redoStack: [RobotRigDocument] = []
    private var importToken = UUID()
    private var importing = false
    private var importError: String?
    private var sidebarWide: [NSLayoutConstraint] = []
    private var sidebarNarrow: [NSLayoutConstraint] = []
    /// On wide screens the header and tab bar stop short of the inspector, or of the button that shows it again.
    private var besideSidebar: [NSLayoutConstraint] = []
    private var besideShowButton: [NSLayoutConstraint] = []
    /// The keyboard guide can rest above the bottom edge with no keyboard up, so it's only followed while one shows.
    private var sidebarBottomAtEdge: [NSLayoutConstraint] = []
    private var sidebarBottomAtKeyboard: [NSLayoutConstraint] = []
    private struct TreeNode {
        let id: String
        let name: String
        let parts: Set<String>
        var groupID: UUID? = nil
        var children: [TreeNode] = []
    }
    private struct TreeRow {
        let node: TreeNode
        let depth: Int
    }
    private struct TreeDrag {
        let groupID: UUID?
        let parts: Set<String>
    }
    private struct TreeState: Equatable {
        let viewportID: ObjectIdentifier
        let document: RobotRigDocument
        let query: String
        let collapsed: Set<String>
        let selected: Set<String>
        let activeGroupID: UUID?
        let editable: Bool
    }
    private var displayedTreeState: TreeState?
    private var treeRows: [TreeRow] = []
    private var collapsedNodes = Set<String>()
    #if DEBUG
    private var runtimeCheck: (() async -> Void)?
    #endif

    private final class StatusLabel: UILabel {
        var onChange: (() -> Void)?
        override var text: String? { didSet { onChange?() } }
    }

    private final class BadgeLabel: UILabel {
        private let insets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 12)

        override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }

        override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines numberOfLines: Int) -> CGRect {
            let rect = super.textRect(forBounds: bounds.inset(by: insets), limitedToNumberOfLines: numberOfLines)
            return rect.inset(by: UIEdgeInsets(top: -insets.top, left: -insets.left, bottom: -insets.bottom, right: -insets.right))
        }

        func show(_ message: String, dot: UIColor) {
            let result = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: dot, .font: UIFont.systemFont(ofSize: 9)])
            result.append(NSAttributedString(string: message, attributes: [.foregroundColor: UIColor.white, .font: font as UIFont]))
            attributedText = result
        }
    }

    private final class TreeCell: UITableViewCell {
        let disclosure = UIButton(type: .system)
        let icon = UIImageView(image: UIImage(systemName: "cube"))
        let name = UILabel()
        let count = UILabel()
        private(set) var leading: NSLayoutConstraint!
        var onToggle: (() -> Void)?

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            selectionStyle = .none
            var configuration = UIButton.Configuration.plain()
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)
            configuration.contentInsets = .zero
            disclosure.configuration = configuration
            disclosure.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)
            icon.contentMode = .scaleAspectFit
            icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11)
            name.lineBreakMode = .byTruncatingMiddle
            count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            // Not an accessory view, which keeps to the safe area even where the list doesn't.
            count.translatesAutoresizingMaskIntoConstraints = false
            count.setContentCompressionResistancePriority(.required, for: .horizontal)
            contentView.addSubview(count)
            let stack = UIStackView(arrangedSubviews: [disclosure, icon, name])
            stack.spacing = 6
            stack.alignment = .center
            stack.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(stack)
            leading = stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4)
            NSLayoutConstraint.activate([
                leading,
                stack.trailingAnchor.constraint(lessThanOrEqualTo: count.leadingAnchor, constant: -8),
                count.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
                count.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                disclosure.widthAnchor.constraint(equalToConstant: 16),
                disclosure.heightAnchor.constraint(equalToConstant: 22),
                icon.widthAnchor.constraint(equalToConstant: 16)
            ])
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }

    init(motors: RobotRigMotorController) {
        self.motors = motors
        super.init(nibName: nil, bundle: nil)
        PanelPresentation.preparePush(self)
        Self.current = self
    }

    /// Moves the editor to other motors when the device changes mode, leaving the model as it is.
    func use(_ next: RobotRigMotorController) {
        let old = motors
        old.setActive(false)
        old.onChange = nil
        motors = next
        guard isViewLoaded else { return }
        next.onChange = { [weak self] in self?.motorUpdate() }
        next.setActive(view.window != nil)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    isolated deinit { ikDisplayLink?.invalidate() }

    override var keyCommands: [UIKeyCommand]? {
        let deselect = UIKeyCommand(input: "a", modifierFlags: [.command, .shift], action: #selector(deselectAllParts))
        deselect.discoverabilityTitle = "Deselect All"
        return (super.keyCommands ?? []) + [deselect]
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(deselectAllParts) { return canDeselectParts }
        return super.canPerformAction(action, withSender: sender)
    }

    private var canDeselectParts: Bool {
        !motors.isArmed && !importing && (!selected.isEmpty || pickingAxis || movingAxis || pickingIK || ikTarget != nil || pendingSurface != nil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Glass floats over the dark 3D canvas, so the editor always uses the dark appearance.
        view.overrideUserInterfaceStyle = .dark
        view.backgroundColor = .systemBackground
        status.onChange = { [weak self] in self?.updateHeader() }
        status.text = "No model selected"
        headerTitle.text = "3D Model"
        headerTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        headerSubtitle.font = .systemFont(ofSize: 11)
        headerSubtitle.textColor = .secondaryLabel
        let titleStack = UIStackView(arrangedSubviews: [headerTitle, headerSubtitle])
        titleStack.axis = .vertical
        titleStack.spacing = 1
        for label in [headerTitle, headerSubtitle] { label.setContentCompressionResistancePriority(UILayoutPriority(600), for: .horizontal) }
        for (action, symbol, title, caption) in [
            (#selector(importTapped), "square.and.arrow.down", "Import GLB", "Import"),
            (#selector(libraryTapped), "books.vertical", "Library", "Library"),
            (#selector(undoTapped), "arrow.uturn.backward", "Undo", "Undo"),
            (#selector(redoTapped), "arrow.uturn.forward", "Redo", "Redo"),
            (#selector(resetPose), "arrow.counterclockwise", "Reset Pose", "Reset"),
            (#selector(frameTapped), "viewfinder", "Frame Model", "Frame"),
            (#selector(isolateTapped), "eye", "Isolate Parts", "Isolate"),
            (#selector(toggleMirror), "dot.radiowaves.left.and.right", "Mirror Robot", "Mirror"),
            (#selector(shareModel), "square.and.arrow.up", "Share Model", "Share")
        ] { iconButton(symbol, title, action, caption: caption) }
        #if targetEnvironment(macCatalyst)
        // The Mac share menu has no Save to Files, so offer saving beside it.
        let shareButton = actionButtons[#selector(shareModel)]
        shareButton?.removeTarget(self, action: #selector(shareModel), for: .touchUpInside)
        shareButton?.showsMenuAsPrimaryAction = true
        shareButton?.menu = UIMenu(children: [
            UIAction(title: "Save As…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in self?.saveModelFile() },
            UIAction(title: "Share…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.shareModel() }
        ])
        #endif
        headerBar.backgroundColor = .clear
        let titlePill = glass(titleStack, insets: NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        titlePill.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(titlePill)
        let headerGuide = UILayoutGuide()
        headerBar.addLayoutGuide(headerGuide)
        #if targetEnvironment(macCatalyst)
        // The window's own close button closes the editor. Clear the traffic lights; iPad-idiom Catalyst scales content to 77%, so the points needed are larger.
        let titleLeading = titlePill.leadingAnchor.constraint(equalTo: headerGuide.leadingAnchor, constant: traitCollection.userInterfaceIdiom == .mac ? 84 : 112)
        let headerTop = headerGuide.topAnchor.constraint(equalTo: headerBar.topAnchor, constant: 6)
        #else
        let headerTop = headerGuide.topAnchor.constraint(equalTo: headerBar.safeAreaLayoutGuide.topAnchor, constant: 4)
        let backButton = iconButton("chevron.backward", "Back", #selector(closeTapped))
        let backPill = glass(backButton, insets: NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
        backPill.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(backPill)
        NSLayoutConstraint.activate([
            backPill.leadingAnchor.constraint(equalTo: headerGuide.leadingAnchor, constant: 12),
            backPill.centerYAnchor.constraint(equalTo: headerGuide.centerYAnchor)
        ])
        let titleLeading = titlePill.leadingAnchor.constraint(equalTo: backPill.trailingAnchor, constant: 8)
        self.backPill = backPill
        self.titleLeading = titleLeading
        #endif
        self.headerTop = headerTop
        NSLayoutConstraint.activate([
            headerTop,
            headerGuide.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerGuide.leadingAnchor.constraint(equalTo: headerBar.safeAreaLayoutGuide.leadingAnchor),
            headerGuide.trailingAnchor.constraint(equalTo: headerBar.safeAreaLayoutGuide.trailingAnchor),
            headerGuide.heightAnchor.constraint(equalToConstant: 52),
            titleLeading,
            titlePill.trailingAnchor.constraint(lessThanOrEqualTo: headerGuide.trailingAnchor, constant: -12),
            titlePill.centerYAnchor.constraint(equalTo: headerGuide.centerYAnchor)
        ])
        viewportHost.addSubview(viewport)
        attachViewport()
        viewportModeLabel.translatesAutoresizingMaskIntoConstraints = false
        viewportModeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        viewportModeLabel.numberOfLines = 0
        viewportModeLabel.textColor = .white
        viewportModeLabel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        viewportModeLabel.layer.borderColor = UIColor.white.withAlphaComponent(0.15).cgColor
        viewportModeLabel.layer.borderWidth = 1
        viewportModeLabel.layer.cornerRadius = 13
        viewportModeLabel.clipsToBounds = true
        viewportHost.addSubview(viewportModeLabel)
        NSLayoutConstraint.activate([
            viewportModeLabel.topAnchor.constraint(greaterThanOrEqualTo: viewportHost.topAnchor, constant: 14),
            viewportModeLabel.leadingAnchor.constraint(equalTo: viewportHost.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            viewportModeLabel.trailingAnchor.constraint(lessThanOrEqualTo: viewportHost.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            viewportModeLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 26)
        ])
        setupJointCard()
        setupJointBar()
        errorBanner.translatesAutoresizingMaskIntoConstraints = false
        errorBanner.axis = .horizontal
        errorBanner.alignment = .center
        errorBanner.isLayoutMarginsRelativeArrangement = true
        errorBanner.layoutMargins = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        errorBanner.backgroundColor = .clear
        errorBanner.isHidden = true
        errorBanner.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(hideError)))
        errorBanner.isAccessibilityElement = true
        errorBanner.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Dismiss error", target: self, selector: #selector(dismissAccessibleError))]
        errorLabel.font = .systemFont(ofSize: 14, weight: .medium)
        errorLabel.textColor = .systemRed
        errorLabel.numberOfLines = 0
        errorBanner.addArrangedSubview(errorLabel)
        viewportHost.addSubview(errorBanner)
        errorBottom = errorBanner.bottomAnchor.constraint(equalTo: viewportHost.bottomAnchor, constant: -8)
        NSLayoutConstraint.activate([
            errorBottom!,
            errorBanner.centerXAnchor.constraint(equalTo: viewportHost.centerXAnchor),
            errorBanner.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            errorBanner.widthAnchor.constraint(equalTo: viewportHost.widthAnchor, constant: -24)
        ])
        search.placeholder = "Search groups and parts"
        search.font = .systemFont(ofSize: 14)
        search.returnKeyType = .done
        search.addAction(UIAction { [weak self] _ in self?.reloadTree() }, for: .editingChanged)
        search.addAction(UIAction { _ in }, for: .editingDidEndOnExit)
        table.dataSource = self
        table.delegate = self
        table.dragDelegate = self
        table.dropDelegate = self
        table.dragInteractionEnabled = true
        table.accessibilityLabel = "Model hierarchy"
        #if targetEnvironment(macCatalyst)
        table.rowHeight = 30
        #else
        table.rowHeight = 40
        #endif
        table.separatorStyle = .none
        table.backgroundColor = .clear
        table.register(TreeCell.self, forCellReuseIdentifier: "tree")
        table.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(treeHovered(_:))))
        table.estimatedRowHeight = 0
        table.estimatedSectionHeaderHeight = 0
        table.estimatedSectionFooterHeight = 0
        var groupConfiguration = popUpConfiguration()
        groupConfiguration.title = "None"
        groupConfiguration.baseForegroundColor = .label
        groupConfiguration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = .systemFont(ofSize: 15, weight: .semibold)
            return attributes
        }
        groupButton.configuration = groupConfiguration
        groupButton.showsMenuAsPrimaryAction = true
        groupButton.titleLabel?.lineBreakMode = .byTruncatingTail
        for label in [selectionLabel, excludedCountLabel, ikHelperValue, ikRootValue, ikForwardValue, ikSpacingValue] {
            label.font = .systemFont(ofSize: 13)
            label.textColor = .secondaryLabel
            label.textAlignment = .right
            label.lineBreakMode = .byTruncatingTail
        }
        for label in [axisStateLabel, mechanismLabel, collisionSelectionLabel, ikFootnote, ikStateLabel] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabel
            label.numberOfLines = 0
        }
        ikMovementCost.minimumValue = log10(RobotRigGroup.ikMovementCostRange.lowerBound)
        ikMovementCost.maximumValue = log10(RobotRigGroup.ikMovementCostRange.upperBound)
        ikMovementCost.isContinuous = false
        ikMovementCost.accessibilityLabel = "IK movement cost"
        ikMovementCost.accessibilityHint = "Higher costs discourage movement."
        ikMovementCost.addTarget(self, action: #selector(ikMovementCostChanged), for: .valueChanged)
        ikMovementCostLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        ikMovementCostLabel.textAlignment = .right
        ikMovementCostLabel.isUserInteractionEnabled = true
        ikMovementCostLabel.accessibilityTraits.insert(.button)
        ikMovementCostLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(enterIKMovementCost)))
        ikMovementCostLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        axisStateLabel.accessibilityTraits.insert(.updatesFrequently)
        angle.minimumValue = -180
        angle.maximumValue = 180
        angle.addTarget(self, action: #selector(angleChanged), for: .valueChanged)
        angleLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        angleLabel.textAlignment = .right
        angleLabel.numberOfLines = 2
        angleLabel.isUserInteractionEnabled = true
        angleLabel.accessibilityLabel = "Joint angle, tap to enter a value"
        angleLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(enterAngle)))
        angleLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        mode.selectedSegmentIndex = 0
        mode.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        motionKind.addTarget(self, action: #selector(motionKindChanged), for: .valueChanged)
        collisionSelectionSwitch.accessibilityLabel = "Collision checks for selected parts"
        collisionSelectionSwitch.addTarget(self, action: #selector(collisionSelectionChanged), for: .valueChanged)
        targetFollowSwitch.accessibilityLabel = "Follow active IK target"
        targetFollowSwitch.addTarget(self, action: #selector(targetFollowChanged), for: .valueChanged)
        actionButtons[#selector(deselectAllParts)]?.toolTip = "Deselect All (Command-Shift-A)"

        let partsTab = tabStack([
            sectionHeader("Hierarchy"), search, table, divider(),
            sectionHeader("Selection"),
            card([row("Selected parts", [selectionLabel]),
                  actionRow("New Group from Selection", symbol: "folder.badge.plus", #selector(createGroup)),
                  actionRow("Add to Active Group", symbol: "plus.circle", #selector(assignSelection), label: "Add Parts"),
                  actionRow("Remove from Active Group", symbol: "minus.circle", #selector(removeSelection), label: "Remove Parts"),
                  actionRow("Make Opposing Jaws…", symbol: "arrow.left.and.right", #selector(makeOpposingJaws),
                            label: "Make opposing jaws from two selected parts or groups"),
                  actionRow("Deselect All", symbol: "xmark.circle", #selector(deselectAllParts))]),
            divider(), sectionHeader("Collisions"),
            card([row("Check selected parts", [collisionSelectionSwitch]),
                  row("Excluded parts", [excludedCountLabel]),
                  actionRow("Exclude Selected", symbol: "nosign", #selector(toggleSelectedCollisionExclusion)),
                  actionRow("Select Excluded", symbol: "checklist", #selector(selectCollisionExcluded)),
                  actionRow("Include All Parts", symbol: "arrow.uturn.backward.circle", #selector(includeAllCollisionParts),
                            label: "Include all parts in collisions")]),
            footer(collisionSelectionLabel)
        ])
        let unitsButton = button("Not Set", #selector(editModelUnits), label: "Model units")
        unitsButton.configuration = popUpConfiguration()
        unitsButton.showsMenuAsPrimaryAction = true
        unitsButton.menu = UIMenu(children: [
            UIAction(title: "Meters (GLB Standard)") { [weak self] _ in self?.setModelUnits(1000) },
            UIAction(title: "Millimeters") { [weak self] _ in self?.setModelUnits(1) },
            UIAction(title: "Custom Scale…") { [weak self] _ in self?.promptModelScale { self?.setModelUnits($0) } }
        ])
        let motionTab = tabStack([
            sectionHeader("Motion Axis"),
            card([row("Type", [motionKind]),
                  actionRow("Pick Face", symbol: "hand.tap", #selector(setAxis), label: "Pick axis face"),
                  actionRow("Use Selected Face", symbol: "checkmark.circle", #selector(confirmAxis)),
                  actionRow("Flip Axis", symbol: "arrow.up.arrow.down", #selector(flipAxis)),
                  actionRow("Move Pivot", symbol: "move.3d", #selector(toggleMoveAxis), label: "Move axis"),
                  actionRow("Enter Axis Numerically…", symbol: "number", #selector(editAxis), label: "Edit axis")]),
            footer(axisStateLabel), divider(),
            sectionHeader("Limits"),
            card([row("Model units", [unitsButton]),
                  actionRow("Travel Limits…", symbol: "arrow.left.and.right.square", #selector(editTravel), label: "Set travel limits"),
                  actionRow("Opposing Jaw…", symbol: "arrow.left.and.right", #selector(chooseOpposingJaw), label: "Choose opposing jaw")]),
            footer(mechanismLabel), divider(),
            sectionHeader("Position & Motor"),
            card([row("Output", [mode]), row("Position", [angle, angleLabel], expands: true),
                  actionRow("Motor Binding…", symbol: "gearshape", #selector(bindMotor), label: "Motor binding"),
                  actionRow("Move to Target", symbol: "play.circle", #selector(moveMotor)),
                  actionRow("Stop Motion", symbol: "stop.circle", #selector(stopMotor), destructive: true),
                  actionRow("Reset Preview", symbol: "arrow.counterclockwise", #selector(resetPreview))])
        ])
        let ikTab = tabStack([
            sectionHeader("Inverse Kinematics"),
            card([row("IK helper", [ikHelperValue]),
                  row("Chain root", [ikRootValue]),
                  row("Forward direction", [ikForwardValue]),
                  actionRow("Place Helper…", symbol: "scope", #selector(placeIKHelper), label: "Place IK helper"),
                  actionRow("Edit Helper…", symbol: "number", #selector(editIKHelper), label: "Edit IK helper"),
                  actionRow("Chain Root…", symbol: "point.3.connected.trianglepath.dotted", #selector(chooseIKRoot), label: "IK chain root"),
                  actionRow("Forward Direction…", symbol: "location.north", #selector(chooseTargetFollowJoint), label: "Forward direction"),
                  actionRow("Remove Helper", symbol: "trash", #selector(removeIKHelper), label: "Remove IK helper", destructive: true)]),
            footer(ikStateLabel), divider(),
            sectionHeader("Target"),
            card([row("Follow active target", [targetFollowSwitch]),
                  row("Movement cost", [ikMovementCost, ikMovementCostLabel], expands: true),
                  row("Target spacing", [ikSpacingValue]),
                  actionRow("Target Spacing…", symbol: "ruler", #selector(editIKTargetSpacing), label: "Target spacing"),
                  actionRow("Drag IK Target", symbol: "hand.draw", #selector(toggleIK))]),
            footer(ikFootnote)
        ])
        sidebarTabViews = [partsTab, motionTab, ikTab]
        sidebarTabViews.forEach(inspector.addArrangedSubview)
        inspector.spacing = 20
        showSidebarTab(.parts)
        table.heightAnchor.constraint(equalToConstant: 260).isActive = true
        search.heightAnchor.constraint(equalToConstant: 34).isActive = true
        inspector.axis = .vertical
        inspector.isLayoutMarginsRelativeArrangement = true
        inspector.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 16, trailing: 12)
        inspector.translatesAutoresizingMaskIntoConstraints = false
        inspectorScroll.addSubview(inspector)
        inspectorScroll.keyboardDismissMode = .interactive
        NSLayoutConstraint.activate([
            inspector.topAnchor.constraint(equalTo: inspectorScroll.contentLayoutGuide.topAnchor),
            inspector.bottomAnchor.constraint(equalTo: inspectorScroll.contentLayoutGuide.bottomAnchor),
            inspector.leadingAnchor.constraint(equalTo: inspectorScroll.contentLayoutGuide.leadingAnchor),
            inspector.trailingAnchor.constraint(equalTo: inspectorScroll.contentLayoutGuide.trailingAnchor),
            inspector.widthAnchor.constraint(equalTo: inspectorScroll.frameLayoutGuide.widthAnchor)
        ])
        for item in [groupButton, UIView(), iconButton("ellipsis.circle", "Group Settings", #selector(groupSettings)),
                     iconButton("sidebar.right", "Hide Inspector", #selector(hideSidebarTapped))] { groupRow.addArrangedSubview(item) }
        groupRow.alignment = .center
        groupRow.spacing = 8
        groupRow.isLayoutMarginsRelativeArrangement = true
        groupRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 2, trailing: 8)
        groupButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sidebar.axis = .vertical
        setupSheet()
        for item in [sheetGrabber, groupRow, jointBar, inspectorScroll] { sidebar.addArrangedSubview(item) }
        groupRow.heightAnchor.constraint(equalToConstant: 46).isActive = true
        sidebar.backgroundColor = .clear
        sidebarGlass.effect = UIGlassEffect(style: .regular)
        sidebarGlass.cornerConfiguration = .corners(radius: .fixed(26))
        sidebarGlass.clipsToBounds = true
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        // The glass itself keeps clear of the camera and clock, so its contents fill it.
        func ignoreSafeArea(_ view: UIView) {
            view.insetsLayoutMarginsFromSafeArea = false
            view.subviews.forEach(ignoreSafeArea)
        }
        ignoreSafeArea(sidebar)
        table.insetsContentViewsToSafeArea = false
        sidebarGlass.contentView.addSubview(sidebar)
        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: sidebarGlass.contentView.topAnchor, constant: 4),
            sidebar.bottomAnchor.constraint(equalTo: sidebarGlass.contentView.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: sidebarGlass.contentView.leadingAnchor),
            sidebar.trailingAnchor.constraint(equalTo: sidebarGlass.contentView.trailingAnchor)
        ])
        breadcrumbLabel.font = .systemFont(ofSize: 12)
        breadcrumbLabel.textColor = .secondaryLabel
        breadcrumbLabel.lineBreakMode = .byTruncatingHead
        breadcrumbBar.effect = UIGlassEffect(style: .regular)
        breadcrumbBar.cornerConfiguration = .capsule()
        breadcrumbBar.translatesAutoresizingMaskIntoConstraints = false
        breadcrumbLabel.translatesAutoresizingMaskIntoConstraints = false
        breadcrumbBar.contentView.addSubview(breadcrumbLabel)
        viewportHost.addSubview(breadcrumbBar)
        NSLayoutConstraint.activate([
            breadcrumbLabel.topAnchor.constraint(equalTo: breadcrumbBar.contentView.topAnchor, constant: 8),
            breadcrumbLabel.bottomAnchor.constraint(equalTo: breadcrumbBar.contentView.bottomAnchor, constant: -8),
            breadcrumbLabel.leadingAnchor.constraint(equalTo: breadcrumbBar.contentView.leadingAnchor, constant: 16),
            breadcrumbLabel.trailingAnchor.constraint(equalTo: breadcrumbBar.contentView.trailingAnchor, constant: -16),
            breadcrumbBar.centerXAnchor.constraint(equalTo: viewportHost.centerXAnchor),
            breadcrumbBar.widthAnchor.constraint(lessThanOrEqualTo: viewportHost.widthAnchor, constant: -32)
        ])
        // The 3D view runs edge to edge under floating glass controls.
        topOverlay.addArrangedSubview(headerBar)
        topOverlay.axis = .vertical
        setupTabBar()
        for item in [viewportHost, sidebarGlass, topOverlay, showSidebarGlass, tabBar] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        inspectorScroll.contentInsetAdjustmentBehavior = .never
        NSLayoutConstraint.activate([
            viewportHost.topAnchor.constraint(equalTo: view.topAnchor),
            viewportHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            viewportHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            viewportHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            topOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            viewportModeLabel.topAnchor.constraint(equalTo: topOverlay.bottomAnchor, constant: 8)
        ])
        let safe = view.safeAreaLayoutGuide
        // A floating tab bar: on the safe area like the system's, and lifted above the keyboard.
        let tabBottom = tabBar.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -4)
        tabBottom.priority = .defaultHigh
        let tabFit = tabBar.widthAnchor.constraint(equalToConstant: toolsScroll.contentWidth + 12)
        tabFit.priority = .defaultHigh
        NSLayoutConstraint.activate([
            tabBottom,
            tabBar.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -4),
            tabBar.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            tabFit,
            breadcrumbBar.bottomAnchor.constraint(equalTo: tabBar.topAnchor, constant: -10),
            jointBarGlass.bottomAnchor.constraint(equalTo: tabBar.topAnchor, constant: -10)
        ])
        let showBottom = showSidebarGlass.bottomAnchor.constraint(equalTo: tabBar.topAnchor, constant: -10)
        showBottom.priority = UILayoutPriority(500)
        showSidebarAboveJoint = showSidebarGlass.bottomAnchor.constraint(equalTo: jointBarGlass.topAnchor, constant: -10)
        showSidebarAboveCrumb = showSidebarGlass.bottomAnchor.constraint(equalTo: breadcrumbBar.topAnchor, constant: -10)
        // Wide screens: the inspector runs the full height, with the tab bar at the leading edge beside it.
        let sidebarTop = sidebarGlass.topAnchor.constraint(equalTo: safe.topAnchor, constant: 4)
        sidebarTop.priority = .defaultHigh
        sidebarWide = [
            sidebarTop,
            sidebarGlass.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: 4),
            sidebarGlass.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor, constant: 12),
            tabBar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            tabBar.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -24),
            showSidebarGlass.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            showSidebarGlass.centerYAnchor.constraint(equalTo: tabBar.centerYAnchor),
            sidebarGlass.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            sidebarGlass.widthAnchor.constraint(equalToConstant: 320)
        ]
        sheetHeight = sidebarGlass.heightAnchor.constraint(equalToConstant: 360)
        // Narrow screens: both run edge to edge. A side safe area only guards the camera and clock at the top, which the sheet avoids itself.
        let sheetSides = (left: sidebarGlass.leftAnchor.constraint(equalTo: view.leftAnchor, constant: 8),
                          right: sidebarGlass.rightAnchor.constraint(equalTo: view.rightAnchor, constant: -8))
        self.sheetSides = sheetSides
        sidebarNarrow = [
            sheetSides.left, sheetSides.right,
            tabBar.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -24),
            showSidebarGlass.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            sheetHeight!,
            sidebarGlass.bottomAnchor.constraint(equalTo: tabBar.topAnchor, constant: -8),
            tabBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            showBottom,
            showSidebarGlass.bottomAnchor.constraint(lessThanOrEqualTo: tabBar.topAnchor, constant: -10)
        ]
        besideSidebar = [
            tabBar.trailingAnchor.constraint(lessThanOrEqualTo: sidebarGlass.leadingAnchor, constant: -12),
            titlePill.trailingAnchor.constraint(lessThanOrEqualTo: sidebarGlass.leadingAnchor, constant: -12)
        ]
        besideShowButton = [tabBar.trailingAnchor.constraint(lessThanOrEqualTo: showSidebarGlass.leadingAnchor, constant: -12)]
        let keyboardTop = view.keyboardLayoutGuide.topAnchor
        sidebarBottomAtEdge = [sidebarGlass.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12)]
        sidebarBottomAtKeyboard = [sidebarGlass.bottomAnchor.constraint(equalTo: keyboardTop, constant: -8)]
        updateLayoutConstraints()
        #if !targetEnvironment(macCatalyst)
        // Swiping in from the leading edge goes back, ahead of orbiting the model.
        backSwipe = PanelPresentation.addEdgeSwipeBack(to: self)
        deferViewportGesturesToBackSwipe()
        #endif
        motors.onChange = { [weak self] in self?.motorUpdate() }
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged), name: .robotModelLibraryChanged, object: nil)
        do { try RobotModelStorage.library.migrate() }
        catch { showError(error.localizedDescription) }
          if !ProcessInfo.processInfo.arguments.contains("--robot-rig-checks"),
              let hash = UserDefaults.standard.string(forKey: "RobotModel.lastAsset"),
           hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) {
            load(url: RobotModelStorage.root.appendingPathComponent(hash).appendingPathComponent("model.glb"))
        }
        refresh()
    }

    /// Holds the page at its real width. Nothing else does when it is a window's root view, so a tab bar wider than its space would narrow the whole page.
    private lazy var pageWidth: NSLayoutConstraint = {
        let width = view.widthAnchor.constraint(equalToConstant: view.bounds.width)
        width.priority = UILayoutPriority(999)
        return width
    }()

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard view.bounds.width > 0 else { return }
        if pageWidth.constant != view.bounds.width { pageWidth.constant = view.bounds.width }
        if !pageWidth.isActive { pageWidth.isActive = true }
    }

    override func accessibilityPerformEscape() -> Bool {
        closeTapped()
        return true
    }

    var pageHandleHeight: CGFloat { topOverlay.frame.maxY }

    /// Half open, the editor only shows the model and its title; the tools fade in as it is dragged up.
    func pageMoved(hidden: CGFloat, progress: CGFloat) {
        guard hidden != pageHidden || progress != pageProgress else { return }
        pageHidden = hidden
        pageProgress = progress
        for control in [tabBar, sidebarGlass, showSidebarGlass, jointBarGlass, breadcrumbBar] {
            control.alpha = max(0, 1 - progress * 2)
            control.isUserInteractionEnabled = progress == 0
            control.accessibilityElementsHidden = progress > 0
        }
        // Leave room for the grabber.
        headerTop?.constant = 4 + 12 * progress
        // Half open, dragging down or tapping above closes it, so the back button goes and the title takes its place.
        if let backPill {
            backPill.alpha = max(0, 1 - progress * 2)
            backPill.isUserInteractionEnabled = progress == 0
            backPill.accessibilityElementsHidden = progress > 0
            titleLeading?.constant = 8 - progress * (backPill.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width + 8)
        }
        layoutSheet()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let wide = view.bounds.width >= 700 || view.bounds.width > view.bounds.height
        isSheet = !wide
        updateLayoutConstraints()
        layoutSheet()
    }

    private func updateLayoutConstraints() {
        let keyboardUp = view.keyboardLayoutGuide.layoutFrame.height > max(view.safeAreaInsets.bottom, 34) + 1
        let sets = [(sidebarBottomAtEdge, !isSheet && !keyboardUp), (sidebarBottomAtKeyboard, !isSheet && keyboardUp),
                    (sidebarWide, !isSheet), (sidebarNarrow, isSheet),
                    (besideSidebar, !isSheet && sidebarVisible), (besideShowButton, !isSheet && !sidebarVisible),
                    ([showSidebarAboveJoint].compactMap { $0 }, isSheet && !sidebarVisible && !jointBarGlass.isHidden),
                    ([showSidebarAboveCrumb].compactMap { $0 }, isSheet && !sidebarVisible && !breadcrumbBar.isHidden)]
        // Deactivate first so the two layouts never conflict.
        for (constraints, active) in sets where !active { NSLayoutConstraint.deactivate(constraints) }
        for (constraints, active) in sets where active { NSLayoutConstraint.activate(constraints) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        motors.setActive(true)
        #if DEBUG
        if let check = runtimeCheck {
            runtimeCheck = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Task { await check() } }
        }
        #endif
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        viewport.cancelAxisDrag()
        motors.setActive(false)
    }

    override func panelVisibilityChanged(_ visible: Bool) {
        super.panelVisibilityChanged(visible)
        motors.setActive(visible)
        if !visible {
            viewport.cancelAxisDrag()
            stopIK()
        }
    }

    override func panelResignedKey() {
        viewport.cancelAxisDrag()
        motors.disarm()
        mode.selectedSegmentIndex = 0
    }

    private var activeGroup: RobotRigGroup? { document.groups.first { $0.id == activeGroupID } }
    private var activeMotionSource: RobotRigGroup? { activeGroup.map { document.motionSource(for: $0) } }
    private var activeMotorBinding: RobotRigMotorBinding? { activeGroup.flatMap { document.motorBinding(for: $0) } }
    private var partIDs: Set<String> { Set(viewport.parts.map(\.id)) }
    private var canEditTree: Bool {
        assetURL != nil && !motors.isArmed && !importing && !pickingAxis && !movingAxis && !pickingIK && ikTarget == nil
    }

    @objc private func resetPose() { resetPreview() }

    /// Returns the selected joint to rest, or its whole chain while its IK target is active.
    private func resetJoint() {
        guard let group = activeGroup, !motors.isArmed, !importing, !mirroring else { return }
        let resumeIK = ikTarget != nil
        let chain = resumeIK ? (try? document.ikChain(for: group.id)) ?? [group] : [group]
        stopIK()
        viewport.cancelAxisDrag()
        movingAxis = false
        for joint in chain { angles[document.motionSource(for: joint).id] = nil }
        if resumeIK { toggleIK() } else { refresh() }
    }

    private static let smallFont = UIConfigurationTextAttributesTransformer { incoming in
        var attributes = incoming
        attributes.font = .systemFont(ofSize: 12, weight: .medium)
        return attributes
    }

    private func button(_ title: String, _ action: Selector, label: String? = nil) -> UIButton {
        let result = UIButton(type: .system)
        var configuration = UIButton.Configuration.gray()
        configuration.title = title
        configuration.cornerStyle = .medium
        configuration.baseForegroundColor = .label
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        configuration.titleTextAttributesTransformer = Self.smallFont
        result.configuration = configuration
        result.accessibilityLabel = label ?? title
        result.toolTip = label ?? title
        result.heightAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
        result.setContentCompressionResistancePriority(.required, for: .horizontal)
        result.addTarget(self, action: action, for: .touchUpInside)
        actionButtons[action] = result
        return result
    }

    @discardableResult
    private func iconButton(_ symbol: String, _ title: String, _ action: Selector, caption: String? = nil) -> UIButton {
        let result = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        configuration.baseForegroundColor = .label
        if let caption {
            configuration.title = caption
            configuration.imagePlacement = .top
            configuration.imagePadding = 3
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 3, trailing: 6)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var attributes = incoming
                attributes.font = .systemFont(ofSize: 9, weight: .medium)
                return attributes
            }
        } else {
            configuration.imagePadding = 6
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 9, bottom: 6, trailing: 9)
            configuration.titleTextAttributesTransformer = Self.smallFont
        }
        configuration.background.cornerRadius = 16
        result.configuration = configuration
        // Show the press, since the tab bar's glass is shared by every tool.
        result.configurationUpdateHandler = { button in
            let pressed = button.isHighlighted && button.isEnabled
            guard var updated = button.configuration else { return }
            updated.background.backgroundColor = pressed ? UIColor.white.withAlphaComponent(0.18) : .clear
            if updated.background.backgroundColor != button.configuration?.background.backgroundColor { button.configuration = updated }
            UIView.animate(withDuration: pressed ? 0.08 : 0.25, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                button.transform = pressed ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
            }
        }
        result.tag = Self.iconButtonTag
        result.accessibilityLabel = title
        result.toolTip = title
        result.widthAnchor.constraint(greaterThanOrEqualToConstant: caption == nil ? 32 : 46).isActive = true
        result.addTarget(self, action: action, for: .touchUpInside)
        actionButtons[action] = result
        return result
    }

    /// Wraps content in a floating Liquid Glass shape.
    private func glass(_ content: UIView, corners: UICornerConfiguration = .capsule(), insets: NSDirectionalEdgeInsets = .zero) -> UIVisualEffectView {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let container = UIVisualEffectView(effect: effect)
        container.cornerConfiguration = corners
        content.translatesAutoresizingMaskIntoConstraints = false
        container.contentView.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: container.contentView.topAnchor, constant: insets.top),
            content.bottomAnchor.constraint(equalTo: container.contentView.bottomAnchor, constant: -insets.bottom),
            content.leadingAnchor.constraint(equalTo: container.contentView.leadingAnchor, constant: insets.leading),
            content.trailingAnchor.constraint(equalTo: container.contentView.trailingAnchor, constant: -insets.trailing)
        ])
        return container
    }

    private func setupTabBar() {
        toolsScroll.buttons = [#selector(importTapped), #selector(libraryTapped), #selector(undoTapped), #selector(redoTapped), #selector(resetPose),
                               #selector(frameTapped), #selector(isolateTapped), #selector(toggleMirror), #selector(shareModel)].compactMap { actionButtons[$0] }
        toolsScroll.showsHorizontalScrollIndicator = false
        toolsScroll.alwaysBounceHorizontal = false
        toolsScroll.backgroundColor = .clear
        toolsScroll.delaysContentTouches = false
        toolsScroll.translatesAutoresizingMaskIntoConstraints = false
        tabBar.cornerConfiguration = .capsule()
        tabBar.clipsToBounds = true
        let host = tabBar.contentView
        host.addSubview(toolsScroll)
        NSLayoutConstraint.activate([
            toolsScroll.topAnchor.constraint(equalTo: host.topAnchor),
            toolsScroll.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            toolsScroll.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 6),
            toolsScroll.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -6),
            tabBar.heightAnchor.constraint(equalToConstant: 60)
        ])
        let show = iconButton("sidebar.right", "Show Inspector", #selector(showSidebarTapped))
        show.translatesAutoresizingMaskIntoConstraints = false
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        showSidebarGlass.effect = effect
        showSidebarGlass.cornerConfiguration = .capsule()
        showSidebarGlass.contentView.addSubview(show)
        NSLayoutConstraint.activate([
            show.topAnchor.constraint(equalTo: showSidebarGlass.contentView.topAnchor, constant: 4),
            show.bottomAnchor.constraint(equalTo: showSidebarGlass.contentView.bottomAnchor, constant: -4),
            show.leadingAnchor.constraint(equalTo: showSidebarGlass.contentView.leadingAnchor, constant: 4),
            show.trailingAnchor.constraint(equalTo: showSidebarGlass.contentView.trailingAnchor, constant: -4),
            show.heightAnchor.constraint(equalToConstant: 40),
            show.widthAnchor.constraint(equalToConstant: 40)
        ])
    }

    /// Full-width list action like a Settings row: leading symbol and tinted title, so labels never clip beside other buttons.
    private func actionRow(_ title: String, symbol: String, _ action: Selector, label: String? = nil, destructive: Bool = false) -> UIButton {
        let result = UIButton(type: .system)
        let color: UIColor = destructive ? .systemRed : .tintColor
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.baseForegroundColor = color
        configuration.titleLineBreakMode = .byTruncatingTail
        // Titles start after a fixed icon column so rows line up regardless of symbol width.
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 44, bottom: 8, trailing: 12)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = .systemFont(ofSize: 13)
            return attributes
        }
        result.configuration = configuration
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        icon.contentMode = .center
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.isUserInteractionEnabled = false
        result.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: result.leadingAnchor, constant: 12),
            icon.widthAnchor.constraint(equalToConstant: 22),
            icon.centerYAnchor.constraint(equalTo: result.centerYAnchor)
        ])
        result.configurationUpdateHandler = { button in icon.tintColor = button.isEnabled ? color : .tertiaryLabel }
        result.contentHorizontalAlignment = .leading
        result.accessibilityLabel = label ?? title
        result.toolTip = label ?? title
        result.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        result.addTarget(self, action: action, for: .touchUpInside)
        actionButtons[action] = result
        return result
    }

    private func popUpConfiguration() -> UIButton.Configuration {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "chevron.up.chevron.down")
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 4
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = .zero
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = .systemFont(ofSize: 13)
            return attributes
        }
        return configuration
    }

    /// Secondary explanatory text aligned with card content, like a grouped list footer.
    private func footer(_ label: UILabel) -> UIView {
        let stack = UIStackView(arrangedSubviews: [label])
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
        return stack
    }

    private func sectionHeader(_ title: String) -> UIButton {
        let header = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.image = UIImage(systemName: "chevron.down")
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)
        configuration.imagePlacement = .leading
        configuration.imagePadding = 6
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = .systemFont(ofSize: 12, weight: .semibold)
            return attributes
        }
        header.configuration = configuration
        header.contentHorizontalAlignment = .leading
        header.accessibilityIdentifier = "section"
        header.accessibilityLabel = title
        header.accessibilityTraits.insert(.header)
        return header
    }

    private func setSection(_ section: (header: UIButton, content: UIStackView), expanded: Bool) {
        section.content.isHidden = !expanded
        section.header.configuration?.image = UIImage(systemName: expanded ? "chevron.down" : "chevron.right")
        section.header.accessibilityValue = expanded ? "Expanded" : "Collapsed"
    }

    private func divider() -> UIView {
        let spacer = UIView()
        spacer.accessibilityIdentifier = "divider"
        spacer.heightAnchor.constraint(equalToConstant: 2).isActive = true
        return spacer
    }

    private func row(_ title: String, _ trailing: [UIView], expands: Bool = false) -> UIView {
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 13)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        let controls = UIStackView(arrangedSubviews: trailing)
        controls.spacing = 6
        controls.alignment = .center
        let stack = UIStackView(arrangedSubviews: expands ? [label, controls] : [label, UIView(), controls])
        stack.spacing = 12
        stack.alignment = .center
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        return stack
    }

    private func card(_ rows: [UIView]) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let separator = UIView()
                let line = UIView()
                line.backgroundColor = .separator
                line.translatesAutoresizingMaskIntoConstraints = false
                separator.addSubview(line)
                NSLayoutConstraint.activate([
                    separator.heightAnchor.constraint(equalToConstant: 0.5),
                    line.topAnchor.constraint(equalTo: separator.topAnchor),
                    line.bottomAnchor.constraint(equalTo: separator.bottomAnchor),
                    line.leadingAnchor.constraint(equalTo: separator.leadingAnchor, constant: 12),
                    line.trailingAnchor.constraint(equalTo: separator.trailingAnchor)
                ])
                stack.addArrangedSubview(separator)
            }
            stack.addArrangedSubview(row)
        }
        stack.backgroundColor = .quaternarySystemFill
        stack.layer.cornerRadius = 12
        stack.layer.cornerCurve = .continuous
        stack.clipsToBounds = true
        return stack
    }

    /// Section headers own the views after them up to the next divider or header; tapping a header collapses its content.
    private func tabStack(_ views: [UIView]) -> UIStackView {
        var arranged: [UIView] = []
        var body: UIStackView?
        for view in views {
            if let header = view as? UIButton, header.accessibilityIdentifier == "section" {
                let content = UIStackView()
                content.axis = .vertical
                content.spacing = 8
                let section = (header: header, content: content)
                sections.append(section)
                header.addAction(UIAction { [weak self] _ in self?.setSection(section, expanded: content.isHidden) }, for: .touchUpInside)
                arranged += [header, content]
                body = content
            } else if view.accessibilityIdentifier == "divider" {
                body = nil
                arranged.append(view)
            } else if let body {
                body.addArrangedSubview(view)
            } else {
                arranged.append(view)
            }
        }
        let stack = UIStackView(arrangedSubviews: arranged)
        stack.axis = .vertical
        stack.spacing = 8
        for (index, view) in arranged.enumerated() where view.accessibilityIdentifier == "divider" {
            stack.setCustomSpacing(12, after: view)
            if index > 0 { stack.setCustomSpacing(12, after: arranged[index - 1]) }
        }
        for view in arranged where view.accessibilityIdentifier == "section" { stack.setCustomSpacing(4, after: view) }
        return stack
    }

    /// Expands every section belonging to the former tab and scrolls it into view.
    private func showSidebarTab(_ tab: SidebarTab) {
        let container = sidebarTabViews[tab.rawValue]
        for section in sections where section.header.isDescendant(of: container) { setSection(section, expanded: true) }
        inspector.layoutIfNeeded()
        let maxOffset = max(0, inspectorScroll.contentSize.height - inspectorScroll.bounds.height)
        inspectorScroll.setContentOffset(CGPoint(x: 0, y: min(container.frame.minY, maxOffset)), animated: false)
    }

    @objc private func rigInspectorToggled() {
        sidebarVisible.toggle()
        if sidebarVisible, sheetDetent == .collapsed { sheetDetent = .medium }
        refresh()
        view.setNeedsLayout()
    }

    @objc private func showSidebarTapped() { setSidebarVisible(true) }
    @objc private func hideSidebarTapped() { setSidebarVisible(false) }

    /// Where the inspector goes when hidden: off the trailing edge beside the model, or down behind the tab bar as a sheet.
    private var sidebarAwayTransform: CGAffineTransform {
        let frame = sidebarGlass.frame
        if isSheet { return CGAffineTransform(translationX: 0, y: max(view.bounds.maxY - frame.minY, 0)) }
        let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        return CGAffineTransform(translationX: rtl ? -(frame.maxX + 20) : view.bounds.maxX - frame.minX + 20, y: 0)
    }

    private func setSidebarVisible(_ visible: Bool, velocity: CGFloat = 0) {
        guard visible != sidebarVisible || sidebarHiding else { return }
        let animated = view.window != nil && UIView.areAnimationsEnabled
        if visible {
            let start = sidebarGlass.isHidden ? nil : sidebarGlass.transform
            sidebarHiding = false
            sidebarVisible = true
            if sheetDetent == .collapsed { sheetDetent = .medium }
            sidebarGlass.transform = .identity
            refresh()
            view.setNeedsLayout()
            view.layoutIfNeeded()
            sidebarGlass.transform = start ?? (animated ? sidebarAwayTransform : .identity)
        } else {
            sidebarVisible = false
            sidebarHiding = animated
            refresh()
            view.setNeedsLayout()
        }
        guard animated else {
            sidebarGlass.transform = .identity
            sidebarGlass.isHidden = !visible
            view.layoutIfNeeded()
            return
        }
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: visible ? 0.86 : 1, initialSpringVelocity: velocity,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.sidebarGlass.transform = visible ? .identity : self.sidebarAwayTransform
            self.view.layoutIfNeeded()
        } completion: { _ in
            guard !visible, self.sidebarHiding, !self.sidebarVisible else { return }
            self.sidebarHiding = false
            self.sidebarGlass.isHidden = true
            self.sidebarGlass.transform = .identity
        }
    }

    /// Drags the inspector off its trailing edge on wide screens.
    @objc private func sidebarSwiped(_ gesture: UIPanGestureRecognizer) {
        let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let sign: CGFloat = rtl ? -1 : 1
        let offset = max(0, sign * gesture.translation(in: view).x)
        switch gesture.state {
        case .changed:
            sidebarGlass.transform = CGAffineTransform(translationX: sign * offset, y: 0)
        case .ended, .cancelled, .failed:
            let speed = sign * gesture.velocity(in: view).x
            if gesture.state == .ended && (offset > 100 || speed > 500) && speed > -100 {
                setSidebarVisible(false, velocity: min(max(speed, 0) / max(sidebarGlass.frame.width, 1), 8))
            } else {
                UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState]) { self.sidebarGlass.transform = .identity }
            }
        default: break
        }
    }

    // MARK: - Inspector sheet (narrow screens)

    private func setupSheet() {
        let bar = UIView()
        bar.backgroundColor = .tertiaryLabel
        bar.layer.cornerRadius = 2.5
        bar.isUserInteractionEnabled = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        sheetGrabber.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalToConstant: 36),
            bar.heightAnchor.constraint(equalToConstant: 5),
            bar.centerXAnchor.constraint(equalTo: sheetGrabber.centerXAnchor),
            bar.centerYAnchor.constraint(equalTo: sheetGrabber.centerYAnchor),
            sheetGrabber.heightAnchor.constraint(equalToConstant: 18)
        ])
        sheetGrabber.accessibilityLabel = "Resize Inspector"
        sheetGrabber.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setSheetDetent(self.sheetDetent == .medium ? .full : .medium)
        }, for: .touchUpInside)
        sheetPan.addTarget(self, action: #selector(sheetPanned(_:)))
        sheetPan.delegate = self
        sidebarGlass.addGestureRecognizer(sheetPan)
        sidebarSwipe.addTarget(self, action: #selector(sidebarSwiped(_:)))
        sidebarSwipe.delegate = self
        sidebarGlass.addGestureRecognizer(sidebarSwipe)
        inspectorScroll.panGestureRecognizer.require(toFail: sheetPan)
    }

    /// Room between the header and the tab bar.
    private var sheetFullHeight: CGFloat {
        max(0, tabBar.frame.minY - 8 - headerBar.frame.maxY - 4)
    }

    private func sheetHeight(for detent: SheetDetent) -> CGFloat {
        let joint = jointBar.isHidden || jointBar.superview !== sidebar ? 0
            : jointBar.systemLayoutSizeFitting(CGSize(width: max(sidebar.bounds.width, 200), height: 0),
                                               withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        // Keep the collapsed row clear of the home indicator.
        let collapsed = 4 + 18 + 46 + joint + 6
        let height: CGFloat = switch detent {
        case .collapsed: collapsed
        case .medium: max(collapsed, min(420, view.bounds.height * 0.5))
        case .full: .greatestFiniteMagnitude
        }
        return min(height, sheetFullHeight)
    }

    private func setSheetDetent(_ detent: SheetDetent, velocity: CGFloat = 0) {
        sheetDetent = detent
        sheetGrabber.accessibilityValue = detent == .full ? "Full height" : detent == .medium ? "Half height" : "Collapsed"
        guard isSheet else { return }
        view.setNeedsLayout()
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: velocity,
                       options: [.allowUserInteraction, .beginFromCurrentState]) { self.view.layoutIfNeeded() }
    }

    @objc private func sheetPanned(_ gesture: UIPanGestureRecognizer) {
        let range = sheetHeight(for: .collapsed)...max(sheetHeight(for: .collapsed), sheetHeight(for: .full))
        switch gesture.state {
        case .began:
            sheetDragStart = sheetHeight?.constant
        case .changed:
            guard let start = sheetDragStart else { return }
            let wanted = start - gesture.translation(in: view).y
            let limited = min(max(wanted, range.lowerBound), range.upperBound)
            // Resist past the top; below the lowest height the sheet follows the finger down and away.
            sheetHeight?.constant = wanted > limited ? limited + (wanted - limited) * 0.12 : limited
            sidebarGlass.transform = CGAffineTransform(translationX: 0, y: max(0, range.lowerBound - wanted))
            updateSheetOverlap()
        case .ended, .cancelled, .failed:
            guard sheetDragStart != nil else { return }
            sheetDragStart = nil
            let height = sheetHeight?.constant ?? 0
            let speed = -gesture.velocity(in: view).y
            let dropped = sidebarGlass.transform.ty
            let projected = height - dropped + speed * 0.18
            if gesture.state == .ended, dropped > 0 || height <= range.lowerBound + 1, projected < range.lowerBound - 50 {
                setSidebarVisible(false, velocity: min(abs(speed) / max(sidebarGlass.frame.height, 1), 8))
            } else {
                let target = SheetDetent.allCases.min { abs(sheetHeight(for: $0) - projected) < abs(sheetHeight(for: $1) - projected) } ?? .medium
                let distance = abs(sheetHeight(for: target) - height)
                setSheetDetent(target, velocity: distance > 1 ? min(abs(speed) / distance, 8) : 0)
                UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState]) { self.sidebarGlass.transform = .identity }
            }
            if refreshAfterSheetDrag {
                refreshAfterSheetDrag = false
                DispatchQueue.main.async { [weak self] in self?.refresh() }
            }
        default: break
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === sidebarSwipe {
            guard !isSheet, sidebarVisible, !sidebarHiding else { return false }
            let velocity = sidebarSwipe.velocity(in: view)
            let outward = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -velocity.x : velocity.x
            guard outward > 0, abs(velocity.x) > abs(velocity.y) * 1.5 else { return false }
            var touched = sidebarGlass.hitTest(sidebarSwipe.location(in: sidebarGlass), with: nil)
            while let item = touched, item !== sidebarGlass {
                if item is UISlider || item is UITextField { return false }
                touched = item.superview
            }
            return true
        }
        guard gestureRecognizer === sheetPan else { return true }
        guard isSheet else { return false }
        let velocity = sheetPan.velocity(in: view)
        guard abs(velocity.y) > abs(velocity.x) else { return false }
        let translation = sheetPan.translation(in: sidebarGlass), location = sheetPan.location(in: sidebarGlass)
        let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
        var touched = sidebarGlass.hitTest(start, with: nil)
        while let item = touched, item !== sidebarGlass {
            if item is UISlider || item === table { return false }
            touched = item.superview
        }
        guard inspectorScroll.convert(inspectorScroll.bounds, to: sidebarGlass).contains(start) else { return true }
        // From the content, behave like a system sheet: grow or shrink only while scrolled to the top.
        return inspectorScroll.contentOffset.y <= 0 && (velocity.y > 0 || sheetDetent != .full)
    }

    private func layoutSheet() {
        sheetGrabber.isHidden = !isSheet
        let symbol = isSheet ? "rectangle.bottomthird.inset.filled" : "sidebar.right"
        for action in [#selector(showSidebarTapped), #selector(hideSidebarTapped)] { actionButtons[action]?.configuration?.image = UIImage(systemName: symbol) }
        if sheetDragStart == nil {
            let height = sheetHeight(for: sheetDetent)
            if let sheetHeight, abs(sheetHeight.constant - height) > 0.5 { sheetHeight.constant = height }
            let sheetShown = isSheet && sidebarVisible
            let bar = max(view.bounds.maxY - tabBar.frame.minY, 0)
            let floating = jointBarGlass.isHidden ? 0 : jointBarGlass.bounds.height + 10
            let covered = bar + (sheetShown ? height + 8 : floating)
            let shown = 1 - pageProgress
            let bottom = covered * shown + (pageHidden + 24) * pageProgress
            errorBottom?.constant = -(bottom + 8)
            // At full height the model is hidden anyway, so keep its framing for when the sheet comes back down.
            if !sheetShown || sheetDetent != .full || pageProgress > 0 {
                let side = !isSheet && sidebarVisible ? max(view.bounds.maxX - sidebarGlass.frame.minX, 0) : 0
                let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
                viewport.framingInsets = UIEdgeInsets(top: topOverlay.frame.maxY, left: rtl ? side * shown : 0, bottom: bottom, right: rtl ? 0 : side * shown)
            }
        }
        updateSheetOverlap()
    }

    /// Fades the inspector's content as the sheet collapses.
    private func updateSheetOverlap() {
        if isSheet, let sheetSides, let sheetHeight {
            // The camera and clock column reaches about a third of the way down; narrow the sheet as it rises beside it.
            let top = tabBar.frame.minY - 8 - sheetHeight.constant
            let beside = min(max((view.bounds.height * 0.34 - top) / 60, 0), 1)
            let left = 8 + view.safeAreaInsets.left * beside, right = -8 - view.safeAreaInsets.right * beside
            if abs(sheetSides.left.constant - left) > 0.5 { sheetSides.left.constant = left }
            if abs(sheetSides.right.constant - right) > 0.5 { sheetSides.right.constant = right }
        }
        // Only the pinned rows fit while collapsed, so nothing should peek out below them.
        inspectorScroll.alpha = isSheet ? min(max(((sheetHeight?.constant ?? 0) - sheetHeight(for: .collapsed)) / 60, 0), 1) : 1
    }

    // MARK: - Joint bar

    private func setupJointBar() {
        jointBarTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        jointBarTitle.lineBreakMode = .byTruncatingTail
        jointBarTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (button, symbol, action) in [
            (jointBarReset, "arrow.counterclockwise", UIAction { [weak self] _ in self?.resetJoint() }),
            (jointBarMove, "move.3d", UIAction { [weak self] _ in
                guard let self else { return }
                if self.motors.isArmed { self.moveMotor() } else { self.toggleMoveAxis() }
            })
        ] {
            var configuration = UIButton.Configuration.gray()
            configuration.image = UIImage(systemName: symbol)
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            configuration.imagePadding = 4
            configuration.cornerStyle = .capsule
            configuration.baseForegroundColor = .label
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
            configuration.titleTextAttributesTransformer = Self.smallFont
            button.configuration = configuration
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.addAction(action, for: .touchUpInside)
        }
        jointBarReset.configuration?.title = "Reset"
        jointBarReset.accessibilityLabel = "Reset Joint"
        jointBarSlider.accessibilityLabel = "Joint position"
        jointBarSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.angle.value = self.jointBarSlider.value
            self.angleChanged()
        }, for: .valueChanged)
        jointBarValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        jointBarValue.textAlignment = .right
        jointBarValue.widthAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        jointBarValue.setContentCompressionResistancePriority(.required, for: .horizontal)
        let buttons = UIStackView(arrangedSubviews: [jointBarTitle, UIView(), jointBarReset, jointBarMove])
        buttons.alignment = .center
        buttons.spacing = 8
        let position = UIStackView(arrangedSubviews: [jointBarSlider, jointBarValue])
        position.alignment = .center
        position.spacing = 10
        jointBar.axis = .vertical
        jointBar.spacing = 4
        jointBar.isLayoutMarginsRelativeArrangement = true
        jointBar.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
        for item in [buttons, position] { jointBar.addArrangedSubview(item) }
        jointBarGlass.cornerConfiguration = .corners(radius: .fixed(22))
        jointBarGlass.translatesAutoresizingMaskIntoConstraints = false
        viewportHost.addSubview(jointBarGlass)
        let width = jointBarGlass.widthAnchor.constraint(equalToConstant: 460)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            jointBarGlass.centerXAnchor.constraint(equalTo: viewportHost.centerXAnchor),
            jointBarGlass.widthAnchor.constraint(lessThanOrEqualTo: viewportHost.widthAnchor, constant: -24),
            width
        ])
    }

    private func placeJointBar() {
        jointBarGlass.isHidden = sidebarVisible || jointBar.isHidden
        if sidebarVisible {
            guard jointBar.superview !== sidebar else { return }
            jointBar.removeFromSuperview()
            sidebar.insertArrangedSubview(jointBar, at: 2)
        } else if jointBar.superview !== jointBarGlass.contentView {
            jointBar.removeFromSuperview()
            jointBar.translatesAutoresizingMaskIntoConstraints = false
            let host = jointBarGlass.contentView
            host.addSubview(jointBar)
            NSLayoutConstraint.activate([
                jointBar.topAnchor.constraint(equalTo: host.topAnchor), jointBar.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                jointBar.leadingAnchor.constraint(equalTo: host.leadingAnchor), jointBar.trailingAnchor.constraint(equalTo: host.trailingAnchor)
            ])
        }
    }

    private func ancestry(of group: RobotRigGroup) -> [RobotRigGroup] {
        var chain: [RobotRigGroup] = []
        var current = document.groups.first { $0.id == group.parentID }
        while let item = current, chain.count < document.groups.count {
            chain.insert(item, at: 0)
            current = document.groups.first { $0.id == item.parentID }
        }
        return chain
    }

    private func displayName(_ group: RobotRigGroup) -> String {
        group.name.prefix(1).uppercased() + group.name.dropFirst()
    }

    private func updateHeader() {
        let message = status.text ?? ""
        if importing || importError != nil {
            headerSubtitle.text = message
        } else if !message.isEmpty {
            headerSubtitle.text = message
        } else {
            headerSubtitle.text = assetURL == nil ? "No model loaded" : "\(viewport.parts.count.formatted()) parts"
        }
    }

    private func updateAction(_ action: Selector, enabled: Bool, title: String? = nil) {
        guard let button = actionButtons[action] else { return }
        button.isEnabled = enabled
        if let title {
            if button.tag != Self.iconButtonTag { button.configuration?.title = title }
            button.accessibilityLabel = title
            button.toolTip = title
        }
    }

    private func deferViewportGesturesToBackSwipe() {
        guard let backSwipe else { return }
        for gesture in viewport.gestureRecognizers ?? [] where gesture !== backSwipe { gesture.require(toFail: backSwipe) }
    }

    private func attachViewport() {
        deferViewportGesturesToBackSwipe()
        viewport.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            viewport.topAnchor.constraint(equalTo: viewportHost.topAnchor), viewport.bottomAnchor.constraint(equalTo: viewportHost.bottomAnchor),
            viewport.leadingAnchor.constraint(equalTo: viewportHost.leadingAnchor), viewport.trailingAnchor.constraint(equalTo: viewportHost.trailingAnchor)
        ])
        viewport.onPick = { [weak self] part, triangle in
            guard let self else { return }
            self.picked(part: part, triangle: triangle)
        }
        viewport.onAxisMove = { [weak self] axis, state in self?.axisMoved(axis, state: state) }
        viewport.onIKDragBegan = { [weak self] in self?.ikDragAngles = self?.angles }
        viewport.onIKMove = { [weak self] target, state in self?.moveIK(target, state: state) }
        viewport.onJointPick = { [weak self] id in self?.jointPicked(id) }
        viewport.onArrowPick = { [weak self] id in self?.selectGroup(id) }
        viewport.onArrowDrag = { [weak self] id, delta, state in self?.arrowDragged(id, delta: delta, state: state) }
        viewport.onEmptyPick = { [weak self] in
            guard let self, !self.motors.isArmed, !self.importing else { return }
            if self.pendingJaws != nil {
                self.pickingAxis = false
                self.status.text = nil
                self.refresh()
                return
            }
            guard !self.pickingAxis, !self.pickingIK, !self.movingAxis else { return }
            self.selectGroup(nil)
        }
        viewport.hoverParts = { [weak self] part in
            guard let self, !self.motors.isArmed, !self.importing else { return [] }
            guard !self.movingAxis else { return [] }
            if self.pickingAxis && self.pendingJaws != nil { return [part] }
            if self.pickingAxis || self.pickingIK { return self.activeGroup?.parts.contains(part) == true ? [part] : [] }
            if let group = self.document.groups.first(where: { $0.parts.contains(part) }), group.id != self.activeGroupID { return group.parts }
            return [part]
        }
    }

    private func refresh() {
        if !sidebarHiding { sidebarGlass.isHidden = !sidebarVisible }
        showSidebarGlass.isHidden = sidebarVisible
        // A selected joint shows the joint bar there instead.
        breadcrumbBar.isHidden = sidebarVisible || activeGroup == nil || activeGroup?.axis != nil
        viewport.ikDragParts = activeGroup?.parts ?? []
        let targets = document.groups.filter { $0.ikHelper != nil }
        actionButtons[#selector(resetPose)]?.isEnabled = assetURL != nil && !importing
        actionButtons[#selector(toggleMirror)]?.configuration?.baseForegroundColor = mirroring ? .systemGreen : .label
        actionButtons[#selector(toggleMirror)]?.configuration?.title = mirroring ? "Stop" : "Mirror"
        actionButtons[#selector(isolateTapped)]?.configuration?.image = UIImage(systemName: isolated ? "eye.fill" : "eye")
        if motors.isArmed || importing || activeGroup == nil {
            ikTarget = nil
            pickingIK = false
        }
        viewport.onHelperPick = pickingIK ? { [weak self] part, point in self?.pickedIKHelper(part: part, point: point) } : nil
        if movingAxis && (activeGroup?.axis == nil || motors.isArmed || importing || pickingAxis) {
            movingAxis = false
            viewport.cancelAxisDrag()
        }
        groupButton.configuration?.title = activeGroup?.name ?? "No Active Group"
        groupButton.accessibilityLabel = "Active group: " + (activeGroup?.name ?? "None")
        groupButton.menu = UIMenu(children: [UIAction(title: "No Active Group", state: activeGroupID == nil ? .on : .off) { [weak self] _ in self?.selectGroup(nil) }] + document.groups.map { group in
            UIAction(title: group.name, state: group.id == activeGroupID ? .on : .off) { [weak self] _ in self?.selectGroup(group.id) }
        })
        viewport.update(document: document, angles: angles, selected: selected, isolated: isolated, colliding: collisionPartIDs, hidden: hiddenParts)
        if let target = ikTarget, let group = activeGroup, let endpoint = document.ikEndpoint(for: group.id, angles: angles) {
            viewport.showIK(target: target, endpoint: endpoint, parts: group.parts)
        } else if let pendingSurface {
            viewport.showAxis(pendingSurface.1.axis, surface: pendingSurface.1, partID: pendingSurface.0)
        } else {
            let transform = activeGroupID.flatMap { document.transforms(angles: angles)[$0] } ?? matrix_identity_float4x4
            viewport.showAxis(activeGroup?.axis, transform: transform, movable: movingAxis)
        }
        let limits = activeGroup.map { document.limits(for: $0) } ?? -180...180
        angle.minimumValue = limits.lowerBound
        angle.maximumValue = limits.upperBound
        angle.isEnabled = activeGroup?.axis != nil && !importing
        let measured = activeMotionSource.flatMap { angles[$0.id] } ?? 0
        if !motors.isArmed { angle.value = measured }
        let unit = activeGroup?.linear == nil ? "°" : " mm"
        angleLabel.text = motors.isArmed ? String(format: "%.2f%@\n→ %.2f%@", measured, unit, angle.value, unit) : String(format: "%.2f%@", measured, unit)
        angleLabel.accessibilityLabel = "Joint position in \(activeGroup?.linear == nil ? "degrees" : "millimeters"), tap to enter a value"
        jointBar.isHidden = activeGroup?.axis == nil
        placeJointBar()
        jointBarTitle.text = activeGroup.map(displayName)
        jointBarSlider.minimumValue = angle.minimumValue
        jointBarSlider.maximumValue = angle.maximumValue
        jointBarSlider.isEnabled = angle.isEnabled && !pickingAxis && !movingAxis && !pickingIK && (!mirroring || motors.isArmed)
        if !jointBarSlider.isTracking { jointBarSlider.value = angle.value }
        jointBarValue.text = (motors.isArmed ? "→ " : "") + String(format: "%.1f%@", angle.value, unit)
        let crumbs = ["Rig Groups"] + (activeGroup.map { ancestry(of: $0).map(\.name) + [$0.name] } ?? [])
        let breadcrumb = NSMutableAttributedString(string: crumbs.dropLast().map { $0 + "  ›  " }.joined())
        breadcrumb.append(NSAttributedString(string: crumbs.last ?? "", attributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: UIColor.label
        ]))
        breadcrumbLabel.attributedText = breadcrumb
        mode.selectedSegmentIndex = motors.isArmed ? 1 : 0
        let editable = !motors.isArmed && !importing && assetURL != nil
        let group = activeGroup
        motionKind.selectedSegmentIndex = group?.linear == nil ? 0 : 1
        motionKind.isEnabled = editable && group != nil && !pickingAxis
        let source = activeMotionSource
        let movementCost = source?.ikMovementCost ?? 1
        ikMovementCost.value = log10(movementCost)
        ikMovementCost.accessibilityValue = String(format: "%.2f", movementCost)
        ikMovementCost.isEnabled = editable && source?.axis != nil && !pickingAxis && !movingAxis && !pickingIK
        ikMovementCostLabel.text = String(format: "%.2f", movementCost)
        ikMovementCostLabel.textColor = ikMovementCost.isEnabled ? .label : .secondaryLabel
        ikMovementCostLabel.accessibilityLabel = String(format: "Movement cost %.2f", movementCost)
            + (group?.linear?.sourceID != nil ? ", Source: \(source?.name ?? "")" : "") + ", tap to enter a value"
        ikMovementCostLabel.isUserInteractionEnabled = ikMovementCost.isEnabled
        let opposing = source.flatMap { source in document.groups.first { $0.linear?.sourceID == source.id } }
        mechanismLabel.text = group?.linear == nil ? nil : (group?.linear?.sourceID != nil
            ? "Driven by: \(source?.name ?? "") / source travel (mm)"
            : (opposing.map { "Opposing jaw: \($0.name) / travel per jaw (mm)" } ?? "Single-axis travel (mm)"))
        updateAction(#selector(editTravel), enabled: editable && group?.linear != nil)
        updateAction(#selector(chooseOpposingJaw), enabled: editable && group?.linear != nil)
        mechanismLabel.isHidden = mechanismLabel.text == nil
        updateAction(#selector(editModelUnits), enabled: editable)
        let scale = document.millimetersPerModelUnit
        actionButtons[#selector(editModelUnits)]?.configuration?.title = scale == nil ? "Not Set" : (scale == 1000 ? "Meters" : (scale == 1 ? "Millimeters" : String(format: "%g mm/unit", scale!)))
        if motors.isArmed {
            viewportModeLabel.show("Live motor control", dot: .systemRed)
        } else if mirroring {
            viewportModeLabel.show("Mirroring the real robot's pose — preview only", dot: .systemGreen)
        }
        viewportModeLabel.isHidden = !motors.isArmed && !mirroring
        viewportHost.bringSubviewToFront(viewportModeLabel)
        viewportHost.bringSubviewToFront(jointBarGlass)
        viewportHost.bringSubviewToFront(errorBanner)
        updateLayoutConstraints()
        selectionLabel.text = group.map { "\(selected.count) of \($0.parts.count)" } ?? "\(selected.count)"
        let excluded = document.collisionExcludedPartIDs ?? []
        let selectedExcludedCount = selected.intersection(excluded).count
        let mixedCollisionSelection = selectedExcludedCount > 0 && selectedExcludedCount < selected.count
        collisionSelectionSwitch.isOn = !selected.isEmpty && selectedExcludedCount < selected.count
        collisionSelectionSwitch.isEnabled = editable && !selected.isEmpty && !pickingAxis && !movingAxis && !pickingIK
        let allSelectedExcluded = !selected.isEmpty && selectedExcludedCount == selected.count
        updateAction(#selector(toggleSelectedCollisionExclusion), enabled: collisionSelectionSwitch.isEnabled,
                 title: allSelectedExcluded ? "Include Selected" : "Exclude Selected")
        collisionSelectionSwitch.accessibilityValue = mixedCollisionSelection ? "Mixed" : (collisionSelectionSwitch.isOn ? "On" : "Off")
        collisionSelectionLabel.text = selected.isEmpty ? nil : (mixedCollisionSelection ? "Mixed: \(selectedExcludedCount) of \(selected.count) selected excluded" : (selectedExcludedCount == 0 ? "Selected parts included" : "Selected parts excluded"))
        collisionSelectionLabel.isHidden = selected.isEmpty
        excludedCountLabel.text = "\(excluded.count.formatted()) of \(partIDs.count.formatted())"
        excludedCountLabel.textColor = excluded.isEmpty ? .secondaryLabel : .systemOrange
        updateAction(#selector(selectCollisionExcluded), enabled: editable && !excluded.isEmpty)
        updateAction(#selector(includeAllCollisionParts), enabled: editable && !excluded.isEmpty)
        if pickingAxis {
            axisStateLabel.text = pendingJaws != nil ? "Pick a face whose normal is the jaw travel direction" : pendingSurface == nil
                ? "Selecting face on \(group?.name ?? "group")"
                : "Face selected: \(pendingSurface!.1.triangles.count) flat triangles. Axis awaiting confirmation."
            axisStateLabel.textColor = .systemOrange
        } else {
            let axisName = group?.linear == nil ? "Rotation axis" : "Travel axis"
            axisStateLabel.text = group == nil ? "No active group" : (group?.axis == nil ? "\(axisName) not set" : "\(axisName) set")
            axisStateLabel.textColor = group?.axis == nil ? .secondaryLabel : .systemGreen
        }
        updateAction(#selector(createGroup), enabled: editable && !selected.isEmpty && !pickingAxis)
        updateAction(#selector(deselectAllParts), enabled: canDeselectParts)
        updateAction(#selector(makeOpposingJaws), enabled: editable && !pickingAxis && !movingAxis && !pickingIK && jawUnits() != nil)
        updateAction(#selector(groupSettings), enabled: editable && group != nil && !pickingAxis)
        updateAction(#selector(assignSelection), enabled: editable && group != nil && !selected.isEmpty && !pickingAxis)
        updateAction(#selector(removeSelection), enabled: editable && group != nil && !selected.isEmpty && !pickingAxis)
        updateAction(#selector(setAxis), enabled: editable && (group?.parts.isEmpty == false || pendingJaws != nil),
                     title: pickingAxis ? "Cancel" : "Pick Face")
        updateAction(#selector(confirmAxis), enabled: editable && pendingSurface != nil)
        updateAction(#selector(flipAxis), enabled: editable && (pendingSurface != nil || group?.axis != nil))
        updateAction(#selector(editAxis), enabled: editable && group != nil && !pickingAxis)
        updateAction(#selector(toggleMoveAxis), enabled: editable && group?.axis != nil && !pickingAxis,
                 title: movingAxis ? "Done Moving Pivot" : "Move Pivot")
        jointBarReset.isEnabled = editable && !mirroring && !pickingAxis && !pickingIK
        jointBarMove.isEnabled = motors.isArmed ? !importing : editable && !pickingAxis
        let moveTitle = motors.isArmed ? "Move to Target" : movingAxis ? "Done" : "Move Pivot"
        if jointBarMove.configuration?.title != moveTitle { jointBarMove.configuration?.title = moveTitle }
        updateAction(#selector(bindMotor), enabled: editable && group != nil && !pickingAxis)
        let helper = group?.ikHelper
        let rootName = document.groups.first { $0.id == helper?.rootID }?.name ?? ""
        ikStateLabel.text = pickingIK ? "Selecting helper point on child" : (ikMessage ?? (helper == nil ? "No IK helper" : "\(group?.name ?? "") · Preview only"))
        if !excluded.isEmpty { ikStateLabel.text = (ikStateLabel.text ?? "") + " · \(excluded.count) parts excluded" }
        ikHelperValue.text = helper == nil ? "None" : "Placed"
        ikRootValue.text = rootName.isEmpty ? "None" : rootName
        updateAction(#selector(placeIKHelper), enabled: editable && group?.parts.isEmpty == false,
                 title: pickingIK ? "Cancel Placing Helper" : (helper == nil ? "Place Helper…" : "Move Helper…"))
        updateAction(#selector(editIKHelper), enabled: editable && group != nil)
        updateAction(#selector(chooseIKRoot), enabled: editable && helper != nil)
        let follow = document.targetFollowers().first { $0.jointID == group?.id }
        if helper == nil && follow != nil { ikStateLabel.text = "Following active IK target · Preview only" }
        targetFollowSwitch.isOn = follow != nil
        targetFollowSwitch.isEnabled = editable && group?.axis != nil && group?.linear == nil && !pickingAxis && !movingAxis && !pickingIK
        ikForwardValue.text = follow.map { String(format: "%.2g, %.2g, %.2g", $0.forward.x, $0.forward.y, $0.forward.z) } ?? "None"
        updateAction(#selector(chooseTargetFollowJoint), enabled: targetFollowSwitch.isEnabled)
        updateAction(#selector(toggleIK), enabled: editable && helper != nil,
                 title: ikTarget == nil ? "Drag IK Target" : "Done With IK")
        updateAction(#selector(removeIKHelper), enabled: editable && helper != nil)
        updateAction(#selector(editIKTargetSpacing), enabled: editable && targets.count > 1)
        ikSpacingValue.text = targets.count > 1
            ? String(format: "%g %@", document.effectiveIKTargetSpacing * (document.millimetersPerModelUnit ?? 1), document.millimetersPerModelUnit == nil ? "units" : "mm")
            : nil
        ikFootnote.text = helper == nil ? "Place an IK helper to set the chain root, forward direction and target."
            : (ikTarget == nil ? "Drag IK Target, then move the marker in the viewport. Preview only." : "Drag the marker in the viewport. Preview only — motors don't move.")
        updateAction(#selector(moveMotor), enabled: motors.isArmed && !importing)
        updateAction(#selector(stopMotor), enabled: motors.isArmed)
        updateAction(#selector(resetPreview), enabled: !viewport.parts.isEmpty && !importing)
        updateAction(#selector(undoTapped), enabled: editable && !undoStack.isEmpty)
        updateAction(#selector(redoTapped), enabled: editable && !redoStack.isEmpty)
        updateAction(#selector(isolateTapped), enabled: !viewport.parts.isEmpty && !importing, title: isolated ? "Show All Parts" : "Isolate Parts")
        angle.isEnabled = angle.isEnabled && !pickingAxis && !movingAxis && !pickingIK
        mode.isEnabled = !movingAxis && !pickingIK
        updateAction(#selector(toggleMirror), enabled: assetURL != nil && !importing, title: mirroring ? "Stop Mirroring" : "Mirror Robot")
        updateHeader()
        updateJointOverlay(editable: editable)
        reloadTree()
        // These steps happen in the 3D view, so uncover it.
        let usingViewport = pickingAxis || pickingIK || movingAxis
        if usingViewport, !wasUsingViewport, isSheet, sheetDetent == .full { setSheetDetent(.medium) }
        wasUsingViewport = usingViewport
        if let sheetHeight, sheetDragStart == nil, isSheet, abs(sheetHeight.constant - self.sheetHeight(for: sheetDetent)) > 0.5 { view.setNeedsLayout() }
    }

    private var rotationJoints: [RobotRigGroup] { document.groups.filter { $0.axis != nil && $0.linear == nil } }

    private func updateJointOverlay(editable: Bool) {
        viewport.jointPicking = editable && !pickingAxis && !movingAxis && !pickingIK
        let transforms = document.transforms(angles: angles)
        func pivot(_ group: RobotRigGroup) -> SIMD3<Float> {
            let point = (transforms[group.id] ?? matrix_identity_float4x4) * SIMD4(group.axis!.origin, 1)
            return SIMD3(point.x, point.y, point.z)
        }
        let joints = rotationJoints
        let markers = joints.map { ($0.id, pivot($0)) }
        let huds = joints.compactMap { group -> RobotModelSceneView.JointHUD? in
            guard let binding = group.motor else { return nil }
            let detail = motors.reading(servoID: binding.servoID).map { reading in
                String(format: "%.1f°", reading.degrees) + (reading.turns.map { " \($0)t" } ?? "")
            } ?? "no data"
            return RobotModelSceneView.JointHUD(id: group.id, pivot: pivot(group),
                                                title: "ID \(binding.servoID)" + (binding.reversed ? " ↺" : " ↻"),
                                                detail: detail, highlighted: group.id == activeGroupID)
        }
        viewport.showJoints(markers: markers, huds: huds)
        // Only the selected joint gets its direction arrow; one on every joint buries the model.
        viewport.showAxisArrows(ikTarget == nil ? [activeGroup].compactMap { $0 }.compactMap { group in
            let pending = pendingSurface?.1.axis
            guard let axis = pending ?? group.axis else { return nil }
            let reversed = document.motorBinding(for: group)?.reversed == true
            return RobotModelSceneView.AxisArrow(id: group.id, axis: axis,
                                                 sign: pending == nil ? document.couplingSign(for: group) * (reversed ? -1 : 1) : 1,
                                                 linear: group.linear != nil,
                                                 transform: pending == nil ? transforms[group.id] ?? matrix_identity_float4x4 : matrix_identity_float4x4,
                                                 highlighted: true)
        } : [])
        updateJointCard(editable: editable)
    }

    private func setupJointCard() {
        jointCard.axis = .vertical
        jointCard.spacing = 8
        jointCard.isLayoutMarginsRelativeArrangement = true
        jointCard.layoutMargins = UIEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
        jointCard.backgroundColor = UIColor(white: 0.11, alpha: 0.94)
        jointCard.layer.cornerRadius = 12
        jointCard.layer.cornerCurve = .continuous
        jointCard.layer.borderWidth = 0.5
        jointCard.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        jointCard.layer.shadowColor = UIColor.black.cgColor
        jointCard.layer.shadowOpacity = 0.35
        jointCard.layer.shadowRadius = 10
        jointCard.layer.shadowOffset = CGSize(width: 0, height: 4)
        jointCard.overrideUserInterfaceStyle = .dark
        jointCard.isHidden = true
        jointCardTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        jointCardTitle.textColor = .white
        var idConfiguration = UIButton.Configuration.plain()
        idConfiguration.image = UIImage(systemName: "chevron.down")
        idConfiguration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        idConfiguration.baseForegroundColor = .secondaryLabel
        idConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 10)
        jointCardID.configuration = idConfiguration
        jointCardID.showsMenuAsPrimaryAction = true
        jointCardID.accessibilityLabel = "Detected servos"
        jointCardID.toolTip = "Detected servos"
        jointCardID.setContentHuggingPriority(.required, for: .horizontal)
        jointCardField.placeholder = "Servo ID"
        jointCardField.keyboardType = .numberPad
        jointCardField.borderStyle = .none
        jointCardField.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
        jointCardField.accessibilityLabel = "Servo ID"
        jointCardField.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let clear = UIButton(type: .system)
        clear.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12)), for: .normal)
        clear.tintColor = .tertiaryLabel
        clear.accessibilityLabel = "Clear servo ID"
        clear.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        clear.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.jointCardField.text = ""
            if self.jointCardField.isFirstResponder { self.jointCardField.resignFirstResponder() } else { self.commitJointField() }
        }, for: .touchUpInside)
        jointCardField.rightView = clear
        jointCardField.rightViewMode = .always
        let done = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        done.items = [UIBarButtonItem(systemItem: .flexibleSpace),
                      UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.jointCardField.resignFirstResponder() })]
        jointCardField.inputAccessoryView = done
        jointCardField.addAction(UIAction { [weak self] _ in self?.commitJointField() }, for: .editingDidEnd)
        jointCardField.addAction(UIAction { _ in }, for: .editingDidEndOnExit)
        jointCardField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.jointCardField.rightView?.isHidden = self.jointCardField.text?.isEmpty != false && self.editingJoint?.motor == nil
        }, for: .editingChanged)
        let idRow = UIStackView(arrangedSubviews: [jointCardField, jointCardID])
        idRow.alignment = .center
        idRow.isLayoutMarginsRelativeArrangement = true
        idRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 0)
        idRow.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        idRow.layer.cornerRadius = 8
        idRow.layer.cornerCurve = .continuous
        jointCardDirection.accessibilityLabel = "Motor direction"
        jointCardDirection.selectedSegmentTintColor = UIColor.white.withAlphaComponent(0.16)
        jointCardDirection.backgroundColor = .clear
        jointCardDirection.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: UIColor.secondaryLabel], for: .normal)
        jointCardDirection.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: UIColor.white], for: .selected)
        jointCardDirection.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setJointMotor(reversed: self.jointCardDirection.selectedSegmentIndex == 1)
        }, for: .valueChanged)
        jointCardReading.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        jointCardReading.textColor = .secondaryLabel
        jointCardReading.textAlignment = .right
        jointCardDetails.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        jointCardDetails.textColor = .secondaryLabel
        jointCardDetails.numberOfLines = 0
        let header = UIStackView(arrangedSubviews: [jointCardTitle, jointCardReading])
        header.spacing = 8
        for view in [header, idRow, jointCardDirection, jointCardDetails] { jointCard.addArrangedSubview(view) }
        viewportHost.addSubview(jointCard)
    }

    private func commitJointField() {
        guard let group = editingJoint else { return }
        let text = jointCardField.text?.trimmingCharacters(in: .whitespaces) ?? ""
        if text.isEmpty {
            clearJointMotor()
        } else if let id = Int(text), (1...253).contains(id) {
            if id != group.motor?.servoID { setJointMotor(servoID: id) }
        } else {
            showError("Servo ID must be 1 to 253")
        }
        refresh()
    }

    private var editingJoint: RobotRigGroup? {
        rotationJoints.first { $0.id == editingJointID }
    }

    private func updateJointCard(editable: Bool) {
        if editingJointID != nil, !editable || pickingAxis || movingAxis || pickingIK
            || editingJointID != activeGroupID || editingJoint == nil {
            editingJointID = nil
        }
        guard let group = editingJoint else {
            jointCard.isHidden = true
            viewport.showJointEditor(nil, for: nil)
            return
        }
        let binding = group.motor
        let used = Set(document.groups.compactMap { $0.id == group.id ? nil : $0.motor?.servoID })
        jointCardTitle.text = group.name
        jointCardID.menu = UIMenu(title: motors.servoIDs.isEmpty ? "No servos detected" : "Detected Servos", children: motors.servoIDs.map { id in
            UIAction(title: "ID \(id)" + (used.contains(Int(id)) ? " (in use)" : ""), attributes: used.contains(Int(id)) ? .disabled : [],
                     state: binding?.servoID == Int(id) ? .on : .off) { [weak self] _ in self?.setJointMotor(servoID: Int(id)) }
        })
        if !jointCardField.isFirstResponder {
            jointCardField.text = binding.map { "\($0.servoID)" } ?? ""
            jointCardField.rightView?.isHidden = binding == nil
        }
        jointCardDirection.selectedSegmentIndex = binding?.reversed == true ? 1 : 0
        jointCardDirection.isEnabled = binding != nil
        jointCardReading.text = binding.map { binding in
            motors.reading(servoID: binding.servoID).map { String(format: "%.1f°", $0.degrees) + ($0.turns.map { " \($0)t" } ?? "") } ?? "no data"
        } ?? "unbound"
        jointCardDetails.text = binding.flatMap { jointCardDetailText(group, binding: $0) }
        jointCardDetails.isHidden = jointCardDetails.text == nil
        jointCard.bounds.size = jointCard.systemLayoutSizeFitting(CGSize(width: 220, height: 0),
                                                                  withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        jointCard.isHidden = false
        viewportHost.bringSubviewToFront(jointCard)
        viewport.showJointEditor(jointCard, for: group.id)
    }

    private func jointCardDetailText(_ group: RobotRigGroup, binding: RobotRigMotorBinding) -> String? {
        let (state, axis) = motors.telemetry(servoID: binding.servoID)
        guard state != nil || axis != nil else { return "No telemetry" }
        var lines: [String] = []
        if let joint = motors.measuredAngle(binding) {
            lines.append(String(format: "Joint    %.1f%@", joint, group.linear == nil ? "°" : " mm"))
        }
        if let axis, axis.isTracked {
            lines.append(String(format: "Motor    %.1f° (%dt)", axis.cumulativeDegrees, axis.fullTurns))
        }
        if let state { lines.append("Position \(state.position)") }
        // Raw ST3215 load: bit 10 is direction, low bits are 0.1% of stall torque.
        let load = axis.map { Double($0.load) / 10 }
            ?? state.map { Double(Int($0.load & 0x3FF) * ($0.load & 0x400 != 0 ? -1 : 1)) / 10 }
        if let load { lines.append(String(format: "Load     %.1f%%", load)) }
        if let state { lines.append(String(format: "Supply   %.1f V · %d°C", Double(state.voltage) / 10, state.temperature)) }
        var flags: [String] = []
        if let torque = state?.torqueEnabled { flags.append(torque ? "torque on" : "torque off") }
        if let percent = axis?.percent { flags.append(String(format: "travel %.0f%%", percent)) }
        if axis?.isMoving == true { flags.append("moving") }
        if axis?.isError == true { flags.append("tracking error") }
        if let error = state?.error, error != 0 { flags.append(String(format: "error 0x%02X", error)) }
        if !flags.isEmpty { lines.append(flags.joined(separator: " · ")) }
        return lines.joined(separator: "\n")
    }

    private func arrowDragged(_ id: UUID, delta: Float, state: UIGestureRecognizer.State) {
        guard let group = document.groups.first(where: { $0.id == id }), group.axis != nil, !motors.isArmed, !importing else { return }
        let source = document.motionSource(for: group)
        if arrowDragStart == nil {
            // Select without selectGroup, which would cancel the drag in progress.
            if activeGroupID != id {
                activeGroupID = id
                selected = group.parts
            }
            arrowDragStart = (source.id, angles[source.id] ?? 0, angles)
        }
        guard let start = arrowDragStart else { return }
        if state == .cancelled || state == .failed {
            angles = start.previous
            arrowDragStart = nil
            refresh()
            return
        }
        let travel = group.linear == nil ? delta : delta * (document.millimetersPerModelUnit ?? 1)
        let limits = document.limits(for: group)
        angles[source.id] = min(max(start.value + travel * document.couplingSign(for: group), limits.lowerBound), limits.upperBound)
        if state == .ended { arrowDragStart = nil }
        refresh()
    }

    private func jointPicked(_ id: UUID) {
        guard rotationJoints.contains(where: { $0.id == id }) else { return }
        if activeGroupID != id { selectGroup(id) }
        editingJointID = id
        refresh()
    }

    private func setJointMotor(servoID: Int? = nil, reversed: Bool? = nil) {
        guard let group = editingJoint else { return }
        let limits = document.limits(for: group)
        var binding = group.motor ?? RobotRigMotorBinding(servoID: servoID ?? 1, minimum: Double(limits.lowerBound), maximum: Double(limits.upperBound))
        if let servoID { binding.servoID = servoID }
        if let reversed { binding.reversed = reversed }
        binding.robotID = motors.robotIdentity() ?? binding.robotID
        guard binding != group.motor else { return }
        edit { draft in
            if let index = draft.groups.firstIndex(where: { $0.id == group.id }) { draft.groups[index].motor = binding }
        }
        refresh()
    }

    private func clearJointMotor() {
        guard let group = editingJoint, group.motor != nil else { return }
        edit { draft in
            if let index = draft.groups.firstIndex(where: { $0.id == group.id }) { draft.groups[index].motor = nil }
        }
    }

    @objc private func toggleMirror() {
        mirroring.toggle()
        if !mirroring && !motors.isArmed { angles.removeAll() }
        motorUpdate()
    }

    private func selectGroup(_ id: UUID?) {
        stopIK()
        viewport.cancelAxisDrag()
        movingAxis = false
        motors.disarm()
        activeGroupID = id
        selected = activeGroup?.parts ?? []
        if id == nil { isolated = false }
        pendingSurface = nil
        pickingAxis = false
        if activeGroup?.ikHelper != nil { toggleIK() }
        else { refresh() }
    }

    @objc private func deselectAllParts() {
        guard canDeselectParts else { return }
        stopIK()
        viewport.cancelAxisDrag()
        movingAxis = false
        selected.removeAll()
        pendingSurface = nil
        pickingAxis = false
        isolated = false
        refresh()
    }

    @objc private func toggleSelectedCollisionExclusion() {
        guard collisionSelectionSwitch.isEnabled else { return }
        let parts = selected
        let include = parts.allSatisfy { !document.checksCollision(for: $0) }
        edit { $0.setCollisionChecking(include, for: parts) }
    }

    @objc private func collisionSelectionChanged() {
        guard collisionSelectionSwitch.isEnabled else { refresh(); return }
        let parts = selected
        let enabled = collisionSelectionSwitch.isOn
        edit { $0.setCollisionChecking(enabled, for: parts) }
    }

    @objc private func selectCollisionExcluded() {
        guard !motors.isArmed, !importing else { return }
        deselectAllParts()
        selected = document.collisionExcludedPartIDs ?? []
        refresh()
    }

    @objc private func includeAllCollisionParts() {
        edit { $0.collisionExcludedPartIDs = nil }
    }

    private func edit(_ body: (inout RobotRigDocument) throws -> Void) {
        guard !motors.isArmed, !importing, let url = assetURL else { showError("Return to Preview before editing"); return }
        stopIK()
        viewport.cancelAxisDrag()
        do {
            var updated = document
            try body(&updated)
            try updated.validate(partIDs: partIDs)
            try saveRevision(updated, at: url)
            undoStack.append(document)
            if undoStack.count > 50 { undoStack.removeFirst() }
            redoStack.removeAll()
            document = updated
            angles.removeAll()
            pendingSurface = nil
            pickingAxis = false
            refresh()
            status.text = "Saved"
        } catch { showError(error.localizedDescription) }
    }

    @objc private func importTapped() {
        motors.disarm()
        importToken = UUID()
        importing = false
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType(filenameExtension: "glb") ?? .data, UTType(exportedAs: "me.syousif.robocar.document"),
                                                                                 UTType(filenameExtension: RobotModelArchive.fileExtension) ?? .data], asCopy: false)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        if RobotModelArchive.isDocument(url) {
            do {
                let selected = try RobotModelArchive.importFile(url, library: RobotModelStorage.library)
                load(url: try RobotModelStorage.library.assetURL(selected.document.assetHash), selectedRevision: selected)
            } catch { showImportError(error.localizedDescription) }
        } else { load(url: url) }
    }

    private func load(url: URL, selectedRevision: RobotModelRevision? = nil) {
        stopIK()
        viewport.cancelAxisDrag()
        movingAxis = false
        motors.disarm()
        importError = nil
        status.textColor = .label
        let token = UUID()
        importToken = token
        importing = true
        status.text = "Loading model..."
        do {
            let (local, hash) = try RobotModelStorage.stage(url)
            GLTFAsset.load(with: local, options: [:]) { [weak self] progress, state, asset, error, _ in
                DispatchQueue.main.async {
                    guard let self, self.importToken == token else { return }
                    if let error {
                        self.importing = false
                        self.showImportError(error.localizedDescription)
                        return
                    }
                    if state == .error {
                        self.importing = false
                        self.showImportError("GLB importer failed")
                        return
                    }
                    guard state == .complete, let asset else {
                        self.status.text = "Loading \(Int(progress * 100))%"
                        return
                    }
                    do {
                        let source = GLTFSCNSceneSource(asset: asset)
                        guard let scene = source.defaultScene else { throw RobotRigError.invalid("GLB has no default scene") }
                        let next = RobotModelSceneView()
                        next.framingInsets = self.viewport.framingInsets
                        try next.install(scene)
                        try RobotModelStorage.library.migrate()
                        let versions = RobotModelRevision.heads(try RobotModelStorage.library.revisions()).filter { $0.document.assetHash == hash }
                        let lastID = UserDefaults.standard.string(forKey: "RobotModel.lastRevision")
                        let chosen = selectedRevision ?? versions.first(where: { $0.id == lastID }) ?? versions.first
                        let saved = try chosen?.document ?? RobotModelStorage.loadDocument(at: local, hash: hash)
                        try saved.validate(partIDs: Set(next.parts.map(\.id)))
                        try RobotModelStorage.save(saved, at: local)
                        let opened = try chosen ?? RobotModelStorage.library.commit(saved, parent: nil,
                            name: url.deletingPathExtension().lastPathComponent, author: UIDevice.current.name)
                        self.revision = opened
                        UserDefaults.standard.set(opened.id, forKey: "RobotModel.lastRevision")
                        self.viewport.removeFromSuperview()
                        self.viewport = next
                        self.viewportHost.addSubview(next)
                        self.attachViewport()
                        self.document = saved
                        self.assetURL = local
                        self.selected.removeAll()
                        self.hiddenParts.removeAll()
                        self.resetTreeExpansion()
                        self.activeGroupID = nil
                        self.angles.removeAll()
                        self.undoStack.removeAll()
                        self.redoStack.removeAll()
                        self.pendingSurface = nil
                        self.pickingAxis = false
                        self.isolated = false
                        self.importing = false
                        self.status.text = "\(next.parts.count) parts"
                        self.refresh()
                    } catch { self.importing = false; self.showImportError(error.localizedDescription) }
                }
            }
        } catch { importing = false; showImportError(error.localizedDescription) }
    }

    private func picked(part: String, triangle: Int) {
        guard !motors.isArmed, !importing, !movingAxis, !pickingIK else { return }
        if ikTarget != nil {
            // While dragging a target, a tap can only switch to another group.
            if let group = document.groups.first(where: { $0.parts.contains(part) }), group.id != activeGroupID { selectGroup(group.id) }
            return
        }
        if pickingAxis, let jaws = pendingJaws {
            guard let mesh = viewport.parts.first(where: { $0.id == part })?.mesh else { return }
            do { createJaws(jaws, axis: try mesh.surface(at: triangle).axis) }
            catch { showError(error.localizedDescription) }
            return
        }
        if pickingAxis {
            guard activeGroup?.parts.contains(part) == true, let mesh = viewport.parts.first(where: { $0.id == part })?.mesh else {
                showError("Choose a face belonging to the selected group")
                return
            }
            do {
                let surface = try mesh.surface(at: triangle)
                pendingSurface = (part, surface)
                status.text = "\(surface.triangles.count) coplanar triangles selected"
            } catch { showError(error.localizedDescription) }
        } else if let group = document.groups.first(where: { $0.parts.contains(part) }), group.id != activeGroupID {
            if viewport.pickModifiers.isDisjoint(with: [.shift, .command]) {
                selectGroup(group.id)
                return
            }
            if group.parts.isSubset(of: selected) { selected.subtract(group.parts) } else { selected.formUnion(group.parts) }
        } else {
            if !selected.insert(part).inserted { selected.remove(part) }
        }
        refresh()
    }

    /// Splits the selection into jaws: each touched group counts once, each loose part counts on its own.
    private func jawUnits() -> [(groupID: UUID?, parts: Set<String>)]? {
        var units: [(groupID: UUID?, parts: Set<String>)] = []
        for part in selected.sorted() {
            if let group = document.groups.first(where: { $0.parts.contains(part) }) {
                if !units.contains(where: { $0.groupID == group.id }) { units.append((group.id, group.parts)) }
            } else {
                units.append((nil, [part]))
            }
        }
        return units.count == 2 ? units : nil
    }

    @objc private func makeOpposingJaws() {
        guard let units = jawUnits() else { showError("Select exactly two parts or groups to use as opposing jaws"); return }
        let start: (Float) -> Void = { [weak self] scale in
            guard let self else { return }
            self.prompt(title: "Jaw Travel (mm per jaw)", fields: [("Minimum mm", "0"), ("Maximum mm", "10")]) { [weak self] values in
                guard let self else { return }
                guard let minimum = Double(values[0]), let maximum = Double(values[1]), minimum <= 0, maximum >= 0, minimum < maximum else {
                    self.showError("Travel limits must contain zero, e.g. 0 to 10 mm")
                    return
                }
                self.stopIK()
                self.viewport.cancelAxisDrag()
                self.movingAxis = false
                self.pendingSurface = nil
                self.pickingAxis = true
                self.pendingJaws = (units, minimum, maximum, scale)
                self.status.text = "Pick a face whose normal is the jaw travel direction"
                self.refresh()
            }
        }
        if let scale = document.millimetersPerModelUnit { start(scale) } else { chooseModelUnits(start) }
    }

    private func createJaws(_ jaws: (units: [(groupID: UUID?, parts: Set<String>)], minimum: Double, maximum: Double, scale: Float), axis: RobotRigAxis) {
        var ids: [UUID] = []
        edit { draft in
            draft.version = 2
            draft.millimetersPerModelUnit = jaws.scale
            let groups = draft.groups
            let parent = jaws.units.compactMap { unit in unit.groupID.flatMap { id in groups.first { $0.id == id } } }.first?.parentID
            var names = Set(draft.groups.map { $0.name.lowercased() })
            for (offset, unit) in jaws.units.enumerated() {
                if let id = unit.groupID, let group = draft.groups.first(where: { $0.id == id }) {
                    Self.unlinkJaws(from: group, in: &draft)
                    ids.append(id)
                } else {
                    var name = offset == 0 ? "Jaw A" : "Jaw B"
                    var suffix = 2
                    while names.contains(name.lowercased()) { name = (offset == 0 ? "Jaw A " : "Jaw B ") + "\(suffix)"; suffix += 1 }
                    names.insert(name.lowercased())
                    let group = RobotRigGroup(name: name, parts: unit.parts, parentID: parent)
                    draft.groups.append(group)
                    ids.append(group.id)
                }
            }
            guard let sourceIndex = draft.groups.firstIndex(where: { $0.id == ids[0] }),
                  let followerIndex = draft.groups.firstIndex(where: { $0.id == ids[1] }) else { return }
            if draft.groups[sourceIndex].linear == nil { draft.groups[sourceIndex].motor = nil }
            draft.groups[sourceIndex].axis = axis
            draft.groups[sourceIndex].linear = RobotRigLinearMotion(minimum: jaws.minimum, maximum: jaws.maximum)
            draft.groups[followerIndex].axis = axis
            draft.groups[followerIndex].parentID = draft.groups[sourceIndex].parentID
            draft.groups[followerIndex].linear = RobotRigLinearMotion(minimum: jaws.minimum, maximum: jaws.maximum, sourceID: ids[0])
            draft.groups[followerIndex].motor = nil
        }
        guard let source = ids.first, document.groups.contains(where: { $0.id == source }) else { return }
        activeGroupID = source
        selected = activeGroup?.parts ?? []
        refresh()
        showSidebarTab(.motion)
        status.text = "Opposing jaws linked. Bind a motor to \(activeGroup?.name ?? "the source jaw"); use Flip if they move the wrong way."
    }

    @objc private func createGroup() {
        guard !selected.isEmpty else { showError("Select at least one part"); return }
        guard selected.isDisjoint(with: document.groups.reduce(into: Set<String>()) { $0.formUnion($1.parts) }) else {
            showError("Remove these parts from their current group first")
            return
        }
        prompt(title: "New Group", fields: [("Name", "")]) { [weak self] values in
            guard let self else { return }
            let group = RobotRigGroup(name: values[0].trimmingCharacters(in: .whitespacesAndNewlines), parts: self.selected)
            self.edit { $0.groups.append(group) }
            if self.document.groups.contains(where: { $0.id == group.id }) {
                self.activeGroupID = group.id
                self.pickingAxis = true
                self.refresh()
                self.showSidebarTab(.motion)
            }
        }
    }

    @objc private func assignSelection() {
        guard let id = activeGroupID else { return }
        let chosen = selected
        let transfer = document.groups.contains { $0.id != id && !$0.parts.isDisjoint(with: chosen) }
        let apply = { [weak self] in self?.edit { draft in
            for index in draft.groups.indices {
                if draft.groups[index].id == id { draft.groups[index].parts.formUnion(chosen) }
                else { draft.groups[index].parts.subtract(chosen) }
            }
        } }
        if transfer { confirm("Transfer Parts", message: "Move selected parts out of their current groups?", action: { apply() }) }
        else { apply() }
    }

    @objc private func removeSelection() {
        guard let id = activeGroupID else { return }
        let chosen = selected
        edit { draft in
            if let index = draft.groups.firstIndex(where: { $0.id == id }) { draft.groups[index].parts.subtract(chosen) }
        }
    }

    @objc private func groupSettings() {
        guard let group = activeGroup else { return }
        let menu = UIAlertController(title: group.name, message: nil, preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: "Rename", style: .default) { [weak self] _ in
            self?.prompt(title: "Rename Group", fields: [("Name", group.name)]) { values in
                self?.edit { draft in if let index = draft.groups.firstIndex(where: { $0.id == group.id }) { draft.groups[index].name = values[0] } }
            }
        })
        menu.addAction(UIAlertAction(title: "Parent Group", style: .default) { [weak self] _ in self?.chooseParent() })
        menu.addAction(UIAlertAction(title: "Delete Group", style: .destructive) { [weak self] _ in
            self?.edit { draft in
                Self.unlinkJaws(from: group, in: &draft)
                draft.groups.removeAll { $0.id == group.id }
                for index in draft.groups.indices where draft.groups[index].parentID == group.id { draft.groups[index].parentID = group.parentID }
                for index in draft.groups.indices where draft.groups[index].ikHelper?.rootID == group.id {
                    let rootID = group.parentID ?? draft.groups[index].id
                    draft.groups[index].ikHelper?.rootID = rootID
                }
            }
            self?.activeGroupID = nil
            self?.refresh()
        })
        menu.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        showSheet(menu)
    }

    private func chooseParent() {
        guard let group = activeGroup else { return }
        let menu = UIAlertController(title: "Parent Group", message: nil, preferredStyle: .actionSheet)
        func add(_ id: UUID?, _ name: String) {
            var test = document
            guard let index = test.groups.firstIndex(where: { $0.id == group.id }) else { return }
            test.groups[index].parentID = id
            guard (try? test.validate(partIDs: partIDs)) != nil else { return }
            menu.addAction(UIAlertAction(title: name, style: .default) { [weak self] _ in self?.edit { $0.groups[index].parentID = id } })
        }
        add(nil, "Model Root")
        for candidate in document.groups { add(candidate.id, candidate.name) }
        menu.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        showSheet(menu)
    }

    @objc private func setAxis() {
        guard !motors.isArmed, activeGroup != nil || pickingAxis else { return }
        stopIK()
        viewport.cancelAxisDrag()
        movingAxis = false
        angles.removeAll()
        pickingAxis.toggle()
        pendingSurface = nil
        status.text = pickingAxis ? "Select axis face" : nil
        refresh()
    }

    @objc private func confirmAxis() {
        guard let id = activeGroupID, let axis = pendingSurface?.1.axis else { return }
        edit { draft in if let index = draft.groups.firstIndex(where: { $0.id == id }) { draft.groups[index].axis = axis } }
    }

    @objc private func flipAxis() {
        if pendingSurface != nil {
            pendingSurface?.1.axis.direction *= -1
            refresh()
        } else if let id = activeGroupID {
            edit { draft in if let index = draft.groups.firstIndex(where: { $0.id == id }), let axis = draft.groups[index].axis {
                draft.groups[index].axis = RobotRigAxis(origin: axis.origin, direction: -axis.direction)
            } }
        }
    }

    @objc private func editAxis() {
        guard let group = activeGroup else { return }
        let axis = group.axis ?? RobotRigAxis(origin: .zero, direction: SIMD3(0, 1, 0))
        prompt(title: "Axis (Model Rest Coordinates)", fields: [
            ("Origin X", "\(axis.origin.x)"), ("Origin Y", "\(axis.origin.y)"), ("Origin Z", "\(axis.origin.z)"),
            ("Direction X", "\(axis.direction.x)"), ("Direction Y", "\(axis.direction.y)"), ("Direction Z", "\(axis.direction.z)")
        ]) { [weak self] values in
            let numbers = values.compactMap(Float.init)
            guard numbers.count == 6, numbers.allSatisfy(\.isFinite) else { self?.showError("Enter six finite numbers"); return }
            let direction = SIMD3(numbers[3], numbers[4], numbers[5])
            guard simd_length(direction) > 0.000001 else { self?.showError("Direction cannot be zero"); return }
            self?.edit { draft in if let index = draft.groups.firstIndex(where: { $0.id == group.id }) {
                draft.groups[index].axis = RobotRigAxis(origin: SIMD3(numbers[0], numbers[1], numbers[2]), direction: simd_normalize(direction))
            } }
        }
    }

    @objc private func toggleMoveAxis() {
        guard !motors.isArmed, !importing, activeGroup?.axis != nil, !pickingAxis else { return }
        stopIK()
        viewport.cancelAxisDrag()
        movingAxis.toggle()
        angles.removeAll()
        refresh()
    }

    private func axisMoved(_ axis: RobotRigAxis, state: UIGestureRecognizer.State) {
        guard movingAxis, !motors.isArmed, !importing, let id = activeGroupID else { return }
        if state == .ended {
            guard axis != activeGroup?.axis else { refresh(); return }
            edit { draft in
                if let index = draft.groups.firstIndex(where: { $0.id == id }) { draft.groups[index].axis = axis }
            }
            refresh()
        } else if state == .cancelled || state == .failed {
            refresh()
        } else {
            axisStateLabel.text = String(format: "Pivot X %.4f / Y %.4f / Z %.4f", axis.origin.x, axis.origin.y, axis.origin.z)
        }
    }

    @objc private func angleChanged() {
        guard let id = activeMotionSource?.id else { return }
        // Manual motion takes over from an active IK session.
        if ikTarget != nil { stopIK() }
        if !motors.isArmed { angles[id] = angle.value }
        refresh()
    }

    private static func unlinkJaws(from source: RobotRigGroup, in draft: inout RobotRigDocument) {
        for index in draft.groups.indices where draft.groups[index].linear?.sourceID == source.id {
            draft.groups[index].linear = RobotRigLinearMotion(minimum: source.linear?.minimum ?? 0, maximum: source.linear?.maximum ?? 10)
        }
    }

    @objc private func motionKindChanged() {
        guard let group = activeGroup, !motors.isArmed else { refresh(); return }
        let linear = motionKind.selectedSegmentIndex == 1
        refresh()
        guard linear != (group.linear != nil) else { return }
        if linear {
            guard group.axis != nil else { showError("Set a travel axis before selecting Linear"); return }
            if document.millimetersPerModelUnit == nil {
                chooseModelUnits { [weak self] scale in self?.configureLinear(group, scale: scale) }
            } else { configureLinear(group, scale: document.millimetersPerModelUnit!) }
        } else {
            confirm("Use Rotation", message: "This clears this group's motor calibration and unlinks any opposing jaw. Preview returns to rest.") { [weak self] in
                self?.edit { draft in
                    Self.unlinkJaws(from: group, in: &draft)
                    guard let index = draft.groups.firstIndex(where: { $0.id == group.id }) else { return }
                    draft.groups[index].linear = nil
                    draft.groups[index].motor = nil
                }
            }
        }
    }

    private func configureLinear(_ group: RobotRigGroup, scale: Float) {
        prompt(title: "Linear Travel (Clears Motor Binding)", fields: [("Minimum mm", "0"), ("Maximum mm", "10")]) { [weak self] values in
            guard let minimum = Double(values[0]), let maximum = Double(values[1]) else { self?.showError("Enter travel limits in millimeters"); return }
            self?.edit { draft in
                guard let index = draft.groups.firstIndex(where: { $0.id == group.id }) else { return }
                draft.version = 2
                draft.millimetersPerModelUnit = scale
                draft.groups[index].linear = RobotRigLinearMotion(minimum: minimum, maximum: maximum)
                draft.groups[index].motor = nil
            }
        }
    }

    @objc private func editTravel() {
        guard let source = activeMotionSource, let linear = source.linear else { return }
        prompt(title: "\(source.name): Travel Limits", fields: [("Minimum mm", "\(linear.minimum)"), ("Maximum mm", "\(linear.maximum)")]) { [weak self] values in
            guard let minimum = Double(values[0]), let maximum = Double(values[1]) else { self?.showError("Enter travel limits in millimeters"); return }
            self?.edit { draft in
                guard let index = draft.groups.firstIndex(where: { $0.id == source.id }) else { return }
                draft.groups[index].linear?.minimum = minimum
                draft.groups[index].linear?.maximum = maximum
            }
        }
    }

    @objc private func editModelUnits() {
        chooseModelUnits { [weak self] scale in self?.setModelUnits(scale) }
    }

    private func setModelUnits(_ scale: Float) {
        edit { $0.version = 2; $0.millimetersPerModelUnit = scale }
    }

    private func promptModelScale(_ completion: @escaping (Float) -> Void) {
        prompt(title: "Model Scale", fields: [("Millimeters per model unit", "\(document.millimetersPerModelUnit ?? 1)")]) { [weak self] values in
            guard let scale = Float(values[0]), scale.isFinite, scale > 0 else { self?.showError("Enter a positive finite scale"); return }
            completion(scale)
        }
    }

    private func chooseModelUnits(_ completion: @escaping (Float) -> Void) {
        let menu = UIAlertController(title: "Model Units", message: document.millimetersPerModelUnit.map { "Current: \($0) mm per model unit" }, preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: "Meters (GLB Standard)", style: .default) { _ in completion(1000) })
        menu.addAction(UIAlertAction(title: "Millimeters", style: .default) { _ in completion(1) })
        menu.addAction(UIAlertAction(title: "Custom Scale", style: .default) { [weak self] _ in self?.promptModelScale(completion) })
        menu.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        showSheet(menu)
    }

    @objc private func chooseOpposingJaw() {
        guard let source = activeMotionSource, let linear = source.linear else { return }
        let menu = UIAlertController(title: "\(source.name): Opposing Jaw", message: nil, preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: "None (Single Moving Group)", style: .default) { [weak self] _ in
            self?.edit { Self.unlinkJaws(from: source, in: &$0) }
        })
        for candidate in document.groups where candidate.id != source.id && candidate.parentID == source.parentID {
            guard let axis = candidate.axis, let sourceAxis = source.axis,
                  abs(simd_dot(axis.direction, sourceAxis.direction)) > 0.9999,
                  candidate.linear?.sourceID == nil || candidate.linear?.sourceID == source.id,
                  !document.groups.contains(where: { $0.linear?.sourceID == candidate.id }) else { continue }
            menu.addAction(UIAlertAction(title: candidate.name, style: .default) { [weak self] _ in
                self?.confirm("Link Opposing Jaw", message: "\(candidate.name) will move opposite \(source.name), using its motor and limits. Its separate motor binding will be removed.") {
                    self?.edit { draft in
                        Self.unlinkJaws(from: source, in: &draft)
                        guard let index = draft.groups.firstIndex(where: { $0.id == candidate.id }) else { return }
                        draft.groups[index].linear = RobotRigLinearMotion(minimum: linear.minimum, maximum: linear.maximum, sourceID: source.id)
                        draft.groups[index].motor = nil
                    }
                }
            })
        }
        menu.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        showSheet(menu)
    }

    @objc private func editIKTargetSpacing() {
        let mmPerUnit = document.millimetersPerModelUnit
        let current = document.effectiveIKTargetSpacing * (mmPerUnit ?? 1)
        prompt(title: "Minimum IK Target Spacing", fields: [(mmPerUnit == nil ? "Model units (blank = default)" : "Millimeters (blank = default)", String(format: "%g", current))]) { [weak self] values in
            let text = values[0].trimmingCharacters(in: .whitespaces)
            let spacing = text.isEmpty ? nil : Float(text).map { $0 / (mmPerUnit ?? 1) }
            guard text.isEmpty || spacing.map({ $0.isFinite && $0 >= 0 }) == true else { self?.showError("Enter a non-negative spacing"); return }
            self?.edit { draft in draft.ikTargetSpacing = spacing }
        }
    }

    @objc private func ikMovementCostChanged() {
        guard ikMovementCost.isEnabled, let source = activeMotionSource else { refresh(); return }
        let cost = (pow(Float(10), ikMovementCost.value) * 100).rounded() / 100
        setIKMovementCost(cost, for: source.id)
    }

    @objc private func enterIKMovementCost() {
        guard ikMovementCost.isEnabled, let source = activeMotionSource else { return }
        prompt(title: "\(source.name): IK Movement Cost", fields: [("Cost (0.1 - 100)", "\(source.ikMovementCost ?? 1)")]) { [weak self] values in
            guard let cost = Float(values[0]) else { self?.showError("Enter an IK movement cost between 0.1 and 100"); return }
            self?.setIKMovementCost(cost, for: source.id)
        }
    }

    private func setIKMovementCost(_ cost: Float, for sourceID: UUID) {
        guard let source = document.groups.first(where: { $0.id == sourceID }), cost != (source.ikMovementCost ?? 1) else { return }
        edit { draft in
            guard let index = draft.groups.firstIndex(where: { $0.id == sourceID }) else { return }
            draft.groups[index].ikMovementCost = cost == 1 ? nil : cost
        }
    }

    private func stopIK() {
        viewport.cancelAxisDrag()
        collisionGeneration = UUID()
        collisionPreparation?.cancel()
        collisionPreparation = nil
        collisionCheck?.cancel()
        collisionCheck = nil
        pendingIKMove = nil
        ikDisplayLink?.invalidate()
        ikDisplayLink = nil
        collisionPartIDs.removeAll()
        pickingIK = false
        ikTarget = nil
        ikBaseline = nil
        ikDragAngles = nil
        ikMessage = nil
    }

    private func defaultIKRoot(_ group: RobotRigGroup) -> UUID {
        var root = group
        while let parent = document.groups.first(where: { $0.id == root.parentID }) { root = parent }
        return root.id
    }

    private func revealIKControls() {
        showSidebarTab(.ik)
        view.layoutIfNeeded()
    }

    @objc private func placeIKHelper() {
        guard !motors.isArmed, !importing, activeGroup != nil else { return }
        let wasPicking = pickingIK
        stopIK()
        movingAxis = false
        pickingAxis = false
        pendingSurface = nil
        pickingIK = !wasPicking
        refresh()
        revealIKControls()
    }

    private func pickedIKHelper(part: String, point: SIMD3<Float>) {
        guard pickingIK, let group = activeGroup, group.parts.contains(part) else {
            showError("Choose a point on the active child group")
            return
        }
        saveIKHelper(point: point, group: group)
    }

    private func saveIKHelper(point: SIMD3<Float>, group: RobotRigGroup) {
        let helper = RobotRigIKHelper(point: point, rootID: group.ikHelper?.rootID ?? defaultIKRoot(group),
                                      targetFollow: group.ikHelper?.targetFollow)
        edit { draft in
            if let index = draft.groups.firstIndex(where: { $0.id == group.id }) { draft.groups[index].ikHelper = helper }
        }
    }

    @objc private func editIKHelper() {
        guard let group = activeGroup else { return }
        let point = group.ikHelper?.point ?? group.axis?.origin ?? .zero
        prompt(title: "IK Helper (Model Rest Coordinates)", fields: [("X", "\(point.x)"), ("Y", "\(point.y)"), ("Z", "\(point.z)")]) { [weak self] values in
            let numbers = values.compactMap(Float.init)
            guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else { self?.showError("Enter three finite coordinates"); return }
            self?.saveIKHelper(point: SIMD3(numbers[0], numbers[1], numbers[2]), group: group)
        }
    }

    @objc private func chooseIKRoot() {
        guard let group = activeGroup, group.ikHelper != nil else { return }
        let menu = UIAlertController(title: "IK Chain Root", message: nil, preferredStyle: .actionSheet)
        var current: RobotRigGroup? = group
        while let joint = current {
            let rootID = joint.id
            menu.addAction(UIAlertAction(title: joint.name, style: .default) { [weak self] _ in
                self?.edit { draft in
                    if let index = draft.groups.firstIndex(where: { $0.id == group.id }) { draft.groups[index].ikHelper?.rootID = rootID }
                }
            })
            current = document.groups.first { $0.id == joint.parentID }
        }
        menu.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        showSheet(menu)
    }

    @objc private func targetFollowChanged() {
        guard targetFollowSwitch.isEnabled, let joint = activeGroup else { refresh(); return }
        if targetFollowSwitch.isOn {
            chooseTargetForward(joint: joint)
        } else {
            setTargetFollow(nil, for: joint.id)
        }
        refresh()
    }

    @objc private func chooseTargetFollowJoint() {
        guard targetFollowSwitch.isEnabled, let joint = activeGroup else { return }
        chooseTargetForward(joint: joint)
    }

    private func chooseTargetForward(joint: RobotRigGroup) {
        let menu = UIAlertController(title: "\(joint.name): Forward (Model Rest)", message: nil, preferredStyle: .actionSheet)
        let directions: [(String, SIMD3<Float>)] = [
            ("+X", SIMD3(1, 0, 0)), ("-X", SIMD3(-1, 0, 0)),
            ("+Y", SIMD3(0, 1, 0)), ("-Y", SIMD3(0, -1, 0)),
            ("+Z", SIMD3(0, 0, 1)), ("-Z", SIMD3(0, 0, -1))
        ]
        for (name, direction) in directions where simd_length(simd_cross(joint.axis!.direction, direction)) > 0.0001 {
            menu.addAction(UIAlertAction(title: name, style: .default) { [weak self] _ in
                self?.setTargetFollow(RobotRigTargetFollow(jointID: joint.id, forward: direction), for: joint.id)
            })
        }
        menu.addAction(UIAlertAction(title: "Custom Direction", style: .default) { [weak self] _ in
            self?.prompt(title: "Forward Direction (Model Rest)", fields: [("X", "0"), ("Y", "0"), ("Z", "1")]) { [weak self] values in
                let numbers = values.compactMap(Float.init)
                guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else { self?.showError("Enter three finite values"); return }
                let forward = SIMD3(numbers[0], numbers[1], numbers[2])
                guard simd_length(forward).isFinite, simd_length(forward) > 0.000001 else { self?.showError("Forward direction must be nonzero"); return }
                self?.setTargetFollow(RobotRigTargetFollow(jointID: joint.id, forward: simd_normalize(forward)), for: joint.id)
            }
        })
        menu.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        showSheet(menu)
    }

    private func setTargetFollow(_ follow: RobotRigTargetFollow?, for jointID: UUID) {
        edit { draft in
            for index in draft.groups.indices {
                if draft.groups[index].ikHelper?.targetFollow?.jointID == jointID {
                    draft.groups[index].ikHelper?.targetFollow = nil
                }
                if draft.groups[index].id == jointID { draft.groups[index].targetFollowForward = follow?.forward }
            }
        }
    }

    @objc private func removeIKHelper() {
        guard let id = activeGroupID else { return }
        edit { draft in
            if let index = draft.groups.firstIndex(where: { $0.id == id }) { draft.groups[index].ikHelper = nil }
        }
    }

    @objc private func toggleIK() {
        guard !motors.isArmed, !importing, let group = activeGroup else { return }
        let wasActive = ikTarget != nil
        stopIK()
        movingAxis = false
        pickingAxis = false
        pendingSurface = nil
        if !wasActive {
            do {
                let chain = try document.ikChain(for: group.id)
                guard chain.contains(where: { $0.axis != nil }) else { throw RobotRigError.invalid("Set motion axes on the IK chain first") }
                var moving = Set(chain.filter { $0.axis != nil }.map { document.motionSource(for: $0).id.uuidString })
                moving.formUnion(document.targetFollowers().map { $0.jointID.uuidString })
                for _ in document.groups.indices {
                    for item in document.groups where item.parentID.map({ moving.contains($0.uuidString) }) == true || item.linear?.sourceID.map({ moving.contains($0.uuidString) }) == true {
                        moving.insert(item.id.uuidString)
                    }
                }
                let parts = viewport.parts.filter { document.checksCollision(for: $0.id) }.map { part in
                    RigCollisionWorld.Part(id: part.id, name: part.name,
                                           owner: document.groups.first { $0.parts.contains(part.id) }?.id.uuidString,
                                           vertices: part.mesh.triangles.flatMap { [$0.first, $0.second, $0.third] })
                }
                let joints = document.groups.compactMap { item in
                    item.axis.map { RigCollisionWorld.Joint(id: item.id.uuidString, parent: item.parentID?.uuidString, pivot: $0.origin, direction: $0.direction, isLinear: item.linear != nil) }
                }
                let movingIDs = moving
                collisionPreparation = Task.detached(priority: .userInitiated) {
                    RigCollisionWorld(parts: parts, joints: joints, moving: movingIDs)
                }
                ikTarget = document.ikEndpoint(for: group.id, angles: angles)
                ikBaseline = angles
            } catch { showError(error.localizedDescription) }
        }
        refresh()
    }

    private func moveIK(_ target: SIMD3<Float>, state: UIGestureRecognizer.State) {
        guard ikTarget != nil, !motors.isArmed, !importing else { return }
        if state == .cancelled || state == .failed {
            ikDisplayLink?.invalidate()
            ikDisplayLink = nil
            performIKMove(target, state: state)
            return
        }
        ikTarget = target
        pendingIKMove = (target, state)
        if ikDisplayLink == nil {
            let link = CADisplayLink(target: IKFrameTarget(self), selector: #selector(IKFrameTarget.tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            ikDisplayLink = link
        }
        ikDisplayLink?.isPaused = false
    }

    private func processIKFrame() {
        guard collisionCheck == nil, let pending = pendingIKMove else { return }
        pendingIKMove = nil
        ikDisplayLink?.isPaused = true
        performIKMove(pending.target, state: pending.state)
    }

    private func performIKMove(_ target: SIMD3<Float>, state: UIGestureRecognizer.State) {
        guard ikTarget != nil, !motors.isArmed, !importing, let group = activeGroup else { return }
        if state == .cancelled || state == .failed {
            collisionGeneration = UUID()
            collisionCheck?.cancel()
            collisionCheck = nil
            pendingIKMove = nil
            collisionPartIDs.removeAll()
            if let previous = ikDragAngles { angles = previous }
            ikDragAngles = nil
            ikTarget = document.ikEndpoint(for: group.id, angles: angles)
            ikMessage = nil
        } else {
            ikTarget = target
            if collisionCheck != nil {
                pendingIKMove = (target, state)
                return
            }
            do {
                let result = try document.solveIK(for: group.id, target: target, angles: angles, spacing: document.effectiveIKTargetSpacing, baseline: ikBaseline)
                guard let preparation = collisionPreparation else { return }
                let generation = UUID()
                collisionGeneration = generation
                let initial = angles
                let ids = Set(initial.keys).union(result.angles.keys)
                let travel = document.groups.filter { $0.linear?.sourceID == nil }.reduce(Float(0)) { total, joint in
                    total + abs((result.angles[joint.id] ?? 0) - (initial[joint.id] ?? 0)) / (joint.linear == nil ? 5 : 1)
                }
                let stepCount = Int(min(8, max(1, ceil(travel))))
                let samples = (0...stepCount).map { step in
                    Dictionary(uniqueKeysWithValues: ids.map { id in
                        (id, (initial[id] ?? 0) + ((result.angles[id] ?? 0) - (initial[id] ?? 0)) * Float(step) / Float(stepCount))
                    })
                }
                let poses = samples.map { sample in
                    Dictionary(uniqueKeysWithValues: document.transforms(angles: sample).map { ($0.key.uuidString, $0.value) })
                }
                ikMessage = "Checking mesh collisions"
                let worker = Task.detached(priority: .userInitiated) {
                    let world = await preparation.value
                    return world.check(poses: poses, measureOverlap: false)
                }
                collisionCheck = worker
                Task { [weak self] in
                    let outcome = await worker.value
                    guard let self, self.collisionGeneration == generation, self.ikTarget != nil,
                          !self.motors.isArmed, !self.importing else { return }
                                        self.collisionCheck = nil
                    self.angles = samples[outcome.accepted]
                    self.collisionPartIDs = Set(outcome.blockedParts)
                    let reached = result.reached && outcome.accepted == stepCount
                    let endpoint = self.document.ikEndpoint(for: group.id, angles: self.angles) ?? result.endpoint
                    self.ikMessage = String(format: "%@ / Distance %.4f", reached ? "Target reached" : "Target not reached", simd_distance(endpoint, target))
                    if let message = Self.collisionError(outcome, proposedSamples: samples.count - 1) {
                        self.ikMessage = (self.ikMessage ?? "") + " / " + message
                        self.showError(message)
                    }
                    self.refresh()
                    if self.pendingIKMove != nil {
                        self.ikDisplayLink?.isPaused = false
                        return
                    }
                    if state == .ended { self.ikDragAngles = nil }
                }
            } catch { showError(error.localizedDescription) }
        }
        refresh()
    }

    @objc private func enterAngle() {
        guard activeGroup?.axis != nil, !motors.isArmed, !movingAxis, !pickingIK else { return }
        prompt(title: "Preview Position", fields: [(activeGroup?.linear == nil ? "Degrees" : "Source travel mm", "\(angle.value)")]) { [weak self] values in
            guard let self, let degrees = Float(values[0]), degrees.isFinite,
                  degrees >= self.angle.minimumValue, degrees <= self.angle.maximumValue else { self?.showError("Position exceeds joint limits"); return }
            self.angle.value = degrees
            self.angleChanged()
        }
    }

    @objc private func resetPreview() {
        stopIK()
        viewport.cancelAxisDrag()
        movingAxis = false
        motors.disarm()
        angles.removeAll()
        pendingSurface = nil
        pickingAxis = false
        refresh()
    }

    @objc private func modeChanged() {
        guard mode.selectedSegmentIndex == 1 else { motors.disarm(); refresh(); return }
        mode.selectedSegmentIndex = 0
        guard let group = activeGroup, group.axis != nil, let binding = activeMotorBinding else { showError("Set an axis and bind a motor first"); return }
        confirm("Enable Live Control", message: "Confirm the motor ID, rest offset, direction, calibration and limits match the robot. For linear motion, verify model units and mm per motor revolution. Live motion is not collision checked. Clear its travel and keep a physical stop accessible.") { [weak self] in
            guard let self else { return }
            do {
                self.stopIK()
                try self.motors.arm(binding)
                self.pendingSurface = nil
                self.pickingAxis = false
                self.angle.value = Float(self.motors.measuredAngle(binding) ?? 0)
                self.motorUpdate()
            } catch { self.showError(error.localizedDescription) }
        }
    }

    @objc private func bindMotor() {
        guard let group = activeMotionSource, !motors.isArmed else { return }
        let menu = UIAlertController(title: "Motor Binding", message: nil, preferredStyle: .actionSheet)
        for motorMode in RobotRigMotorBinding.Mode.allCases {
            menu.addAction(UIAlertAction(title: motorMode == .multiTurn ? "Tracked Multi-Turn" : "Position (Preview Only)", style: .default) { [weak self] _ in self?.editBinding(group: group, motorMode: motorMode) })
        }
        menu.addAction(UIAlertAction(title: "Remove Binding", style: .destructive) { [weak self] _ in
            self?.edit { draft in if let index = draft.groups.firstIndex(where: { $0.id == group.id }) { draft.groups[index].motor = nil } }
        })
        menu.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        showSheet(menu)
    }

    private func editBinding(group: RobotRigGroup, motorMode: RobotRigMotorBinding.Mode) {
        let binding = document.motorBinding(for: group) ?? RobotRigMotorBinding(servoID: Int(motors.servoIDs.first ?? 1), mode: motorMode, ratio: group.linear == nil ? 1 : 180, offset: motorMode == .position ? 180 : 0)
        let linear = group.linear
        let limits = document.limits(for: group)
        prompt(title: "Motor Calibration", fields: [
            ("Servo ID", "\(binding.servoID)"), ("Direction (+1 or -1)", binding.reversed ? "-1" : "1"),
            (linear == nil ? "Motor / joint ratio" : "mm per motor revolution", "\(linear == nil ? binding.ratio : 360 / binding.ratio)"), ("Motor degrees at rest", "\(binding.offset)"),
            (linear == nil ? "Joint minimum degrees" : "Minimum travel mm", "\(limits.lowerBound)"), (linear == nil ? "Joint maximum degrees" : "Maximum travel mm", "\(limits.upperBound)")
        ]) { [weak self] values in
            guard let id = Int(values[0]), let sign = Int(values[1]), [-1, 1].contains(sign),
                  let ratio = Double(values[2]), let offset = Double(values[3]), let lower = Double(values[4]), let upper = Double(values[5]) else {
                self?.showError("Invalid motor calibration values"); return
            }
            let updated = RobotRigMotorBinding(servoID: id, mode: motorMode, reversed: sign == -1, ratio: linear == nil ? ratio : 360 / ratio, offset: offset, minimum: lower, maximum: upper, robotID: self?.motors.robotIdentity())
            self?.edit { draft in if let index = draft.groups.firstIndex(where: { $0.id == group.id }) {
                draft.groups[index].motor = updated
                draft.groups[index].linear?.minimum = lower
                draft.groups[index].linear?.maximum = upper
            } }
        }
    }

    @objc private func moveMotor() {
        guard let binding = activeMotorBinding else { return }
        do { try motors.move(binding, to: Double(angle.value)); status.text = "Target sent" }
        catch { showError(error.localizedDescription) }
    }

    @objc private func stopMotor() { motors.disarm(); refresh() }

    private func motorUpdate() {
        if motors.isArmed || (mirroring && ikTarget == nil && !movingAxis && !pickingAxis) {
            for group in document.groups where group.linear?.sourceID == nil {
                if let binding = document.motorBinding(for: group), let measured = motors.measuredAngle(binding) { angles[group.id] = Float(measured) }
            }
        }
        if !importing, importError == nil, let message = motors.status { status.text = message == "Preview" ? nil : message }
        // A full refresh several times a second would stutter the sheet under the finger.
        if sheetDragStart != nil { refreshAfterSheetDrag = true } else { refresh() }
    }

    @objc private func frameTapped() { viewport.cancelAxisDrag(); viewport.frameAll() }
    @objc private func isolateTapped() { isolated.toggle(); refresh() }
    @objc private func closeTapped() { importToken = UUID(); motors.setActive(false); PanelPresentation.close(self) }
    @objc private func undoTapped() { restoreHistory(undo: true) }
    @objc private func redoTapped() { restoreHistory(undo: false) }

    private func restoreHistory(undo: Bool) {
        guard !motors.isArmed, !importing, let url = assetURL, let restored = undo ? undoStack.last : redoStack.last else { return }
        stopIK()
        viewport.cancelAxisDrag()
        do {
            try restored.validate(partIDs: partIDs)
            try saveRevision(restored, at: url)
            if undo { undoStack.removeLast(); redoStack.append(document) }
            else { redoStack.removeLast(); undoStack.append(document) }
            document = restored
            angles.removeAll()
            pendingSurface = nil
            pickingAxis = false
            refresh()
        } catch { showError(error.localizedDescription) }
    }

    private func saveRevision(_ updated: RobotRigDocument, at url: URL) throws {
        if RobotModelRevision.validID(updated.assetHash) {
            revision = try RobotModelStorage.library.commit(updated, parent: revision,
                name: revision.map(RobotModelStorage.library.displayName) ?? "Model", author: UIDevice.current.name)
            UserDefaults.standard.set(revision?.id, forKey: "RobotModel.lastRevision")
        }
        try RobotModelStorage.save(updated, at: url)
    }

    @objc private func libraryChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.importing else { return }
            self.status.text = "Model library updated"
        }
    }

    #if targetEnvironment(macCatalyst)
    private func saveModelFile() {
        guard let revision, !importing else { return }
        do {
            let url = try RobotModelArchive.export(revision, library: RobotModelStorage.library)
            present(UIDocumentPickerViewController(forExporting: [url], asCopy: true), animated: true)
        } catch { showError(error.localizedDescription) }
    }
    #endif

    @objc private func shareModel() {
        guard let revision, !importing else { return }
        do {
            let url = try RobotModelArchive.export(revision, library: RobotModelStorage.library)
            let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            share.popoverPresentationController?.sourceView = actionButtons[#selector(shareModel)] ?? view
            #if !targetEnvironment(macCatalyst)
            share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            #endif // Mac services read the file after the menu closes; the temporary folder is cleaned up by the system.
            present(share, animated: true)
        } catch { showError(error.localizedDescription) }
    }

    @objc private func libraryTapped() {
        guard !importing else { return }
        motors.disarm()
        let panel = RobotModelLibraryViewController.panel(library: RobotModelStorage.library, currentRevisionID: { [weak self] in self?.revision?.id },
            onOpen: { [weak self] version in
                guard let self else { return }
                do { self.load(url: try RobotModelStorage.library.assetURL(version.document.assetHash), selectedRevision: version) }
                catch { self.showError(error.localizedDescription) }
            },
            onDelete: { [weak self] _ in
                guard let self, let open = self.revision,
                      (try? RobotModelStorage.library.revisions().contains { $0.id == open.id }) != true else { return }
                self.unloadModel()
            })
        #if targetEnvironment(macCatalyst)
        if let scene = view.window?.windowScene {
            PanelWindows.shared.open(.library, from: scene) { panel }
            return
        }
        #endif
        panel.modalPresentationStyle = .formSheet
        panel.sheetPresentationController?.detents = [.medium(), .large()]
        panel.sheetPresentationController?.prefersGrabberVisible = true
        present(panel, animated: true)
    }

    private func unloadModel() {
        stopIK()
        viewport.cancelAxisDrag()
        movingAxis = false
        motors.disarm()
        importToken = UUID()
        importing = false
        UserDefaults.standard.removeObject(forKey: "RobotModel.lastAsset")
        UserDefaults.standard.removeObject(forKey: "RobotModel.lastRevision")
        viewport.removeFromSuperview()
        viewport = RobotModelSceneView()
        viewportHost.addSubview(viewport)
        attachViewport()
        document = RobotRigDocument(assetHash: "")
        revision = nil
        assetURL = nil
        selected.removeAll()
        resetTreeExpansion()
        activeGroupID = nil
        angles.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        pendingSurface = nil
        pickingAxis = false
        isolated = false
        status.text = "No model loaded"
        refresh()
    }

    private func prompt(title: String, fields: [(String, String)], action: @escaping ([String]) -> Void) {
        guard !motors.isArmed else { return }
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        for (label, value) in fields {
            alert.addTextField { field in field.placeholder = label; field.accessibilityLabel = label; field.text = value; field.autocorrectionType = .no }
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { _ in action(alert.textFields?.map { $0.text ?? "" } ?? []) })
        present(alert, animated: true)
    }

    private func confirm(_ title: String, message: String, action: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Confirm", style: .default) { _ in action() })
        present(alert, animated: true)
    }

    private func showSheet(_ alert: UIAlertController) {
        alert.popoverPresentationController?.sourceView = view
        alert.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        alert.popoverPresentationController?.permittedArrowDirections = []
        present(alert, animated: true)
    }

    private static func collisionError(_ outcome: RigCollisionWorld.Outcome, proposedSamples: Int) -> String? {
        outcome.accepted < proposedSamples || !outcome.blockedParts.isEmpty ? outcome.message : nil
    }

    private func showError(_ message: String) {
        let announce = errorBanner.isHidden || errorLabel.text != message
        errorTimer?.invalidate()
        errorLabel.text = message
        errorBanner.accessibilityLabel = message
        errorBanner.isHidden = false
        viewportHost.bringSubviewToFront(errorBanner)
        errorDeadline = Date().addingTimeInterval(20)
        errorTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.expireError(at: Date()) }
        }
        if announce { UIAccessibility.post(notification: .announcement, argument: message) }
    }

    private func expireError(at date: Date) {
        guard let deadline = errorDeadline, date >= deadline else { return }
        hideError()
    }

    @objc private func hideError() {
        errorTimer?.invalidate()
        errorTimer = nil
        errorDeadline = nil
        errorBanner.isHidden = true
    }

    @objc private func dismissAccessibleError() -> Bool {
        hideError()
        return true
    }

    private func showImportError(_ message: String) {
        importError = message
        showError(message)
        if presentedViewController == nil {
            let alert = UIAlertController(title: "Could Not Open Model", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    private func resetTreeExpansion() {
        displayedTreeState = nil
        collapsedNodes.removeAll()
        func collapse(_ node: RobotModelSceneView.ModelNode) {
            collapsedNodes.insert("model/\(node.id)")
            node.children.forEach(collapse)
        }
        viewport.modelHierarchy?.children.forEach(collapse)
    }

    private func reloadTree() {
        let state = TreeState(viewportID: ObjectIdentifier(viewport), document: document,
                              query: search.text ?? "", collapsed: collapsedNodes, selected: selected,
                              activeGroupID: activeGroupID, editable: canEditTree)
        guard state != displayedTreeState else { return }
        displayedTreeState = state
        let parts = Dictionary(uniqueKeysWithValues: viewport.parts.map { ($0.id, $0.name) })
        func leaves(_ ids: Set<String>, prefix: String) -> [TreeNode] {
            ids.sorted().map { TreeNode(id: "\(prefix)/\($0)", name: parts[$0] ?? $0, parts: [$0]) }
        }
        func modelNode(_ node: RobotModelSceneView.ModelNode) -> TreeNode {
            TreeNode(id: "model/\(node.id)", name: node.name, parts: node.allParts,
                     children: node.children.map(modelNode) + leaves(node.parts, prefix: "source"))
        }
        func groupNode(_ group: RobotRigGroup) -> TreeNode {
            let children = document.groups.filter { $0.parentID == group.id }.map(groupNode)
            return TreeNode(id: "group/\(group.id)", name: group.name,
                            parts: children.reduce(into: group.parts) { $0.formUnion($1.parts) }, groupID: group.id,
                            children: children + leaves(group.parts, prefix: "rig"))
        }
        let assigned = document.groups.reduce(into: Set<String>()) { $0.formUnion($1.parts) }
        let groups = TreeNode(id: "groups", name: "Rig Groups", parts: assigned, children:
            document.groups.filter { $0.parentID == nil }.map(groupNode))
        let roots = [groups] + (viewport.modelHierarchy.map { [modelNode($0)] } ?? [])
        let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ node: TreeNode) -> Bool {
            node.name.localizedCaseInsensitiveContains(query) || node.children.contains(where: matches)
        }
        treeRows.removeAll(keepingCapacity: true)
        func append(_ node: TreeNode, depth: Int, ancestorMatches: Bool) {
            let ownMatch = !query.isEmpty && node.name.localizedCaseInsensitiveContains(query)
            guard query.isEmpty || ancestorMatches || matches(node) else { return }
            treeRows.append(TreeRow(node: node, depth: depth))
            if !query.isEmpty || !collapsedNodes.contains(node.id) {
                for child in node.children { append(child, depth: depth + 1, ancestorMatches: ancestorMatches || ownMatch) }
            }
        }
        for root in roots { append(root, depth: 0, ancestorMatches: false) }
        table.reloadData()
    }

    private func toggleTreeNode(_ id: String) {
        if !collapsedNodes.insert(id).inserted { collapsedNodes.remove(id) }
        reloadTree()
    }

    private func selectTreeNode(_ node: TreeNode) {
        guard canEditTree || (ikTarget != nil && !motors.isArmed && !importing) else { return }
        if let groupID = node.groupID,
           ikTarget != nil || document.groups.first(where: { $0.id == groupID })?.ikHelper != nil {
            selectGroup(groupID)
            return
        }
        guard canEditTree else { return }
        if let groupID = node.groupID { activeGroupID = groupID }
        if !node.parts.isEmpty && node.parts.isSubset(of: selected) { selected.subtract(node.parts) }
        else { selected.formUnion(node.parts) }
        refresh()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { treeRows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = treeRows[indexPath.row]
        let node = row.node
        let cell = tableView.dequeueReusableCell(withIdentifier: "tree", for: indexPath) as! TreeCell
        let active = node.groupID != nil && node.groupID == activeGroupID
        let selectedCount = node.parts.intersection(selected).count
        let expandable = !node.children.isEmpty
        let expanded = !(search.text ?? "").isEmpty || !collapsedNodes.contains(node.id)
        cell.leading.constant = 4 + CGFloat(min(row.depth, 8)) * 14
        cell.name.text = node.name
        cell.name.font = .systemFont(ofSize: 13, weight: active || node.id == "groups" ? .semibold : .regular)
        cell.name.textColor = active ? .white : .label
        cell.icon.isHidden = expandable
        cell.icon.tintColor = active ? .white : .secondaryLabel
        cell.disclosure.isHidden = !expandable
        cell.disclosure.configuration?.image = UIImage(systemName: expanded ? "chevron.down" : "chevron.right")
        cell.disclosure.configuration?.baseForegroundColor = active ? .white : .secondaryLabel
        cell.disclosure.accessibilityLabel = "\(expanded ? "Collapse" : "Expand") \(node.name)"
        cell.disclosure.toolTip = cell.disclosure.accessibilityLabel
        cell.disclosure.isEnabled = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        cell.onToggle = { [weak self] in self?.toggleTreeNode(node.id) }
        cell.count.text = expandable || node.parts.count != 1 ? node.parts.count.formatted() : nil
        cell.count.textColor = active ? .white : .secondaryLabel
        cell.count.sizeToFit()
        let hidden = !node.parts.isEmpty && node.parts.isSubset(of: hiddenParts)
        cell.contentView.alpha = hidden ? 0.45 : 1
        cell.icon.image = UIImage(systemName: hidden ? "eye.slash" : "cube")
        var background = UIBackgroundConfiguration.clear()
        background.cornerRadius = 6
        background.backgroundInsets = NSDirectionalEdgeInsets(top: 1, leading: 4, bottom: 1, trailing: 4)
        let hovered = node.id == hoveredTreeNodeID
        background.backgroundColor = active ? (hovered ? UIColor.systemBlue.withAlphaComponent(0.85) : .systemBlue)
            : (selectedCount == 0 ? (hovered ? UIColor.label.withAlphaComponent(0.08) : .clear)
               : UIColor.systemBlue.withAlphaComponent((selectedCount == node.parts.count ? 0.25 : 0.12) + (hovered ? 0.1 : 0)))
        cell.backgroundConfiguration = background
        cell.accessibilityLabel = node.name
        cell.accessibilityValue = (selectedCount == 0 ? "Not selected" : (selectedCount == node.parts.count ? "Selected" : "Partially selected"))
            + ", \(node.parts.count) parts"
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        selectTreeNode(treeRows[indexPath.row].node)
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let node = treeRows[indexPath.row].node
        guard !node.parts.isEmpty else { return nil }
        let hidden = node.parts.isSubset(of: hiddenParts)
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let self else { return nil }
            var actions = [
                UIAction(title: hidden ? "Show" : "Hide", image: UIImage(systemName: hidden ? "eye" : "eye.slash")) { [weak self] _ in
                    self?.setPartsHidden(node.parts, hidden: !hidden)
                },
                UIAction(title: "Hide Others", image: UIImage(systemName: "eye.slash.circle")) { [weak self] _ in
                    guard let self else { return }
                    self.hiddenParts = self.partIDs.subtracting(node.parts)
                    self.refresh()
                }
            ]
            if !self.hiddenParts.isEmpty {
                actions.append(UIAction(title: "Show All", image: UIImage(systemName: "eye.circle")) { [weak self] _ in
                    self?.hiddenParts.removeAll()
                    self?.refresh()
                })
            }
            return UIMenu(title: node.name, children: actions)
        })
    }

    private func setPartsHidden(_ parts: Set<String>, hidden: Bool) {
        if hidden { hiddenParts.formUnion(parts) } else { hiddenParts.subtract(parts) }
        selected.subtract(hidden ? parts : [])
        refresh()
    }

    @objc private func treeHovered(_ gesture: UIHoverGestureRecognizer) {
        let row = gesture.state == .began || gesture.state == .changed
            ? table.indexPathForRow(at: gesture.location(in: table))?.row : nil
        let id = row.map { treeRows[$0].node.id }
        guard id != hoveredTreeNodeID else { return }
        let previous = hoveredTreeNodeID
        hoveredTreeNodeID = id
        table.reconfigureRows(at: treeRows.indices.filter { [previous, id].contains(treeRows[$0].node.id) }.map { IndexPath(row: $0, section: 0) })
        viewport.setTreeHover(row.map { treeRows[$0].node.parts } ?? [])
    }


    func tableView(_ tableView: UITableView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard canEditTree else { return [] }
        let node = treeRows[indexPath.row].node
        guard node.id != "groups", node.groupID != nil || !node.parts.isEmpty else { return [] }
        let chosen = node.parts.isSubset(of: selected) ? selected : node.parts
        let item = UIDragItem(itemProvider: NSItemProvider(object: node.name as NSString))
        item.localObject = TreeDrag(groupID: node.groupID, parts: chosen)
        session.localContext = self
        return [item]
    }

    private func dropping(_ items: [UIDragItem], onto destination: TreeNode) throws -> RobotRigDocument {
        guard canEditTree, destination.groupID != nil || destination.id == "groups" else {
            throw RobotRigError.invalid("Drop onto a rig group")
        }
        var draft = document
        for item in items {
            guard let payload = item.localObject as? TreeDrag else { throw RobotRigError.invalid("Only local model items can be moved") }
            if let id = payload.groupID {
                guard let index = draft.groups.firstIndex(where: { $0.id == id }) else {
                    throw RobotRigError.invalid("Drop groups onto another group or Rig Groups")
                }
                draft.groups[index].parentID = destination.groupID
            } else {
                guard destination.id != "groups" else { throw RobotRigError.invalid("Choose a group for these parts") }
                for index in draft.groups.indices {
                    if draft.groups[index].id == destination.groupID { draft.groups[index].parts.formUnion(payload.parts) }
                    else { draft.groups[index].parts.subtract(payload.parts) }
                }
            }
        }
        try draft.validate(partIDs: partIDs)
        return draft
    }

    func tableView(_ tableView: UITableView, canHandle session: UIDropSession) -> Bool {
        (session.localDragSession?.localContext as? RobotModelViewController) === self && canEditTree
    }

    func tableView(_ tableView: UITableView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
        guard self.tableView(tableView, canHandle: session), let destinationIndexPath,
              treeRows.indices.contains(destinationIndexPath.row),
              (try? dropping(session.items, onto: treeRows[destinationIndexPath.row].node)) != nil else {
            return UITableViewDropProposal(operation: .forbidden)
        }
        return UITableViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
    }

    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        guard self.tableView(tableView, canHandle: coordinator.session), let indexPath = coordinator.destinationIndexPath,
              treeRows.indices.contains(indexPath.row) else { return }
        let destination = treeRows[indexPath.row].node
        do {
            let draft = try dropping(coordinator.items.map(\.dragItem), onto: destination)
            guard draft != document else { return }
            for item in coordinator.items { coordinator.drop(item.dragItem, toRowAt: indexPath) }
            collapsedNodes.remove(destination.id)
            edit { $0 = draft }
        } catch { showError(error.localizedDescription) }
    }

    #if DEBUG
    static func makeRuntimeChecks() -> RobotModelViewController {
        let commander = RobotRigCheckCommander()
        var connected = true
        var session = "test-session"
        let motors = RobotRigMotorController(commander: commander, connectionAvailable: { connected }, connectionIdentity: { session })
        let editor = RobotModelViewController(motors: motors)
        editor.runtimeCheck = { [weak editor] in
            guard let editor else { return }
            func awaitCollision() async {
                for _ in 0..<200 {
                    editor.processIKFrame()
                    let worker = editor.collisionCheck
                    _ = await worker?.value
                    await Task.yield()
                    if editor.collisionCheck == nil && editor.pendingIKMove == nil { return }
                }
                preconditionFailure("Collision completion was not applied")
            }
            do {
                let vertices = [SCNVector3(0, 0, 0), SCNVector3(4, 0, 0), SCNVector3(0, 2, 0), SCNVector3(4, 2, 0),
                                SCNVector3(6, 0, 0), SCNVector3(7, 0, 0), SCNVector3(6, 1, 0)]
                let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)], elements: [
                    SCNGeometryElement(indices: [UInt32(0), 1, 2, 4, 5, 6], primitiveType: .triangles),
                    SCNGeometryElement(indices: [UInt32(1), 3, 2], primitiveType: .triangles)
                ])
                let teal = SCNMaterial()
                teal.diffuse.contents = UIColor.systemTeal
                teal.isDoubleSided = true
                let red = SCNMaterial()
                red.diffuse.contents = UIColor.systemRed
                red.isDoubleSided = true
                geometry.materials = [teal, red]
                let scene = SCNScene()
                let node = SCNNode(geometry: geometry)
                node.name = "Fixture"
                let collection = SCNNode()
                collection.name = "Assembly"
                collection.addChildNode(node)
                scene.rootNode.addChildNode(collection)
                try editor.viewport.install(scene)
                precondition(editor.viewport.parts.count == 2)
                precondition(editor.viewport.modelHierarchy?.children.first?.name == "Assembly")
                precondition(editor.viewport.modelHierarchy?.children.first?.children.first?.name == "Fixture")
                precondition(editor.viewport.modelHierarchy?.allParts == Set(editor.viewport.parts.map(\.id)))
                let part = editor.viewport.parts[0]
                precondition(part.node.geometry?.elements.count == 2)
                let surface = try part.mesh.surface(at: 0)
                precondition(surface.triangles.count == 2)
                precondition(simd_distance(surface.axis.origin, SIMD3(2, 1, 0)) < 0.0001)
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RigChecks")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appendingPathComponent("model.glb")
                editor.assetURL = url
                editor.document = RobotRigDocument(assetHash: "fixture", groups: [RobotRigGroup(name: "Shoulder", parts: [part.id], axis: surface.axis)])
                editor.activeGroupID = editor.document.groups[0].id
                editor.selected = [part.id]
                editor.pendingSurface = (part.id, surface)
                editor.refresh()
                editor.view.layoutIfNeeded()
                SCNTransaction.flush()
                _ = editor.viewport.snapshot()
                let projected = editor.viewport.projectPoint(SCNVector3(1, 0.5, 0))
                var pickedID: String?
                let originalPick = editor.viewport.onPick
                editor.viewport.onPick = { id, _ in pickedID = id }
                editor.viewport.pick(at: CGPoint(x: CGFloat(projected.x), y: CGFloat(projected.y)))
                editor.viewport.onPick = originalPick
                guard pickedID == part.id else {
                    throw RobotRigError.invalid("Triangle picking failed at \(projected); viewport \(editor.viewport.bounds)")
                }
                let priorDefault = UserDefaults.standard.string(forKey: "RobotModel.lastAsset")
                try RobotModelStorage.save(editor.document, at: url)
                let restored = try RobotModelStorage.loadDocument(at: url, hash: "fixture")
                precondition(restored == editor.document)
                editor.pendingSurface = nil
                editor.pickingAxis = false
                editor.document.groups[0].axis = nil
                editor.refresh()
                precondition(editor.actionButtons[#selector(confirmAxis)]?.isEnabled == false)
                editor.setAxis()
                precondition(editor.pickingAxis)
                precondition(editor.actionButtons[#selector(setAxis)]?.configuration?.title == "Cancel")
                editor.picked(part: part.id, triangle: 0)
                precondition(editor.pendingSurface != nil)
                precondition(editor.actionButtons[#selector(confirmAxis)]?.isEnabled == true)
                editor.confirmAxis()
                precondition(!editor.pickingAxis && editor.pendingSurface == nil)
                precondition(editor.activeGroup?.axis == surface.axis)
                precondition(editor.angle.isEnabled)
                SCNTransaction.flush()
                _ = editor.viewport.snapshot()
                let arrowCap = editor.viewport.scene!.rootNode.childNode(withName: editor.activeGroupID!.uuidString, recursively: true)!
                    .childNodes.first!.childNodes.first { $0.geometry is SCNSphere }!
                let capScreen = editor.viewport.projectPoint(SCNVector3(arrowCap.simdWorldPosition))
                let capPoint = CGPoint(x: CGFloat(capScreen.x), y: CGFloat(capScreen.y))
                precondition(editor.viewport.beginArrowDrag(at: capPoint), "Arrow must be draggable")
                editor.viewport.moveAxisDrag(to: capPoint, state: .began)
                editor.viewport.moveAxisDrag(to: CGPoint(x: capPoint.x + 4000, y: capPoint.y + 4000), state: .changed)
                let dragged = editor.angles[editor.activeGroupID!] ?? 0
                let jointLimits = editor.document.limits(for: editor.activeGroup!)
                precondition(dragged != 0 && jointLimits.contains(dragged), "Arrow drag must move the joint within limits")
                editor.viewport.moveAxisDrag(to: capPoint, state: .cancelled)
                precondition(editor.angles.isEmpty, "Cancelled arrow drag must restore the pose")
                print("PASS: arrow drag moves its joint, clamps to limits and restores on cancel")
                precondition(editor.actionButtons.values.allSatisfy { !($0.accessibilityLabel ?? "").isEmpty })
                let savedDocument = editor.document
                let savedGroupID = editor.activeGroupID
                editor.search.text = "no matching parts"
                editor.isolated = true
                editor.selectGroup(nil)
                precondition(editor.selected.isEmpty && !editor.isolated)
                precondition(editor.activeGroupID == nil)
                editor.selectGroup(savedGroupID)
                editor.actionButtons[#selector(deselectAllParts)]?.sendActions(for: .touchUpInside)
                precondition(editor.selected.isEmpty)
                precondition(editor.actionButtons[#selector(deselectAllParts)]?.isEnabled == false)
                editor.selectGroup(savedGroupID)
                precondition(editor.selected == [part.id])
                editor.setAxis()
                editor.picked(part: part.id, triangle: 0)
                editor.isolated = true
                let deselectCommand = editor.keyCommands!.first { $0.action == #selector(deselectAllParts) }!
                let deselectAction = deselectCommand.action!
                precondition(deselectCommand.input == "a" && deselectCommand.modifierFlags == [.command, .shift])
                precondition(editor.canPerformAction(deselectAction, withSender: deselectCommand))
                precondition(UIApplication.shared.sendAction(deselectAction, to: editor, from: deselectCommand, for: nil))
                precondition(editor.selected.isEmpty && editor.pendingSurface == nil && !editor.pickingAxis && !editor.isolated)
                precondition(editor.document == savedDocument && editor.activeGroupID == savedGroupID)
                precondition(!editor.canPerformAction(deselectAction, withSender: deselectCommand))
                editor.selectGroup(nil)
                precondition(editor.selected.isEmpty)
                editor.selectGroup(savedGroupID)
                editor.importing = true
                editor.deselectAllParts()
                precondition(editor.selected == [part.id])
                editor.importing = false
                editor.search.text = ""
                editor.selectGroup(savedGroupID)
                print("PASS: No Active Group clears selection, Deselect All button and Command-Shift-A action, axis cancellation and document preservation")
                let treeUndo = editor.undoStack
                let treeRedo = editor.redoStack
                editor.resetTreeExpansion()
                editor.refresh()
                let assembly = editor.treeRows.first { $0.node.name == "Assembly" }!.node
                precondition(!editor.treeRows.contains { $0.node.name == "Fixture" })
                editor.toggleTreeNode(assembly.id)
                precondition(editor.treeRows.contains { $0.node.name == "Fixture" })
                editor.toggleTreeNode(assembly.id)
                editor.search.text = "Fixture"
                editor.reloadTree()
                precondition(editor.treeRows.contains { $0.node.name == "Assembly" })
                precondition(editor.treeRows.contains { $0.node.name == "Fixture" })
                editor.search.text = ""
                editor.reloadTree()
                precondition(!editor.treeRows.contains { $0.node.name == "Fixture" })
                editor.selected.removeAll()
                editor.selectTreeNode(assembly)
                precondition(editor.selected == editor.partIDs)
                editor.selectTreeNode(assembly)
                precondition(editor.selected.isEmpty)
                editor.selected = [part.id]
                editor.selectTreeNode(assembly)
                precondition(editor.selected == editor.partIDs)
                for section in editor.sections {
                    section.header.sendActions(for: .touchUpInside)
                    precondition(section.content.isHidden && section.header.accessibilityValue == "Collapsed")
                    section.header.sendActions(for: .touchUpInside)
                    precondition(!section.content.isHidden)
                }
                editor.sections[0].header.sendActions(for: .touchUpInside)
                editor.showSidebarTab(.parts)
                precondition(!editor.sections[0].content.isHidden, "Revealing a former tab expands its sections")
                editor.view.layoutIfNeeded()
                let selectionBeforeHide = editor.selected
                let hiddenNode = editor.treeRows.first { $0.node.parts == [part.id] }!.node
                editor.setPartsHidden(hiddenNode.parts, hidden: true)
                precondition(part.node.isHidden && editor.selected.isDisjoint(with: hiddenNode.parts))
                editor.setPartsHidden(hiddenNode.parts, hidden: false)
                precondition(!part.node.isHidden && editor.hiddenParts.isEmpty)
                editor.selected = selectionBeforeHide
                editor.refresh()
                let targetGroup = editor.treeRows.first { $0.node.groupID == savedGroupID }!.node
                let partDrag = UIDragItem(itemProvider: NSItemProvider(object: "Parts" as NSString))
                partDrag.localObject = TreeDrag(groupID: nil, parts: editor.partIDs)
                let moved = try editor.dropping([partDrag], onto: targetGroup)
                editor.edit { $0 = moved }
                precondition(editor.activeGroup?.parts == editor.partIDs)
                let persistedMove = try RobotModelStorage.loadDocument(at: url, hash: "fixture")
                precondition(persistedMove == moved)
                editor.undoTapped()
                precondition(editor.document == savedDocument)
                editor.redoTapped()
                precondition(editor.document == moved)
                editor.removeSelection()
                precondition(editor.document.groups.allSatisfy { $0.parts.isEmpty })
                let savedCollapsedNodes = editor.collapsedNodes
                editor.collapsedNodes.removeAll()
                editor.reloadTree()
                precondition(!editor.treeRows.contains { $0.node.id == "unassigned" })
                for partID in editor.partIDs {
                    let leaves = editor.treeRows.filter { $0.node.children.isEmpty && $0.node.parts.contains(partID) }
                    precondition(leaves.count == 1 && leaves[0].node.id.hasPrefix("source/"))
                }
                editor.collapsedNodes = savedCollapsedNodes
                editor.undoTapped()
                precondition(editor.document == moved)
                print("PASS: ungrouped parts appear only in the source hierarchy; Remove Parts and undo preserve the model")
                let childGroup = RobotRigGroup(name: "Child", parts: [])
                editor.document.groups.append(childGroup)
                editor.refresh()
                let groupDrag = UIDragItem(itemProvider: NSItemProvider(object: "Child" as NSString))
                groupDrag.localObject = TreeDrag(groupID: childGroup.id, parts: [])
                editor.document = try editor.dropping([groupDrag], onto: targetGroup)
                precondition(editor.document.groups.last?.parentID == savedGroupID)
                editor.refresh()
                let childRow = editor.treeRows.first { $0.node.groupID == childGroup.id }!
                let parentRow = editor.treeRows.first { $0.node.groupID == savedGroupID }!
                precondition(childRow.depth == parentRow.depth + 1)
                groupDrag.localObject = TreeDrag(groupID: savedGroupID, parts: [])
                do { _ = try editor.dropping([groupDrag], onto: childRow.node); preconditionFailure("Tree accepted a cycle") } catch {}
                do { _ = try editor.dropping([groupDrag], onto: targetGroup); preconditionFailure("Tree accepted self-parenting") } catch {}
                groupDrag.localObject = TreeDrag(groupID: childGroup.id, parts: [])
                let rootRow = editor.treeRows.first { $0.node.id == "groups" }!.node
                let rooted = try editor.dropping([groupDrag], onto: rootRow)
                precondition(rooted.groups.last?.parentID == nil)
                editor.importing = true
                do { _ = try editor.dropping([partDrag], onto: targetGroup); preconditionFailure("Tree accepted edit during import") } catch {}
                editor.importing = false
                editor.document = savedDocument
                editor.undoStack = treeUndo
                editor.redoStack = treeRedo
                editor.selectGroup(savedGroupID)
                try RobotModelStorage.save(savedDocument, at: url)
                print("PASS: retained GLB collections, tree collapse/search, batch selection, collapsible sections, part transfer, group nesting, cycle rejection, persistence and undo/redo")
                for index in 0..<30 {
                    editor.document.groups.append(RobotRigGroup(name: "Scroll fixture \(index)", parts: []))
                }
                editor.refresh()
                editor.table.layoutIfNeeded()
                editor.table.setContentOffset(CGPoint(x: 0, y: 440), animated: false)
                editor.table.layoutIfNeeded()
                let scrollOffset = editor.table.contentOffset
                let visiblePaths = editor.table.indexPathsForVisibleRows!
                let visibleCells = visiblePaths.map { editor.table.cellForRow(at: $0)! }
                let visibleCounts = visibleCells.map { ($0 as! TreeCell).count }
                let rowIDs = editor.treeRows.map { $0.node.id }
                for _ in 0..<20 {
                    editor.motorUpdate()
                    editor.table.layoutIfNeeded()
                    precondition(editor.table.contentOffset == scrollOffset)
                    precondition(editor.treeRows.map { $0.node.id } == rowIDs)
                    for (index, path) in visiblePaths.enumerated() {
                        precondition(editor.table.cellForRow(at: path) === visibleCells[index])
                        precondition((editor.table.cellForRow(at: path) as? TreeCell)?.count === visibleCounts[index])
                    }
                }
                editor.document = savedDocument
                editor.refresh()
                editor.table.setContentOffset(.zero, animated: false)
                print("PASS: telemetry refresh preserves hierarchy row order, visible cells and scroll offset")
                editor.angles[savedGroupID!] = 45
                editor.toggleMoveAxis()
                precondition(editor.movingAxis && editor.angles.isEmpty && !editor.angle.isEnabled)
                let startingAxis = editor.activeGroup!.axis!
                for (coordinate, name) in ["X", "Y", "Z"].enumerated() {
                    SCNTransaction.flush()
                    _ = editor.viewport.snapshot()
                    let handle = editor.viewport.scene!.rootNode.childNode(withName: name, recursively: true)!
                    let tip = handle.childNodes.first { $0.geometry is SCNCone }!
                    let startWorld = tip.simdWorldPosition
                    let distance = simd_length(startWorld - startingAxis.origin) * 0.3
                    var displacement = SIMD3<Float>.zero
                    displacement[coordinate] = distance
                    func screenPoint(_ world: SIMD3<Float>) -> CGPoint {
                        let screen = editor.viewport.projectPoint(SCNVector3(world))
                        return CGPoint(x: CGFloat(screen.x), y: CGFloat(screen.y))
                    }
                    let startPoint = screenPoint(startWorld)
                    let endPoint = screenPoint(startWorld + displacement)
                    let historyCount = editor.undoStack.count
                    precondition(editor.viewport.beginAxisDrag(at: startPoint), "Could not pick \(name) handle")
                    editor.viewport.moveAxisDrag(to: endPoint, state: .changed)
                    precondition(editor.activeGroup!.axis == startingAxis)
                    editor.viewport.moveAxisDrag(to: endPoint, state: .ended)
                    let movedAxis = editor.activeGroup!.axis!
                    precondition(simd_length(movedAxis.origin - startingAxis.origin - displacement) < distance * 0.01)
                    precondition(movedAxis.direction == startingAxis.direction)
                    precondition(editor.undoStack.count == historyCount + 1)
                    let persisted = try RobotModelStorage.loadDocument(at: url, hash: "fixture")
                    precondition(persisted == editor.document)
                    editor.undoTapped()
                    precondition(editor.activeGroup!.axis == startingAxis)
                    SCNTransaction.flush()
                    _ = editor.viewport.snapshot()
                    precondition(editor.viewport.beginAxisDrag(at: startPoint))
                    editor.viewport.moveAxisDrag(to: endPoint, state: .changed)
                    editor.viewport.cancelAxisDrag()
                    precondition(editor.activeGroup!.axis == startingAxis && editor.undoStack.count == historyCount)
                }
                SCNTransaction.flush()
                try editor.viewport.snapshot().pngData()?.write(to: folder.appendingPathComponent("gizmo.png"))
                editor.toggleMoveAxis()
                precondition(editor.angle.isEnabled && editor.document == savedDocument && commander.motion.isEmpty)
                print("PASS: XYZ cone picking, constrained pivot dragging, direction preservation, persistence, undo and cancellation")
                editor.angles[savedGroupID!] = 30
                editor.placeIKHelper()
                SCNTransaction.flush()
                _ = editor.viewport.snapshot()
                let helperRest = SIMD3<Float>(1, 0.5, 0)
                let helperWorld = editor.document.transforms(angles: editor.angles)[savedGroupID!]! * SIMD4(helperRest, 1)
                let helperScreen = editor.viewport.projectPoint(SCNVector3(helperWorld.x, helperWorld.y, helperWorld.z))
                editor.viewport.pick(at: CGPoint(x: CGFloat(helperScreen.x), y: CGFloat(helperScreen.y)))
                precondition(simd_distance(editor.activeGroup!.ikHelper!.point, helperRest) < 0.001)
                let helperDocument = try RobotModelStorage.loadDocument(at: url, hash: "fixture")
                precondition(helperDocument == editor.document && !editor.pickingIK)
                let root = RobotRigGroup(name: "IK Base", parts: [], axis: RobotRigAxis(origin: .zero, direction: SIMD3(0, 0, 1)))
                editor.edit { draft in
                    draft.groups.append(root)
                    draft.groups[0].parentID = root.id
                    draft.groups[0].axis = RobotRigAxis(origin: SIMD3(1, 0, 0), direction: SIMD3(0, 0, 1))
                    draft.groups[0].ikHelper = RobotRigIKHelper(point: SIMD3(2, 0, 0), rootID: root.id)
                }
                let ikDocument = editor.document
                try await checkTargetFollow()
                editor.selectGroup(savedGroupID)
                precondition(editor.ikTarget != nil)
                editor.toggleIK()
                if ProcessInfo.processInfo.arguments.contains("--rig-follow-only") {
                    UserDefaults.standard.set(priorDefault, forKey: "RobotModel.lastAsset")
                    exit(0)
                }
                let excludedPart = editor.viewport.parts[0].id
                let includedPart = editor.viewport.parts[1].id
                editor.selected = [excludedPart]
                editor.refresh()
                precondition(editor.collisionSelectionSwitch.isOn && editor.collisionSelectionSwitch.isEnabled)
                precondition(editor.actionButtons[#selector(toggleSelectedCollisionExclusion)]?.configuration?.title == "Exclude Selected")
                editor.actionButtons[#selector(toggleSelectedCollisionExclusion)]?.sendActions(for: .touchUpInside)
                precondition(editor.document.collisionExcludedPartIDs == [excludedPart])
                precondition(editor.actionButtons[#selector(toggleSelectedCollisionExclusion)]?.configuration?.title == "Include Selected")
                precondition(editor.viewport.parts.count == 2 && !editor.collisionSelectionSwitch.isOn)
                let excludedDocument = try RobotModelStorage.loadDocument(at: url, hash: "fixture")
                precondition(excludedDocument == editor.document)
                editor.undoTapped()
                precondition(editor.document == ikDocument)
                editor.redoTapped()
                precondition(editor.document == excludedDocument)
                editor.selected = [excludedPart, includedPart]
                editor.refresh()
                precondition(editor.collisionSelectionSwitch.isOn && editor.collisionSelectionLabel.text?.hasPrefix("Mixed:") == true)
                #if !targetEnvironment(macCatalyst)
                precondition(editor.collisionSelectionSwitch.accessibilityValue == "Mixed")
                #endif
                editor.selectCollisionExcluded()
                precondition(editor.selected == [excludedPart])
                editor.toggleIK()
                let filteredWorld = await editor.collisionPreparation!.value
                precondition(filteredWorld.triangleCounts[excludedPart] == nil)
                precondition(filteredWorld.triangleCounts[includedPart] != nil)
                precondition(editor.ikStateLabel.text?.contains("1 parts excluded") == true)
                let excludedGeneration = editor.collisionGeneration
                editor.actionButtons[#selector(toggleSelectedCollisionExclusion)]?.sendActions(for: .touchUpInside)
                precondition(editor.document == ikDocument && editor.collisionPreparation == nil && editor.ikTarget == nil)
                precondition(editor.collisionGeneration != excludedGeneration)
                editor.selected = editor.partIDs
                editor.refresh()
                editor.collisionSelectionSwitch.isOn = false
                editor.collisionSelectionChanged()
                editor.toggleIK()
                let emptyWorld = await editor.collisionPreparation!.value
                precondition(emptyWorld.triangleCounts.isEmpty && editor.viewport.parts.count == 2)
                editor.includeAllCollisionParts()
                precondition(editor.document == ikDocument && editor.ikTarget == nil)
                editor.selected = []
                editor.refresh()
                precondition(editor.actionButtons[#selector(toggleSelectedCollisionExclusion)]?.isEnabled == false)
                editor.toggleSelectedCollisionExclusion()
                precondition(editor.document == ikDocument)
                precondition(commander.motion.isEmpty)
                print("PASS: per-part collision exclusions, mixed selection, filtered and empty collision worlds, unchanged visuals, persistence, undo/redo and IK invalidation")
                editor.selectGroup(savedGroupID)
                precondition(editor.ikTarget != nil && editor.mode.isEnabled && editor.angle.isEnabled)
                editor.selectGroup(root.id)
                precondition(editor.ikTarget == nil && editor.mode.isEnabled)
                let ikTreeNode = editor.treeRows.first { $0.node.groupID == savedGroupID }!.node
                editor.selectTreeNode(ikTreeNode)
                precondition(editor.ikTarget != nil && editor.mode.isEnabled)
                editor.moveIK(SIMD3(1.5, 0.5, 0), state: .changed)
                let firstGeneration = editor.collisionGeneration
                editor.moveIK(SIMD3(0.5, 1.5, 0), state: .ended)
                precondition(editor.collisionGeneration == firstGeneration && editor.pendingIKMove != nil)
                precondition(editor.collisionCheck == nil, "Drag events must wait for the next frame")
                editor.processIKFrame()
                let batchGeneration = editor.collisionGeneration
                await awaitCollision()
                precondition(editor.collisionGeneration == batchGeneration, "One target must use one solve/check batch")
                precondition(editor.pendingIKMove == nil && editor.collisionCheck == nil)
                precondition(simd_distance(editor.document.ikEndpoint(for: savedGroupID!, angles: editor.angles)!, SIMD3(0.5, 1.5, 0)) < 0.003)
                precondition(abs(editor.angles[root.id] ?? 0) > 1)
                precondition(editor.document == ikDocument && commander.motion.isEmpty)
                editor.moveIK(SIMD3(1.5, 0.5, 0), state: .changed)
                editor.processIKFrame()
                let runningGeneration = editor.collisionGeneration
                editor.moveIK(SIMD3(1, 1, 0), state: .changed)
                editor.moveIK(SIMD3(0.5, 1.5, 0), state: .ended)
                editor.processIKFrame()
                precondition(editor.collisionGeneration == runningGeneration, "A frame must not start a second worker")
                precondition(editor.pendingIKMove?.target == SIMD3(0.5, 1.5, 0), "Only the newest pending target should survive")
                await awaitCollision()
                precondition(editor.pendingIKMove == nil && editor.collisionCheck == nil && editor.ikDragAngles == nil)
                precondition(simd_distance(editor.document.ikEndpoint(for: savedGroupID!, angles: editor.angles)!, SIMD3(0.5, 1.5, 0)) < 0.003)
                SCNTransaction.flush()
                _ = editor.viewport.snapshot()
                let targetScreen = editor.viewport.projectPoint(SCNVector3(editor.ikTarget!))
                let dragStart = CGPoint(x: CGFloat(targetScreen.x), y: CGFloat(targetScreen.y))
                let dragEnd = CGPoint(x: dragStart.x + 25, y: dragStart.y - 10)
                let poseBeforeDrag = editor.angles
                let emptyStart = CGPoint(x: 8, y: 8)
                precondition(editor.viewport.hitTest(emptyStart, options: nil).isEmpty)
                let targetBeforeEmptyDrag = editor.ikTarget!
                precondition(!editor.viewport.beginAxisDrag(at: emptyStart), "Empty viewport drag must orbit the camera")
                precondition(editor.ikTarget == targetBeforeEmptyDrag && editor.angles == poseBeforeDrag && editor.pendingIKMove == nil)
                precondition(editor.viewport.beginAxisDrag(at: dragStart))
                editor.viewport.moveAxisDrag(to: dragEnd, state: .changed)
                await awaitCollision()
                precondition(editor.angles != poseBeforeDrag)
                editor.viewport.cancelAxisDrag()
                precondition(editor.angles == poseBeforeDrag)
                SCNTransaction.flush()
                _ = editor.viewport.snapshot()
                let childTransform = editor.document.transforms(angles: editor.angles)[savedGroupID!]!
                let childWorld = childTransform * SIMD4<Float>(0.6, 1.4, 0, 1)
                let childScreen = editor.viewport.projectPoint(SCNVector3(childWorld.x, childWorld.y, childWorld.z))
                let childStart = CGPoint(x: CGFloat(childScreen.x), y: CGFloat(childScreen.y))
                precondition(editor.viewport.beginAxisDrag(at: childStart), "Could not drag child mesh")
                editor.viewport.moveAxisDrag(to: CGPoint(x: childStart.x + 15, y: childStart.y - 8), state: .changed)
                await awaitCollision()
                precondition(editor.angles != poseBeforeDrag)
                editor.viewport.cancelAxisDrag()
                precondition(editor.angles == poseBeforeDrag)
                SCNTransaction.flush()
                _ = editor.viewport.snapshot()
                let ikHandle = editor.viewport.scene!.rootNode.childNode(withName: "X", recursively: true)!
                let ikCone = ikHandle.childNodes.first { $0.geometry is SCNCone }!
                let coneScreen = editor.viewport.projectPoint(SCNVector3(ikCone.simdWorldPosition))
                let coneEnd = editor.viewport.projectPoint(SCNVector3(ikCone.simdWorldPosition + SIMD3<Float>(0.1, 0, 0)))
                let targetBeforeHandle = editor.ikTarget!
                let handleStart = CGPoint(x: CGFloat(coneScreen.x), y: CGFloat(coneScreen.y))
                editor.viewport.updateHandleHover(at: handleStart)
                precondition((ikCone.geometry?.firstMaterial?.diffuse.contents as? UIColor) == .white)
                editor.viewport.updateHandleHover(at: nil)
                precondition((ikCone.geometry?.firstMaterial?.diffuse.contents as? UIColor) == .systemRed)
                precondition(editor.viewport.beginAxisDrag(at: handleStart))
                precondition((ikCone.geometry?.firstMaterial?.diffuse.contents as? UIColor) == .white)
                editor.refresh()
                let refreshedCone = editor.viewport.scene!.rootNode.childNode(withName: "X", recursively: true)!.childNodes.first { $0.geometry is SCNCone }!
                precondition((refreshedCone.geometry?.firstMaterial?.diffuse.contents as? UIColor) == .white)
                editor.viewport.moveAxisDrag(to: CGPoint(x: CGFloat(coneEnd.x), y: CGFloat(coneEnd.y)), state: .ended)
                precondition((refreshedCone.geometry?.firstMaterial?.diffuse.contents as? UIColor) == .systemRed)
                precondition(simd_distance(editor.ikTarget!, targetBeforeHandle + SIMD3(0.1, 0, 0)) < 0.001)
                editor.viewport.setTreeHover(Set(editor.viewport.parts.map(\.id)))
                SCNTransaction.flush()
                try editor.viewport.snapshot().pngData()?.write(to: folder.appendingPathComponent("hover.png"))
                editor.viewport.setTreeHover([])
                precondition(editor.angle.isEnabled && editor.mode.isEnabled)
                editor.angle.value = editor.angle.minimumValue / 2
                editor.angleChanged()
                precondition(editor.ikTarget == nil && editor.angles[editor.activeMotionSource!.id] == editor.angle.value)
                editor.resetPreview()
                print("PASS: automatic IK selection, tree selection, empty-space orbit, hover and persistent active arrow feedback")
                editor.selectGroup(savedGroupID)
                editor.view.layoutIfNeeded()
                precondition(!editor.jointBar.isHidden && editor.jointBar.superview === editor.sidebar && editor.jointBarReset.isEnabled && editor.jointBarMove.isEnabled,
                             "A selected joint must offer Reset and Move")
                editor.angles[savedGroupID!] = 20
                editor.resetJoint()
                precondition(editor.angles[savedGroupID!] == nil && editor.ikTarget != nil, "Reset returns the chain to rest and keeps its target active")
                editor.rigInspectorToggled()
                editor.view.layoutIfNeeded()
                precondition(editor.sidebarGlass.isHidden && !editor.jointBarGlass.isHidden && editor.jointBar.superview === editor.jointBarGlass.contentView,
                             "Joint controls must stay visible with the inspector hidden")
                editor.rigInspectorToggled()
                editor.view.layoutIfNeeded()
                precondition(editor.viewportHost.frame == editor.view.bounds, "The 3D view fills the screen, under every control: \(editor.viewportHost.frame) in \(editor.view.bounds)")
                precondition(editor.actionButtons[#selector(importTapped)]?.isDescendant(of: editor.tabBar) == true
                             && editor.actionButtons[#selector(shareModel)]?.isDescendant(of: editor.tabBar) == true, "Every tool lives in the tab bar")
                if editor.isSheet {
                    precondition(editor.sidebarGlass.frame.maxY <= editor.tabBar.frame.minY - 7, "The inspector sits above the tab bar")
                } else {
                    precondition(!editor.sidebarGlass.frame.intersects(editor.tabBar.frame) && editor.sidebarGlass.frame.maxY >= editor.tabBar.frame.maxY
                                 && editor.sidebarGlass.frame.minY < editor.headerBar.frame.maxY, "The inspector runs the full height beside the tab bar")
                }
                let shownInsets = editor.viewport.framingInsets
                editor.hideSidebarTapped()
                editor.view.layoutIfNeeded()
                precondition(!editor.sidebarVisible && !editor.showSidebarGlass.isHidden && !editor.showSidebarGlass.frame.intersects(editor.tabBar.frame),
                             "The inspector button floats clear of the tab bar while hidden")
                precondition(editor.viewport.framingInsets != shownInsets, "The model recentres when the inspector hides")
                editor.showSidebarTapped()
                editor.view.layoutIfNeeded()
                precondition(editor.sidebarVisible && !editor.sidebarGlass.isHidden && editor.showSidebarGlass.isHidden)
                if editor.isSheet {
                    editor.setSheetDetent(.full)
                    editor.view.layoutIfNeeded()
                    precondition(abs(editor.sidebarGlass.frame.minY - editor.headerBar.frame.maxY - 4) < 1, "Inspector must expand to full height")
                    editor.setSheetDetent(.collapsed)
                    editor.view.layoutIfNeeded()
                    precondition(editor.inspectorScroll.bounds.height < 40 && editor.sidebarGlass.frame.height < 220)
                    editor.setSheetDetent(.full)
                    editor.setAxis()
                    precondition(editor.sheetDetent == .medium, "Picking in the 3D view must uncover it")
                    editor.setAxis()
                    editor.view.layoutIfNeeded()
                }
                editor.document.groups[0].ikHelper = nil
                editor.selectGroup(savedGroupID)
                precondition(editor.viewport.shownArrowIDs == [savedGroupID!], "Only the selected joint shows an arrow")
                editor.selectGroup(nil)
                precondition(editor.viewport.shownArrowIDs.isEmpty && editor.jointBar.isHidden)
                editor.document = ikDocument
                editor.selectGroup(savedGroupID)
                precondition(editor.ikTarget != nil && commander.motion.isEmpty)
                print("PASS: joint bar placement and reset, inspector sheet heights, tab bar, inspector toggle, recentring and selected-only arrows")
                editor.moveIK(SIMD3(10, 10, 10), state: .ended)
                await awaitCollision()
                precondition(editor.ikMessage!.contains("not reached") && commander.motion.isEmpty)
                editor.moveIK(SIMD3(1, 1, 0), state: .ended)
                await awaitCollision()
                editor.revealIKControls()
                SCNTransaction.flush()
                let ikImage = editor.viewport.snapshot()
                try ikImage.pngData()?.write(to: folder.appendingPathComponent("ik.png"))
                let ikEditorImage = UIGraphicsImageRenderer(bounds: editor.view.bounds).image { context in
                    editor.view.layer.render(in: context.cgContext)
                    ikImage.draw(in: editor.viewport.convert(editor.viewport.bounds, to: editor.view))
                    let badgeFrame = editor.viewportModeLabel.convert(editor.viewportModeLabel.bounds, to: editor.view)
                    context.cgContext.saveGState()
                    context.cgContext.translateBy(x: badgeFrame.minX, y: badgeFrame.minY)
                    editor.viewportModeLabel.layer.render(in: context.cgContext)
                    context.cgContext.restoreGState()
                }
                try ikEditorImage.pngData()?.write(to: folder.appendingPathComponent("ik-editor.png"))
                editor.resetPreview()
                precondition(editor.ikTarget == nil && editor.angles.isEmpty && editor.mode.isEnabled)
                func checkTargetFollow() async throws {
                    let followHead = RobotRigGroup(name: "Head follow", parts: [], parentID: root.id,
                        axis: RobotRigAxis(origin: .zero, direction: SIMD3(0, 0, 1)))
                    editor.edit { $0.groups.append(followHead) }
                    let beforeFollow = editor.document
                    let follow = RobotRigTargetFollow(jointID: followHead.id, forward: SIMD3(1, 0, 0))
                    editor.selectGroup(followHead.id)
                    precondition(editor.activeGroup?.ikHelper == nil && editor.targetFollowSwitch.isEnabled)
                    editor.setTargetFollow(follow, for: followHead.id)
                    precondition(editor.activeGroup?.targetFollowForward == follow.forward && editor.targetFollowSwitch.isOn)
                    precondition(editor.actionButtons[#selector(chooseTargetFollowJoint)]?.isEnabled == true)
                    let savedFollow = try RobotModelStorage.loadDocument(at: url, hash: editor.document.assetHash)
                    precondition(savedFollow == editor.document)
                    editor.undoTapped()
                    precondition(editor.document == beforeFollow)
                    editor.redoTapped()
                    precondition(editor.document.targetFollowers() == [follow])
                    editor.selectGroup(savedGroupID)
                    editor.saveIKHelper(point: editor.activeGroup!.ikHelper!.point, group: editor.activeGroup!)
                    precondition(editor.document.targetFollowers() == [follow])
                    editor.toggleIK()
                    editor.moveIK(SIMD3(1, 1, 0), state: .ended)
                    await awaitCollision()
                    let facing = editor.document.transforms(angles: editor.angles)[followHead.id]! * SIMD4<Float>(1, 0, 0, 0)
                    precondition(simd_distance(facing, SIMD4<Float>(sqrt(0.5), sqrt(0.5), 0, 0)) < 0.001)
                    var otherArm = editor.activeGroup!
                    otherArm.id = UUID()
                    otherArm.name = "Other arm target"
                    otherArm.parts = []
                    otherArm.motor = nil
                    editor.edit { $0.groups.append(otherArm) }
                    editor.selectGroup(otherArm.id)
                    precondition(editor.ikTarget != nil)
                    editor.moveIK(SIMD3(1.5, 0.5, 0), state: .ended)
                    await awaitCollision()
                    let otherFacing = editor.document.transforms(angles: editor.angles)[followHead.id]! * SIMD4<Float>(1, 0, 0, 0)
                    let expectedFacing = simd_normalize(SIMD3<Float>(1.5, 0.5, 0))
                    precondition(simd_distance(otherFacing, SIMD4(expectedFacing, 0)) < 0.001)
                    precondition(commander.motion.isEmpty)
                    editor.selectGroup(followHead.id)
                    editor.showSidebarTab(.ik)
                    editor.view.layoutIfNeeded()
                    let followImage = UIGraphicsImageRenderer(bounds: editor.view.bounds).image { context in
                        editor.view.layer.render(in: context.cgContext)
                        editor.viewport.snapshot().draw(in: editor.viewport.convert(editor.viewport.bounds, to: editor.view))
                    }
                    try followImage.pngData()?.write(to: folder.appendingPathComponent("target-follow-editor.png"))
                    editor.selectGroup(followHead.id)
                    editor.targetFollowSwitch.isOn = false
                    editor.targetFollowSwitch.sendActions(for: .valueChanged)
                    precondition(editor.document.targetFollowers().isEmpty && editor.ikTarget == nil && editor.angles.isEmpty)
                    print("PASS: helper-free follower controls, two active arm targets, persistence, undo/redo, disabling and zero motor commands")
                    editor.document = ikDocument
                    try RobotModelStorage.save(ikDocument, at: url)
                    editor.refresh()
                }
                editor.document = savedDocument
                try RobotModelStorage.save(savedDocument, at: url)
                editor.refresh()
                print("PASS: IK rest-coordinate helper picking, persistence, parent-chain solving, target drag cancellation, unreachable state and zero motor commands")
                editor.showError("Enter three finite coordinates")
                let firstDeadline = editor.errorDeadline!
                editor.motorUpdate()
                precondition(!editor.errorBanner.isHidden && editor.viewportModeLabel.isHidden)
                editor.expireError(at: firstDeadline.addingTimeInterval(-1))
                precondition(!editor.errorBanner.isHidden)
                editor.showError("Replacement error")
                editor.expireError(at: firstDeadline.addingTimeInterval(-1))
                precondition(!editor.errorBanner.isHidden && editor.errorLabel.text == "Replacement error")
                editor.expireError(at: editor.errorDeadline!)
                precondition(editor.errorBanner.isHidden)
                editor.showError("Dismissable error")
                editor.view.layoutIfNeeded()
                precondition(editor.errorBanner.backgroundColor == UIColor.clear && editor.errorLabel.textColor == UIColor.systemRed)
                precondition(editor.errorBanner.arrangedSubviews.count == 1 && editor.errorBanner.arrangedSubviews[0] === editor.errorLabel)
                precondition(editor.errorBanner.gestureRecognizers?.contains(where: { $0 is UITapGestureRecognizer }) == true)
                precondition(abs(editor.errorBanner.frame.maxY - (editor.viewportHost.bounds.maxY + editor.errorBottom!.constant)) < 1)
                precondition(!editor.isSheet || editor.viewportHost.convert(editor.errorBanner.frame, to: editor.view).maxY <= editor.sidebarGlass.frame.minY, "Errors must clear the sheet")
                precondition(editor.dismissAccessibleError())
                precondition(editor.errorBanner.isHidden && editor.errorDeadline == nil)
                let coverage = await Task.detached {
                    RigCollisionWorld(parts: [.init(id: "empty", name: "empty", owner: "arm", vertices: [])], joints: [], moving: ["arm"])
                        .check(poses: [[:], [:]], timeLimit: 1)
                }.value
                precondition(coverage.message?.contains("unsupported") == true)
                precondition(collisionError(coverage, proposedSamples: 1) == nil, "Coverage notices must not appear as errors")
                precondition(collisionError(coverage, proposedSamples: 2) != nil, "Incomplete motion must still report its message")
                print("PASS: viewport errors survive telemetry, remain for 20 seconds, renew and dismiss; preview badge hidden")
                UserDefaults.standard.set(priorDefault, forKey: "RobotModel.lastAsset")
                let binding = RobotRigMotorBinding(servoID: 1, reversed: true, ratio: 2, offset: 720, robotID: "test")
                motors.updateIDs([1])
                func feed(valid: Bool = true) {
                    motors.receive(ServoState(id: 1, error: 0, position: 2048, load: 0, voltage: 120, temperature: 25, torqueEnabled: valid))
                    motors.receive(ServoAxisStatus(id: 1, isTracked: true, hasMin: true, hasMax: true, hasZero: valid,
                                                  isMoving: false, isError: false, cumulativeTicks: 8192, angleDegrees: 720, percent: 50, totalDegrees: 720))
                }
                feed()
                let hudPrior = editor.document
                let hudJoint = RobotRigGroup(name: "HUD joint", parts: [editor.viewport.parts[0].id],
                                             axis: RobotRigAxis(origin: .zero, direction: SIMD3(0, 1, 0)), motor: binding)
                editor.document = RobotRigDocument(assetHash: hudPrior.assetHash, groups: [hudJoint,
                    RobotRigGroup(name: "Unbound joint", parts: [], axis: RobotRigAxis(origin: SIMD3(1, 0, 0), direction: SIMD3(0, 1, 0)))])
                editor.refresh()
                editor.view.layoutIfNeeded()
                let huds = editor.viewport.subviews.compactMap { $0 as? UILabel }.filter { !$0.isHidden }
                guard huds.count == 1, let hud = huds.first, let hudText = hud.text,
                      hudText.contains("ID 1 ↺"), hudText.contains("720.0°"), hudText.contains("2t"),
                      editor.viewport.bounds.contains(hud.frame) else {
                    throw RobotRigError.invalid("Joint HUD missing or misplaced: \(huds.map { "\($0.text ?? "") \($0.frame)" })")
                }
                var pickedJoint: UUID?
                let originalJointPick = editor.viewport.onJointPick
                editor.viewport.onJointPick = { pickedJoint = $0 }
                editor.viewport.pick(at: CGPoint(x: hud.frame.midX, y: hud.frame.midY))
                editor.viewport.onJointPick = originalJointPick
                precondition(pickedJoint == hudJoint.id, "HUD tap must select its joint")
                let historyPrior = (editor.undoStack, editor.redoStack)
                editor.jointPicked(hudJoint.id)
                editor.view.layoutIfNeeded()
                precondition(!editor.jointCard.isHidden && editor.jointCard.superview === editor.viewportHost
                             && editor.viewportHost.bounds.contains(editor.jointCard.frame), "Joint card must float inside the 3D view")
                precondition(editor.jointCardDirection.selectedSegmentIndex == 1 && hud.isHidden, "Card replaces the HUD label")
                precondition(editor.jointCardDetails.text?.contains("Load") == true && editor.jointCardDetails.text?.contains("Motor") == true,
                             "Card shows motor telemetry: \(editor.jointCardDetails.text ?? "nil")")
                editor.jointCardDirection.selectedSegmentIndex = 0
                editor.jointCardDirection.sendActions(for: .valueChanged)
                precondition(editor.document.groups[0].motor?.reversed == false && editor.document.groups[0].motor?.servoID == 1)
                editor.jointCardField.text = "7"
                editor.jointCardField.sendActions(for: .editingDidEnd)
                precondition(editor.document.groups[0].motor?.servoID == 7)
                editor.jointCardField.text = "999"
                editor.jointCardField.sendActions(for: .editingDidEnd)
                precondition(editor.document.groups[0].motor?.servoID == 7 && editor.jointCardField.text == "7", "Invalid ID must revert")
                let savedMapping = try RobotModelStorage.loadDocument(at: editor.assetURL!, hash: editor.document.assetHash)
                precondition(savedMapping.groups.first { $0.id == hudJoint.id }?.motor?.servoID == 7, "Mapping must persist with the model")
                (editor.jointCardField.rightView as? UIButton)?.sendActions(for: .touchUpInside)
                precondition(editor.document.groups[0].motor == nil && !editor.jointCard.isHidden && editor.jointCardField.text == "")
                editor.selectGroup(nil)
                precondition(editor.jointCard.isHidden, "Card closes when its joint is deselected")
                (editor.undoStack, editor.redoStack) = historyPrior
                editor.document = hudPrior
                editor.refresh()
                print("PASS: joint HUD shows bound motor ID, direction, position and turns; hides unbound joints; tap selects joint")
                do { try motors.move(binding, to: 30); preconditionFailure("Preview sent motion") } catch {}
                precondition(commander.motion.isEmpty)
                try motors.arm(binding)
                try motors.move(binding, to: 30)
                precondition(commander.motion == [660])
                do { try motors.move(binding, to: 40); preconditionFailure("Duplicate pending motion accepted") } catch {}
                motors.disarm()
                precondition(commander.stops == 1)
                var wrongRobot = binding
                wrongRobot.robotID = "other-robot"
                do { try motors.arm(wrongRobot); preconditionFailure("Wrong robot accepted") } catch {}
                try motors.arm(binding)
                session = "replacement-session"
                do { try motors.move(binding, to: 30); preconditionFailure("Changed session accepted") } catch {}
                motors.connectionChanged()
                feed(valid: false)
                do { try motors.arm(binding); preconditionFailure("Invalid telemetry armed") } catch {}
                feed()
                try motors.arm(binding)
                connected = false
                do { try motors.move(binding, to: 30); preconditionFailure("Disconnected motion accepted") } catch {}
                motors.connectionChanged()
                precondition(!motors.isArmed)
                connected = true
                motors.setActive(false)
                precondition(commander.motion.count == 1)
                let previousRig = editor.document
                let sourceJaw = RobotRigGroup(name: "Linear source", parts: [editor.viewport.parts[0].id],
                                             axis: RobotRigAxis(origin: .zero, direction: SIMD3(1, 0, 0)),
                                             motor: RobotRigMotorBinding(servoID: 1, ratio: 180, robotID: "test"),
                                             ikHelper: RobotRigIKHelper(point: .zero, rootID: UUID()),
                                             linear: RobotRigLinearMotion())
                let opposingJaw = RobotRigGroup(name: "Linear follower", parts: [editor.viewport.parts[1].id],
                                               axis: sourceJaw.axis, linear: RobotRigLinearMotion(sourceID: sourceJaw.id))
                var gripper = RobotRigDocument(version: 2, assetHash: previousRig.assetHash,
                                               groups: [sourceJaw, opposingJaw], millimetersPerModelUnit: 1)
                gripper.groups[0].ikHelper?.rootID = sourceJaw.id
                editor.edit { $0 = gripper }
                precondition(editor.document == gripper)
                editor.selectGroup(opposingJaw.id)
                precondition(editor.activeMotorBinding == gripper.motorBinding(for: sourceJaw))
                editor.angle.value = 3
                editor.angleChanged()
                precondition(editor.angles[sourceJaw.id] == 3 && editor.angles[opposingJaw.id] == nil)
                precondition(editor.angleLabel.text?.contains("mm") == true)
                let jawTransforms = gripper.transforms(angles: editor.angles)
                precondition(jawTransforms[sourceJaw.id]!.columns.3.x == 3 && jawTransforms[opposingJaw.id]!.columns.3.x == -3)
                precondition(commander.motion.count == 1)
                editor.undoTapped()
                precondition(editor.document == previousRig)
                editor.redoTapped()
                precondition(editor.document == gripper)
                let savedGripper = try RobotModelStorage.loadDocument(at: editor.assetURL!, hash: gripper.assetHash)
                precondition(savedGripper == gripper)
                editor.selectGroup(opposingJaw.id)
                precondition(editor.ikMovementCost.isEnabled && editor.ikMovementCost.value == 0)
                editor.ikMovementCost.value = log10(20)
                editor.ikMovementCost.sendActions(for: .valueChanged)
                precondition(editor.document.groups[0].ikMovementCost == 20 && editor.document.groups[1].ikMovementCost == nil)
                precondition(editor.ikMovementCostLabel.accessibilityLabel?.contains("Source: Linear source") == true)
                precondition(editor.angles.isEmpty && editor.ikTarget == nil && commander.motion.count == 1)
                let savedCosts = try RobotModelStorage.loadDocument(at: editor.assetURL!, hash: gripper.assetHash)
                precondition(savedCosts == editor.document)
                editor.undoTapped()
                precondition(editor.document == gripper && editor.ikMovementCost.value == 0)
                editor.redoTapped()
                precondition(editor.document.groups[0].ikMovementCost == 20)
                editor.showSidebarTab(.ik)
                editor.view.layoutIfNeeded()
                let costImage = UIGraphicsImageRenderer(bounds: editor.view.bounds).image { context in
                    editor.view.layer.render(in: context.cgContext)
                    editor.viewport.snapshot().draw(in: editor.viewport.convert(editor.viewport.bounds, to: editor.view))
                }
                let costFolder = FileManager.default.temporaryDirectory.appendingPathComponent("RigChecks")
                try FileManager.default.createDirectory(at: costFolder, withIntermediateDirectories: true)
                try costImage.pngData()?.write(to: costFolder.appendingPathComponent("ik-movement-cost.png"))
                editor.undoTapped()
                precondition(editor.document == gripper)
                print("PASS: IK movement cost slider, shared source routing, persistence, undo/redo, preview reset and zero motor commands")
                editor.angles[sourceJaw.id] = 3
                editor.refresh()
                editor.showSidebarTab(.motion)
                editor.view.layoutIfNeeded()
                SCNTransaction.flush()
                let gripperImage = editor.viewport.snapshot()
                precondition(gripperImage.size.width > 0 && gripperImage.size.height > 0)
                let gripperFolder = FileManager.default.temporaryDirectory.appendingPathComponent("RigChecks")
                try FileManager.default.createDirectory(at: gripperFolder, withIntermediateDirectories: true)
                try gripperImage.pngData()?.write(to: gripperFolder.appendingPathComponent("linear-gripper.png"))
                let gripperEditorImage = UIGraphicsImageRenderer(bounds: editor.view.bounds).image { context in
                    editor.view.layer.render(in: context.cgContext)
                    gripperImage.draw(in: editor.viewport.convert(editor.viewport.bounds, to: editor.view))
                }
                try gripperEditorImage.pngData()?.write(to: gripperFolder.appendingPathComponent("linear-editor.png"))
                motors.setActive(true)
                feed()
                let effectiveBinding = editor.activeMotorBinding!
                try motors.arm(effectiveBinding)
                editor.motorUpdate()
                precondition(!editor.ikMovementCost.isEnabled && !editor.ikMovementCostLabel.isUserInteractionEnabled)
                precondition(editor.angles[sourceJaw.id] == 4 && editor.angles[opposingJaw.id] == nil)
                editor.angle.value = 10
                editor.moveMotor()
                precondition(commander.motion == [660, 1800])
                editor.stopMotor()
                precondition(commander.stops == 2 && !motors.isArmed)
                motors.setActive(false)
                editor.undoTapped()
                precondition(editor.document == previousRig)
                editor.edit { $0 = RobotRigDocument(version: 2, assetHash: previousRig.assetHash, groups: [], millimetersPerModelUnit: 1) }
                editor.selected = [editor.viewport.parts[0].id, editor.viewport.parts[1].id]
                editor.refresh()
                precondition(editor.actionButtons[#selector(makeOpposingJaws)]?.isEnabled == true)
                editor.pickingAxis = true
                editor.pendingJaws = (editor.jawUnits()!, 0, 10, 1)
                editor.picked(part: editor.viewport.parts[0].id, triangle: 0)
                let jaws = editor.document.groups
                precondition(jaws.count == 2 && jaws[0].linear?.sourceID == nil && jaws[1].linear?.sourceID == jaws[0].id)
                precondition(jaws[0].axis == jaws[1].axis && jaws[0].axis != nil && editor.activeGroupID == jaws[0].id && !editor.pickingAxis)
                editor.angles[jaws[0].id] = 2
                let jawPose = editor.document.transforms(angles: editor.angles)
                precondition(simd_distance(jawPose[jaws[0].id]!.columns.3, -jawPose[jaws[1].id]!.columns.3 + SIMD4(0, 0, 0, 2)) < 0.0001)
                editor.angles.removeAll()
                editor.refresh()
                SCNTransaction.flush()
                _ = editor.viewport.snapshot()
                if editor.viewport.hitTest(CGPoint(x: 2, y: 2), options: nil).isEmpty {
                    editor.viewport.pick(at: CGPoint(x: 2, y: 2))
                    precondition(editor.activeGroupID == nil && editor.selected.isEmpty)
                }
                editor.undoTapped()
                editor.undoTapped()
                precondition(editor.document == previousRig)
                print("PASS: opposing jaws from two selected parts with a picked travel face, and empty-space deselect")
                editor.showSidebarTab(.parts)
                print("PASS: linear editor, paired-jaw source routing, mm telemetry, single motor command, persistence, undo/redo and Stop")
                print("PASS: actual SceneKit components, multi-material face picking, centroid, persistence, preview isolation, motor conversion, pending-move guard, invalid telemetry and disconnect")
                var report = "PASS: SceneKit picking, centroid, persistence and guarded motor commands\nPASS: wrong robot and changed session rejected\nPASS: visible action labels, face selection, confirmation and preview enablement\nPASS: linear editor, paired jaws, source-only Move, mm telemetry, persistence and undo/redo\nPASS: per-part collision exclusions, filtered worlds, persistence, undo/redo and IK invalidation\n"
                let args = ProcessInfo.processInfo.arguments
                if let index = args.firstIndex(of: "--rig-model"), args.indices.contains(index + 1) {
                    let asset = try GLTFAsset(url: URL(fileURLWithPath: args[index + 1]), options: [:])
                    guard let sample = GLTFSCNSceneSource(asset: asset).defaultScene else { throw RobotRigError.invalid("Sample scene missing") }
                    do {
                        try RobotModelStorage.validateGLB(Data(contentsOf: URL(fileURLWithPath: args[index + 1])))
                        let importedViewport = RobotModelSceneView()
                        try importedViewport.install(sample)
                        editor.viewport.removeFromSuperview()
                        editor.viewport = importedViewport
                        editor.viewportHost.addSubview(importedViewport)
                        editor.attachViewport()
                        editor.view.layoutIfNeeded()
                        editor.document = RobotRigDocument(assetHash: "sample")
                        editor.activeGroupID = nil
                        editor.assetURL = nil
                        editor.pendingSurface = nil
                        editor.selected.removeAll()
                        editor.resetTreeExpansion()
                        editor.refresh()
                        SCNTransaction.flush()
                        let meshNodes = editor.viewport.renderedMeshNodeCount
                        precondition(meshNodes * 4 < editor.viewport.parts.count, "Batching should merge parts into far fewer draw nodes")
                        print("PASS: sample GLB decoded into \(editor.viewport.parts.count) parts, rendered as \(meshNodes) mesh nodes")
                        let meshParts = editor.viewport.parts.map { part in
                            RigCollisionWorld.Part(id: part.id, name: part.name, owner: nil,
                                                   vertices: part.mesh.triangles.flatMap { [$0.first, $0.second, $0.third] })
                        }
                        let preparationStart = Date()
                        let world = await Task.detached { RigCollisionWorld(parts: meshParts, joints: [], moving: []) }.value
                        print("MESH COVERAGE: \(meshParts.count - world.unsupported.count)/\(meshParts.count) components, \(world.surfaceCount) surface-only; preparation \(Date().timeIntervalSince(preparationStart))s")
                        report += "Mesh coverage: \(meshParts.count - world.unsupported.count)/\(meshParts.count) components; \(world.surfaceCount) surface-only\n"
                        if let rigIndex = args.firstIndex(of: "--rig-document"), args.indices.contains(rigIndex + 1) {
                            let saved = try JSONDecoder().decode(RobotRigDocument.self, from: Data(contentsOf: URL(fileURLWithPath: args[rigIndex + 1])))
                            let owned = meshParts.map { part in
                                RigCollisionWorld.Part(id: part.id, name: part.name,
                                                       owner: saved.groups.first { $0.parts.contains(part.id) }?.id.uuidString, vertices: part.vertices)
                            }
                            let joints = saved.groups.compactMap { group in
                                group.axis.map { RigCollisionWorld.Joint(id: group.id.uuidString, parent: group.parentID?.uuidString, pivot: $0.origin, direction: $0.direction, isLinear: group.linear != nil) }
                            }
                            let moving = Set(saved.groups.map { $0.id.uuidString })
                            let poses = (0...2).map { step in
                                let angles = Dictionary(uniqueKeysWithValues: saved.groups.map { ($0.id, Float(step) * 0.1) })
                                return Dictionary(uniqueKeysWithValues: saved.transforms(angles: angles).map { ($0.key.uuidString, $0.value) })
                            }
                            let dragPoses = (0...60).map { step in
                                let angle = Float(step <= 30 ? step : 60 - step) / 150
                                let angles = Dictionary(uniqueKeysWithValues: saved.groups.map { ($0.id, angle) })
                                return Dictionary(uniqueKeysWithValues: saved.transforms(angles: angles).map { ($0.key.uuidString, $0.value) })
                            }
                            await Task.detached {
                                let probe = RigCollisionWorld(parts: owned, joints: joints, moving: moving)
                                for budget in [10.0, 0.25] {
                                    let start = Date()
                                    let outcome = probe.check(poses: poses, timeLimit: budget, measureOverlap: false)
                                    print("FULL RIG: budget \(budget); elapsed \(Date().timeIntervalSince(start)); accepted \(outcome.accepted); \(outcome.message ?? "clear")")
                                    for part in owned where outcome.blockedParts.contains(part.id) {
                                        print("BLOCKED OWNER: \(part.name), \(part.id), group \(part.owner ?? "ungrouped")")
                                    }
                                    precondition(outcome.message?.contains("timed out") != true, "Saved-rig collision query exhausted its budget")
                                    precondition(outcome.accepted == poses.count - 1, "Saved-rig small motion was blocked")
                                }
                                var durations: [Double] = []
                                for step in 1..<dragPoses.count {
                                    let start = ContinuousClock.now
                                    let outcome = probe.check(poses: [dragPoses[step - 1], dragPoses[step]], measureOverlap: false)
                                    let elapsed = start.duration(to: .now).components
                                    durations.append(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
                                    precondition(outcome.accepted == 1, "Saved-rig incremental motion was blocked: \(outcome.message ?? "unknown")")
                                }
                                let sorted = durations.sorted()
                                print("FULL RIG INCREMENTAL: \(durations.count) checks; mean \(durations.reduce(0, +) / Double(durations.count) * 1000)ms; p95 \(sorted[Int(Double(sorted.count - 1) * 0.95)] * 1000)ms; max \(sorted.last! * 1000)ms")
                            }.value
                        }
                        let wrists = meshParts.filter { $0.name == "Wrist_001 [1]" }
                        let servos = meshParts.filter { $0.name == "Bend Servo_001" }
                        for wrist in wrists {
                            for servo in servos {
                                let pair = [RigCollisionWorld.Part(id: wrist.id, name: wrist.name, owner: "wrist", vertices: wrist.vertices), servo]
                                await Task.detached {
                                    let probe = RigCollisionWorld(parts: pair, joints: [], moving: ["wrist"])
                                    print("COLLISION PROXY: \(wrist.name) \(wrist.vertices.count / 3) -> \(probe.triangleCounts[wrist.id] ?? 0) triangles; relative error \(probe.simplificationErrors[wrist.id] ?? 0)")
                                    let rotation = simd_float4x4(simd_quatf(angle: 0.01, axis: SIMD3<Float>(0, 1, 0)))
                                    for budget in [0.25, 5.0] {
                                        let start = Date()
                                        let outcome = probe.check(poses: [[:], ["wrist": rotation]], timeLimit: budget)
                                        print("MESH PAIR: \(wrist.name) (\(wrist.vertices.count / 3)) / \(servo.name) (\(servo.vertices.count / 3)); surfaces \(probe.surfaceCount); budget \(budget); elapsed \(Date().timeIntervalSince(start)); accepted \(outcome.accepted); \(outcome.message ?? "clear")")
                                    }
                                }.value
                            }
                        }
                        report += "PASS: sample GLB decoded into \(editor.viewport.parts.count) parts\n"
                        report += "Viewport bounds: \(editor.viewport.bounds)\n"
                    } catch {
                        print("SAMPLE LIMITATION: \(error.localizedDescription)")
                        throw error
                    }
                }
                let image = editor.viewport.snapshot()
                try image.pngData()?.write(to: folder.appendingPathComponent("viewport.png"))
                if let cgImage = image.cgImage, let data = cgImage.dataProvider?.data {
                    // The model must cover a visible share of the view; the corner pixel is background.
                    let bytes = CFDataGetBytePtr(data)!
                    let size = cgImage.bitsPerPixel / 8
                    var sampled = 0, drawn = 0
                    for y in stride(from: 0, to: cgImage.height, by: 7) {
                        for x in stride(from: 0, to: cgImage.width, by: 7) {
                            sampled += 1
                            if memcmp(bytes, bytes + y * cgImage.bytesPerRow + x * size, size) != 0 { drawn += 1 }
                        }
                    }
                    precondition(drawn * 50 > sampled, "Viewport rendered blank: \(drawn) of \(sampled) pixels drawn")
                    precondition(drawn < sampled, "Viewport rendered one solid color")
                    print("PASS: viewport pixels drawn \(drawn) of \(sampled)")
                    report += "PASS: nonblank viewport pixel check\n"
                }
                let editorImage = UIGraphicsImageRenderer(bounds: editor.view.bounds).image { context in
                    editor.view.layer.render(in: context.cgContext)
                    image.draw(in: editor.viewport.convert(editor.viewport.bounds, to: editor.view))
                    let badgeFrame = editor.viewportModeLabel.convert(editor.viewportModeLabel.bounds, to: editor.view)
                    context.cgContext.saveGState()
                    context.cgContext.translateBy(x: badgeFrame.minX, y: badgeFrame.minY)
                    editor.viewportModeLabel.layer.render(in: context.cgContext)
                    context.cgContext.restoreGState()
                }
                try editorImage.pngData()?.write(to: folder.appendingPathComponent("editor.png"))
                try report.write(to: folder.appendingPathComponent("results.txt"), atomically: true, encoding: .utf8)
                print("RIG_CHECKS_COMPLETE \(folder.path)")
                editor.status.text = "Runtime checks passed"
                editor.status.textColor = .systemGreen
                if ProcessInfo.processInfo.arguments.contains("--rig-exit") { exit(0) }
            } catch {
                editor.showError(error.localizedDescription)
                print("RIG_CHECKS_FAILED: \(error)")
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RigChecks")
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? "FAIL: \(error.localizedDescription)".write(to: folder.appendingPathComponent("results.txt"), atomically: true, encoding: .utf8)
                if ProcessInfo.processInfo.arguments.contains("--rig-exit") { exit(1) }
            }
        }
        return editor
    }
    #endif
}

#if DEBUG && targetEnvironment(macCatalyst)
extension RobotModelViewController {
    /// Opens the library window and closes it with its button, then runs Save As for the given model document.
    static func runMacPanelChecks(document: URL, from scene: UIWindowScene) async throws {
        func wait(_ what: String, seconds: Double = 60, until done: () -> Bool) async {
            let end = Date().addingTimeInterval(seconds)
            while !done() {
                precondition(Date() < end, "Timed out: \(what)")
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        func panelWindow() -> UIWindow? {
            UIApplication.shared.connectedScenes.lazy.compactMap { ($0.delegate as? PanelSceneDelegate)?.window }.first
        }
        let revision = try RobotModelArchive.importFile(document, library: RobotModelStorage.library)
        let editor = RobotModelViewController(motors: RobotRigMotorController(commander: RobotRigCheckCommander(), connectionAvailable: { false }))
        scene.windows.first?.rootViewController = editor
        await wait("editor window") { editor.view.window != nil }
        editor.load(url: try RobotModelStorage.library.assetURL(revision.document.assetHash), selectedRevision: revision)
        await wait("model load", seconds: 180) { !editor.importing }
        precondition(editor.importError == nil && editor.revision?.id == revision.id)

        editor.libraryTapped()
        await wait("library window") { panelWindow()?.rootViewController?.view.window != nil }
        let navigation = panelWindow()!.rootViewController!.children.first as! UINavigationController
        let close = navigation.topViewController!.navigationItem.rightBarButtonItem!
        precondition(close.isEnabled && !close.isHidden && !navigation.isNavigationBarHidden, "Library needs a close button")
        try? await Task.sleep(for: .seconds(1))
        close.primaryAction!.performWithSender(close, target: nil)
        await wait("library close") { panelWindow() == nil }
        editor.libraryTapped()
        await wait("library reopen") { panelWindow() != nil }
        (panelWindow()?.windowScene).map { PanelWindows.shared.close($0) }
        await wait("library second close") { panelWindow() == nil }
        print("PASS: library window closes with its button and reopens")

        let titles = editor.actionButtons[#selector(shareModel)]?.menu?.children.map { $0.title }
        precondition(titles == ["Save As…", "Share…"] && editor.actionButtons[#selector(shareModel)]!.isEnabled)
        let exported = try RobotModelArchive.export(revision, library: RobotModelStorage.library)
        precondition(exported.pathExtension == "tb")
        let reimported = try RobotModelArchive.importFile(exported, library: RobotModelStorage.library)
        precondition(reimported.id == revision.id)
        editor.saveModelFile()
        await wait("save dialog") { editor.presentedViewController is UIDocumentPickerViewController }
        editor.dismiss(animated: false)
        await wait("save dialog close") { editor.presentedViewController == nil }
        editor.shareModel()
        await wait("share menu") { editor.presentedViewController is UIActivityViewController }
        editor.dismiss(animated: false)
        print("PASS: Save As and Share present for an exported .tb that imports again")
        print("MAC_PANEL_CHECKS_COMPLETE")
    }
}
#endif

#if DEBUG
private final class RobotRigCheckCommander: ServoCommanding {
    var motion: [Double] = []
    var stops = 0
    func rescanServos(from: UInt8, to: UInt8) {}
    func moveServo(id: UInt8, position: UInt16, speed: UInt16) { preconditionFailure("Unexpected position command") }
    func moveDiscoveredServos(position: UInt16, speed: UInt16, acceleration: UInt8) { preconditionFailure("Unexpected broadcast") }
    func setServoTorque(id: UInt8, enabled: Bool) { preconditionFailure("Unexpected torque command") }
    func changeServoID(currentID: UInt8, newID: UInt8) { preconditionFailure("Unexpected ID command") }
    func calibrateServoCenter(id: UInt8) { preconditionFailure("Unexpected calibration") }
    func driveServoWheel(id: UInt8, speed: Int16, acceleration: UInt8) { preconditionFailure("Unexpected wheel command") }
    func setServoPositionMode(id: UInt8) { preconditionFailure("Unexpected mode command") }
    func refreshServoState(id: UInt8) {}
    func trackServoAxis(id: UInt8) { preconditionFailure("Unexpected tracking command") }
    func jogServo(id: UInt8, degrees: Double) { preconditionFailure("Unexpected jog") }
    func beginServoJog(id: UInt8, direction: ServoJogDirection, speed: UInt16) { preconditionFailure("Unexpected jog") }
    func stopServoMotion(id: UInt8) { stops += 1 }
    func markServoTravel(id: UInt8, _ mark: ServoTravelMark) { preconditionFailure("Unexpected mark") }
    func moveServoToPercent(id: UInt8, percent: Double, speed: UInt16) { preconditionFailure("Unexpected percent move") }
    func moveServoToAngle(id: UInt8, degrees: Double) { motion.append(degrees) }
    func refreshServoAxisStatus(id: UInt8) {}
    func gripServo(id: UInt8, percent: Double, maxLoad: UInt16) { preconditionFailure("Unexpected grip") }
}
#endif