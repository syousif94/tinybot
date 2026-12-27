//
//  RemoteControlViewController.swift
//  RoboCar
//

import UIKit
import Speech
import AVFoundation

final class RemoteControlViewController: PanelViewController, DeviceModeScreen {
    private let client = RemoteControlClientService()
    private let remoteGrid = OccupancyGrid(cellSize: 0.05, gridRadius: 500)
    private let keyboardDriveState = KeyboardDriveState()

    private let cameraVideoView = RemoteVideoView()
    private let videoFallbackImageView = UIImageView()
    private let videoPairingController = RemotePairingViewController(embedded: true)
    private let videoPairingBackground = UIView()
    private let liveCamera = LiveCameraView()
    private var videoEmptyState: UIView { videoPairingController.view }
    private let personBoxOverlay = RemotePersonBoxOverlay()
    private let mapView: GridMapView
    private let meshVoxelView = MeshVoxelView()
    private let mapCompassView = MapCompassView()
    private let mapToggleButton = UIButton(type: .system)
    private let joystickView = JoystickView()
    private static let joystickSize: CGFloat = 132
    private lazy var joystickBesideControls = joystickView.bottomAnchor.constraint(equalTo: bottomControls.bottomAnchor)
    private lazy var joystickAboveControls = joystickView.bottomAnchor.constraint(equalTo: bottomControls.topAnchor, constant: -12)
    private var joystickVector: (x: Float, y: Float)?
    private var joystickTimer: Timer?
    private var showingMesh = false
    private var navigationState = "idle"
    /// False while the device is the brain and this screen waits offscreen.
    private var isCurrentMode = true
    private let runButton = UIButton(type: .system)
    private let pauseButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)
    private let settingsButton = UIButton(type: .system)
    private let chatButton = UIButton(type: .system)
    private let modelButton = UIButton(type: .system)
    private let bottomControls = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    #if targetEnvironment(macCatalyst)
    private let chatPanel = PanelViewController()
    private var chatIsOpen: Bool { chatPanel.view.window != nil }
    #else
    /// Chat floats over the bottom of the screen, in place of the toolbar and joystick.
    private let chatBox = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let chatCloseButton = UIButton(type: .system)
    private lazy var transcriptHeight = transcriptView.heightAnchor.constraint(equalToConstant: 0)
    private static let transcriptMaxHeight: CGFloat = 132
    private var chatIsOpen: Bool { !chatBox.isHidden }
    #endif
    private let transcriptView = UITextView()
    private let chatModelButton = UIButton(type: .system)
    private struct ChatEntry {
        let commandID: UUID?
        let command: String
        var response: String
        var terminal: Bool
    }
    private var chatEntries: [ChatEntry] = []
    private var chatHistory: [String: [ChatEntry]] = [:]
    private var chatPeerID: String?
    private var activeCommandID: UUID?
    private var receivedChatEvents = Set<UUID>()
    private weak var modelPanel: RobotModelViewController?
    private var speechGeneration = UUID()

    // NL command bar
    private let nlCommandBar = UIView()
    private let nlCommandField = UITextField()
    private let nlCommandMicButton = UIButton(type: .system)
    private let nlCommandSendButton = UIButton(type: .system)
    private let nlCommandStopButton = UIButton(type: .system)

    // Speech recognition
    private var sfRecognizer: SFSpeechRecognizer?
    private var sfRequest: SFSpeechAudioBufferRecognitionRequest?
    private var sfTask: SFSpeechRecognitionTask?
    private var audioEngine: AVAudioEngine?
    private var isRecording = false

    private var compactContentConstraints: [NSLayoutConstraint] = []
    private var wideContentConstraints: [NSLayoutConstraint] = []
    private var usesWideContentLayout = false

    private var discoveredHosts: [RemotePeer] = []
    private weak var settingsViewController: RemoteControlSettingsViewController?
    private var pairingSuspendedForSettings = false
    private weak var servoViewController: RemoteControlSettingsViewController?
    private var servoDataControllers: [RemoteControlSettingsViewController] {
        #if targetEnvironment(macCatalyst)
        return [settingsViewController, servoViewController].compactMap { $0 }
        #else
        return [settingsViewController].compactMap { $0 }
        #endif
    }
    private var remoteServoIDs: [UInt8] = []
    private var remoteServoPositions: [UInt8: UInt16] = [:]
    private var remoteServoStates: [UInt8: ServoState] = [:]
    private var remoteServoAxisStatuses: [UInt8: ServoAxisStatus] = [:]


    private var lastVideoFrameAt = Date()
    private var lastVideoRecoveryAt = Date.distantPast
    private var videoWatchdog: Timer?
    private let videoStallThreshold: TimeInterval = 3.0
    private let videoRecoveryCooldown: TimeInterval = 5.0

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? { nil }

    override func panelResignedKey() {
        stopKeyboardDriveIfNeeded()
    }

    init() {
        mapView = GridMapView(occupancyGrid: remoteGrid)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupUI()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--controller-checks") { return }
        #endif
        setupNetworking()
        client.start(videoView: cameraVideoView)
        startAutoConnect()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        videoPairingController.setPairingActive(false)
        stopKeyboardDriveIfNeeded()
    }

    // MARK: - Mode

    func enterMode() {
        isCurrentMode = true
        resumeRemoteConnection()
        updateConnectionUI()
    }

    func leaveMode() {
        isCurrentMode = false
        videoPairingController.setPairingActive(false)
        // The brain needs the camera.
        liveCamera.stop()
        stopVideoWatchdog()
        stopKeyboardDriveIfNeeded()
        stopSpeechRecognition()
        if let activeCommandID { client.sendStopNLCommand(commandID: activeCommandID) }
        client.disconnect()
        #if !targetEnvironment(macCatalyst)
        setChatOpen(false, animated: false)
        #endif
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--controller-checks") {
            Task { await runControllerChecks() }
            return
        }
        #endif
        updateConnectionUI()
        startVideoWatchdog()
    }

    func resumeRemoteConnection() {
        loadViewIfNeeded()
        client.start(videoView: cameraVideoView)
        startAutoConnect()
        startVideoWatchdog()
        recoverVideoIfStalled(force: false)
    }

    private func startVideoWatchdog() {
        stopVideoWatchdog()
        lastVideoFrameAt = Date()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.recoverVideoIfStalled(force: false)
            // Closing a sheet or the model editor isn't reported here, and pairing waits while one is open.
            self?.updatePairingActive()
        }
        RunLoop.main.add(timer, forMode: .common)
        videoWatchdog = timer
    }

    private func stopVideoWatchdog() {
        videoWatchdog?.invalidate()
        videoWatchdog = nil
    }

    private func recoverVideoIfStalled(force: Bool) {
        guard client.isConnected else { return }
        let now = Date()
        let stalled = now.timeIntervalSince(lastVideoFrameAt) > videoStallThreshold
        guard force || stalled else { return }
        guard now.timeIntervalSince(lastVideoRecoveryAt) > videoRecoveryCooldown else { return }
        lastVideoRecoveryAt = now
        lastVideoFrameAt = now
        client.restartVideo()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateContentLayoutIfNeeded()
        updateJoystickPlacement()
    }

    /// The joystick sits beside the toolbar, or above it where the route buttons leave no room.
    private func updateJoystickPlacement() {
        let width = bottomControls.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width
        let beside = bottomControls.frame.minX + width + 12 <= joystickView.frame.minX
        guard beside != joystickBesideControls.isActive else { return }
        (beside ? joystickAboveControls : joystickBesideControls).isActive = false
        (beside ? joystickBesideControls : joystickAboveControls).isActive = true
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !view.hasFirstResponderTextInput, handleKeyboardDrive(keyboardDriveState.pressesBegan(presses)) {
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !view.hasFirstResponderTextInput, handleKeyboardDrive(keyboardDriveState.pressesEnded(presses)) {
            return
        }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !view.hasFirstResponderTextInput, handleKeyboardDrive(keyboardDriveState.pressesEnded(presses)) {
            return
        }
        super.pressesCancelled(presses, with: event)
    }

    private func setupUI() {
        cameraVideoView.translatesAutoresizingMaskIntoConstraints = false
        cameraVideoView.backgroundColor = UIColor(white: 0.06, alpha: 1)
        cameraVideoView.displayLayer.videoGravity = .resizeAspectFill
        cameraVideoView.clipsToBounds = true
        view.addSubview(cameraVideoView)

        videoFallbackImageView.translatesAutoresizingMaskIntoConstraints = false
        videoFallbackImageView.backgroundColor = .clear
        videoFallbackImageView.contentMode = .scaleAspectFill
        videoFallbackImageView.clipsToBounds = true
        videoFallbackImageView.isHidden = true
        view.addSubview(videoFallbackImageView)

        personBoxOverlay.translatesAutoresizingMaskIntoConstraints = false
        personBoxOverlay.onTapBody = { [weak self] id in
            self?.sendFollowPerson(id: id)
        }
        personBoxOverlay.onTapName = { [weak self] id in
            self?.promptNamePerson(id: id)
        }
        personBoxOverlay.onTapDelete = { [weak self] id in
            self?.sendDeleteNamedPerson(id: id)
        }
        view.addSubview(personBoxOverlay)
        NSLayoutConstraint.activate([
            personBoxOverlay.topAnchor.constraint(equalTo: cameraVideoView.topAnchor),
            personBoxOverlay.leadingAnchor.constraint(equalTo: cameraVideoView.leadingAnchor),
            personBoxOverlay.trailingAnchor.constraint(equalTo: cameraVideoView.trailingAnchor),
            personBoxOverlay.bottomAnchor.constraint(equalTo: cameraVideoView.bottomAnchor),
        ])

        mapView.translatesAutoresizingMaskIntoConstraints = false
        mapView.backgroundColor = UIColor(white: 0.1, alpha: 1)
        mapView.onTapWorldPosition = { [weak self] x, y in
            var message = RemoteMessage(type: "addRoutePoint")
            message.x = x
            message.y = y
            self?.client.send(message)
        }
        view.addSubview(mapView)

        meshVoxelView.translatesAutoresizingMaskIntoConstraints = false
        meshVoxelView.occupancyGrid = remoteGrid
        meshVoxelView.isHidden = true
        view.addSubview(meshVoxelView)

        mapView.showsCompass = false
        mapCompassView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mapCompassView)

        configureIconGlassButton(mapToggleButton, systemImageName: "square.3.layers.3d")
        updateMapToggleButton()
        mapToggleButton.addTarget(self, action: #selector(mapViewToggleTapped), for: .touchUpInside)
        view.addSubview(mapToggleButton)

        joystickView.translatesAutoresizingMaskIntoConstraints = false
        joystickView.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        joystickView.layer.cornerRadius = Self.joystickSize / 2
        joystickView.clipsToBounds = true
        joystickView.isAccessibilityElement = true
        joystickView.accessibilityLabel = "Drive Joystick"
        joystickView.onMove = { [weak self] x, y in self?.joystickMoved(x: x, y: y) }
        joystickView.onRelease = { [weak self] in self?.stopJoystickDrive() }
        view.addSubview(joystickView)

        chatButton.addTarget(self, action: #selector(chatTapped), for: .touchUpInside)
        modelButton.addTarget(self, action: #selector(modelTapped), for: .touchUpInside)
        runButton.addTarget(self, action: #selector(runRouteTapped), for: .touchUpInside)
        pauseButton.addTarget(self, action: #selector(pauseRouteTapped), for: .touchUpInside)
        clearButton.addTarget(self, action: #selector(clearRouteTapped), for: .touchUpInside)
        settingsButton.addTarget(self, action: #selector(settingsTapped), for: .touchUpInside)
        bottomControls.translatesAutoresizingMaskIntoConstraints = false
        bottomControls.layer.cornerRadius = 30
        bottomControls.clipsToBounds = true
        bottomControls.layer.borderWidth = 1
        bottomControls.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        let buttons = UIStackView(arrangedSubviews: [chatButton, modelButton, settingsButton, runButton, pauseButton, clearButton])
        buttons.translatesAutoresizingMaskIntoConstraints = false
        buttons.spacing = 6
        bottomControls.contentView.addSubview(buttons)
        view.addSubview(bottomControls)
        for (button, title, icon) in [
            (chatButton, "Chat", "bubble.left.and.bubble.right"),
            (modelButton, "3D Model", "cube"),
            (settingsButton, "Settings", "gearshape.fill"),
            (runButton, "Run", "play.fill"),
            (pauseButton, "Pause", "pause.fill"),
            (clearButton, "Clear", "trash")
        ] {
            // The same labeled icons as the brain's toolbar.
            button.configuration = LiDARViewController.barButtonConfiguration(title, image: LiDARViewController.barIcon(icon), color: .white)
            button.backgroundColor = .clear
            button.accessibilityLabel = button === clearButton ? "Clear Waypoints" : title
            button.toolTip = button.accessibilityLabel
            button.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(tabButtonHovered(_:))))
            // Light up and shrink while pressed, like the system tab bar.
            button.configurationUpdateHandler = { button in
                let pressed = button.isHighlighted
                UIView.animate(withDuration: pressed ? 0.08 : 0.25, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    button.backgroundColor = pressed ? UIColor.white.withAlphaComponent(0.22) : .clear
                    button.layer.cornerRadius = pressed ? 14 : 0
                    button.transform = pressed ? CGAffineTransform(scaleX: 0.88, y: 0.88) : .identity
                }
            }
            let width = button.widthAnchor.constraint(equalToConstant: 54)
            width.priority = .init(999)
            width.isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }
        setupNLCommandBar()
        NSLayoutConstraint.activate([
            bottomControls.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            buttons.topAnchor.constraint(equalTo: bottomControls.contentView.topAnchor, constant: 8),
            buttons.bottomAnchor.constraint(equalTo: bottomControls.contentView.bottomAnchor, constant: -8),
            buttons.leadingAnchor.constraint(equalTo: bottomControls.contentView.leadingAnchor, constant: 12),
            buttons.trailingAnchor.constraint(equalTo: bottomControls.contentView.trailingAnchor, constant: -12)
        ])

        compactContentConstraints = [
            cameraVideoView.topAnchor.constraint(equalTo: view.topAnchor),
            cameraVideoView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cameraVideoView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cameraVideoView.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.52),
            videoFallbackImageView.topAnchor.constraint(equalTo: cameraVideoView.topAnchor),
            videoFallbackImageView.leadingAnchor.constraint(equalTo: cameraVideoView.leadingAnchor),
            videoFallbackImageView.trailingAnchor.constraint(equalTo: cameraVideoView.trailingAnchor),
            videoFallbackImageView.bottomAnchor.constraint(equalTo: cameraVideoView.bottomAnchor),

            mapView.topAnchor.constraint(equalTo: cameraVideoView.bottomAnchor),
            mapView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mapView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            // Right to the edges: upright, a side safe area only guards the camera and clock at the top.
            bottomControls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            joystickView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            mapCompassView.trailingAnchor.constraint(equalTo: mapView.trailingAnchor)
        ]

        wideContentConstraints = [
            cameraVideoView.topAnchor.constraint(equalTo: view.topAnchor),
            cameraVideoView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cameraVideoView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            cameraVideoView.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.5),
            videoFallbackImageView.topAnchor.constraint(equalTo: cameraVideoView.topAnchor),
            videoFallbackImageView.leadingAnchor.constraint(equalTo: cameraVideoView.leadingAnchor),
            videoFallbackImageView.trailingAnchor.constraint(equalTo: cameraVideoView.trailingAnchor),
            videoFallbackImageView.bottomAnchor.constraint(equalTo: cameraVideoView.bottomAnchor),

            mapView.topAnchor.constraint(equalTo: cameraVideoView.topAnchor),
            mapView.leadingAnchor.constraint(equalTo: cameraVideoView.trailingAnchor),
            mapView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mapView.bottomAnchor.constraint(equalTo: cameraVideoView.bottomAnchor),

            bottomControls.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            joystickView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            // The map reaches the top here, so the compass keeps clear of the clock beside it.
            mapCompassView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
        ]
        NSLayoutConstraint.activate([
            meshVoxelView.topAnchor.constraint(equalTo: mapView.topAnchor),
            meshVoxelView.leadingAnchor.constraint(equalTo: mapView.leadingAnchor),
            meshVoxelView.trailingAnchor.constraint(equalTo: mapView.trailingAnchor),
            meshVoxelView.bottomAnchor.constraint(equalTo: mapView.bottomAnchor),

            mapCompassView.topAnchor.constraint(equalTo: mapView.topAnchor),
            mapCompassView.widthAnchor.constraint(equalToConstant: MapCompassView.compassInset * 2),
            mapCompassView.heightAnchor.constraint(equalToConstant: MapCompassView.compassInset * 2),
            mapToggleButton.centerYAnchor.constraint(equalTo: mapCompassView.centerYAnchor),
            mapToggleButton.trailingAnchor.constraint(equalTo: mapCompassView.leadingAnchor),
            mapToggleButton.widthAnchor.constraint(equalToConstant: 44),
            mapToggleButton.heightAnchor.constraint(equalToConstant: 44),

            joystickBesideControls,
            joystickView.widthAnchor.constraint(equalToConstant: Self.joystickSize),
            joystickView.heightAnchor.constraint(equalToConstant: Self.joystickSize),
        ])
        setupVideoEmptyState()
        updateContentLayoutIfNeeded(force: true)
        updateConnectionUI()
    }

    private func setupVideoEmptyState() {
        videoPairingBackground.translatesAutoresizingMaskIntoConstraints = false
        videoPairingBackground.backgroundColor = UIColor(white: 0.055, alpha: 1)
        view.insertSubview(videoPairingBackground, belowSubview: bottomControls)
        liveCamera.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(liveCamera, aboveSubview: videoPairingBackground)
        liveCamera.onShowingChanged = { [weak self] showing in self?.videoPairingController.showsLiveCamera = showing }
        videoPairingController.liveCamera = liveCamera
        addChild(videoPairingController)
        videoEmptyState.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(videoEmptyState, belowSubview: bottomControls)
        let preferredBottom = videoEmptyState.bottomAnchor.constraint(equalTo: cameraVideoView.bottomAnchor)
        preferredBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            liveCamera.topAnchor.constraint(equalTo: cameraVideoView.topAnchor),
            liveCamera.leadingAnchor.constraint(equalTo: cameraVideoView.leadingAnchor),
            liveCamera.trailingAnchor.constraint(equalTo: cameraVideoView.trailingAnchor),
            liveCamera.bottomAnchor.constraint(equalTo: cameraVideoView.bottomAnchor),
            videoPairingBackground.topAnchor.constraint(equalTo: cameraVideoView.topAnchor),
            videoPairingBackground.leadingAnchor.constraint(equalTo: cameraVideoView.leadingAnchor),
            videoPairingBackground.trailingAnchor.constraint(equalTo: cameraVideoView.trailingAnchor),
            videoPairingBackground.bottomAnchor.constraint(equalTo: cameraVideoView.bottomAnchor),
            videoEmptyState.topAnchor.constraint(equalTo: cameraVideoView.topAnchor),
            videoEmptyState.leadingAnchor.constraint(equalTo: cameraVideoView.leadingAnchor),
            videoEmptyState.trailingAnchor.constraint(equalTo: cameraVideoView.trailingAnchor),
            videoEmptyState.bottomAnchor.constraint(lessThanOrEqualTo: cameraVideoView.bottomAnchor),
            videoEmptyState.bottomAnchor.constraint(lessThanOrEqualTo: bottomControls.topAnchor, constant: -12),
            preferredBottom
        ])
        videoPairingController.didMove(toParent: self)
    }

    private func updateContentLayoutIfNeeded(force: Bool = false) {
        guard !compactContentConstraints.isEmpty else { return }
        let shouldUseWideLayout = view.bounds.width > view.bounds.height
        guard force || shouldUseWideLayout != usesWideContentLayout else { return }
        usesWideContentLayout = shouldUseWideLayout
        NSLayoutConstraint.deactivate(shouldUseWideLayout ? compactContentConstraints : wideContentConstraints)
        NSLayoutConstraint.activate(shouldUseWideLayout ? wideContentConstraints : compactContentConstraints)
    }

    private func setupNetworking() {
        client.onStatusChanged = { [weak self] _ in
            self?.discoveredHosts = RemoteControlIrohSession.shared.store?.peers ?? []
            self?.settingsViewController?.updateDiscoveredHosts(self?.discoveredHosts ?? [])
            self?.updateConnectionUI()
        }
        client.onMessage = { [weak self] message in
            self?.handleRemoteMessage(message)
        }
        client.onVideoFrameImage = { [weak self] image in
            guard let self, self.client.isConnected else { return }
            self.lastVideoFrameAt = Date()
            self.videoFallbackImageView.image = image
            self.videoFallbackImageView.isHidden = false
        }
        client.onVideoFrameSize = { [weak self] size in
            self?.personBoxOverlay.videoSize = size
            self?.lastVideoFrameAt = Date()
            self?.videoFallbackImageView.isHidden = true
        }
        client.onConnected = { [weak self] in
            guard let self else { return }
            self.resetRemoteMap()
            self.resetRemoteRoute()
            self.selectChatPeer()
            self.lastVideoFrameAt = Date()
            self.lastVideoRecoveryAt = Date()
            self.updateConnectionUI()
            self.servoDataControllers.forEach { $0.setConnected(true) }
            self.modelPanel?.motors.connectionChanged()
            // Driving another robot now, so don't take over as the brain if this device's own board comes back.
            ESP32BLEManager.shared.cancelReconnect()
        }
        client.onDisconnected = { [weak self] in
            self?.resetRemoteMap()
            self?.resetRemoteRoute()
            self?.remoteServoIDs.removeAll()
            self?.remoteServoPositions.removeAll()
            self?.remoteServoStates.removeAll()
            self?.remoteServoAxisStatuses.removeAll()
            self?.servoDataControllers.forEach { $0.setConnected(false) }
            self?.modelPanel?.motors.connectionChanged()
            self?.stopSpeechRecognition()
            self?.interruptChat()
            self?.stopJoystickDrive()
            self?.updateConnectionUI()
        }
    }

    private func startAutoConnect() {
        client.connectSelectedHost()
    }

    private func updateConnectionUI(connected: Bool? = nil) {
        let isConnected = connected ?? client.isConnected
        mapView.isRobotConnected = isConnected
        videoPairingBackground.isHidden = isConnected
        videoEmptyState.isHidden = isConnected
        cameraVideoView.isHidden = !isConnected
        personBoxOverlay.isHidden = !isConnected
        if !isConnected {
            videoFallbackImageView.image = nil
            videoFallbackImageView.isHidden = true
        }
        updateRouteControls()
        nlCommandSendButton.isEnabled = client.isConnected
        nlCommandMicButton.isEnabled = client.isConnected
        nlCommandStopButton.isEnabled = client.isConnected
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--controller-checks") { return }
        #endif
        updatePairingActive(connected: isConnected)
    }

    private func updatePairingActive(connected: Bool? = nil) {
        let isConnected = connected ?? client.isConnected
        let active = isCurrentMode && !isConnected && !pairingSuspendedForSettings && view.window != nil && presentedViewController == nil
        if active { liveCamera.start() } else if isConnected { liveCamera.stop() } else { liveCamera.pause() }
        // Under Settings or a sheet the code stays good, so the same one is there afterwards.
        videoPairingController.setPairingActive(active, keepingCode: isCurrentMode && !isConnected)
    }

    #if DEBUG
    var showsPairingCode: Bool { videoPairingController.showsCodeOrSpinner }
    #endif

    private func resetRemoteMap() {
        remoteGrid.clear()
        mapView.resetInitialHeading()
        mapCompassView.heading = 0
        mapCompassView.bearingDegrees = -1
        mapView.setNeedsDisplay()
        meshVoxelView.refresh()
    }

    private func resetRemoteRoute() {
        mapView.clearRouteWaypoints()
        navigationState = "idle"
        updateRouteControls()
    }

    private func updateRouteControls(connected: Bool? = nil) {
        let hasRoute = (connected ?? client.isConnected) && !mapView.routeWaypoints.isEmpty
        runButton.isHidden = !hasRoute || navigationState == "navigating"
        pauseButton.isHidden = !hasRoute || navigationState != "navigating"
        clearButton.isHidden = !hasRoute
    }

    private func handleRemoteMessage(_ message: RemoteMessage) {
        switch message.type {
        case "navigationEvent":
            receiveChatEvent(message)
        case "cameraFrame":
            break
        case "mapState":
            if let pose = message.pose {
                remoteGrid.devicePosition = DevicePosition(x: pose.x, y: pose.y, z: pose.z, heading: pose.heading)
                mapView.initialHeading = pose.mapReferenceHeading
                mapView.compassBearingDegrees = pose.compassBearingDeg ?? -1
                mapCompassView.heading = CGFloat(pose.heading - pose.mapReferenceHeading)
                mapCompassView.bearingDegrees = pose.compassBearingDeg ?? -1
            }
            mapView.routeWaypoints = message.routeWaypoints?.map { ($0.x, $0.y) } ?? mapView.routeWaypoints
            mapView.plannedPath = message.plannedPath?.map { ($0.x, $0.y) } ?? mapView.plannedPath
            mapView.routePreviewPaths = message.routePreviewPaths?.map { segment in
                segment.map { ($0.x, $0.y) }
            } ?? mapView.routePreviewPaths
            mapView.activeRouteWaypointIndex = message.activeRouteWaypointIndex ?? mapView.activeRouteWaypointIndex
            mapView.setNeedsDisplay()
            if !meshVoxelView.isHidden { meshVoxelView.refresh() }
            navigationState = message.navState ?? navigationState
            updateRouteControls()
        case "gridUpdate":
            applyGridUpdate(message.grid)
        case "gridReset":
            resetRemoteMap()
        case "meshAnchors":
            if let anchors = message.meshAnchors, !anchors.isEmpty {
                meshVoxelView.updateMeshAnchors(anchors)
            }
        case "personBoxes":
            personBoxOverlay.people = message.personBoxes ?? []
        case "servoList":
            remoteServoIDs = message.servoIDs ?? []
            modelPanel?.motors.updateIDs(remoteServoIDs)
            servoDataControllers.forEach { $0.updateServoIDs(remoteServoIDs) }
        case "servoState":
            if let remoteState = message.servoState {
                let state = remoteState.asServoState
                remoteServoStates[state.id] = state
                modelPanel?.motors.receive(state)
                servoDataControllers.forEach { $0.applyServoState(state) }
            }
        case "servoPositions":
            if let samples = message.servoPositions {
                var positions: [UInt8: UInt16] = [:]
                samples.forEach { positions[$0.id] = $0.position }
                remoteServoPositions.merge(positions) { _, new in new }
                servoDataControllers.forEach { $0.applyServoPositions(positions) }
            }
        case "servoAxisStatus":
            if let remoteStatus = message.servoAxisStatus {
                let status = remoteStatus.asServoAxisStatus
                remoteServoAxisStatuses[status.id] = status
                modelPanel?.motors.receive(status)
                servoDataControllers.forEach { $0.applyServoAxisStatus(status) }
            }
        case "status":
            break
        default:
            break
        }
    }

    private func applyGridUpdate(_ update: RemoteGridUpdate?) {
        guard let update else { return }
        var freeCells: [(x: Float, y: Float, classification: MeshClassification)] = []
        var occupiedCells: [(x: Float, y: Float, height: Float, classification: MeshClassification)] = []
        freeCells.reserveCapacity(update.cells.count)
        occupiedCells.reserveCapacity(update.cells.count)

        for cell in update.cells {
            let classification = MeshClassification(rawValue: cell.classification) ?? .none
            switch CellState(rawValue: cell.state) ?? .unknown {
            case .free:
                freeCells.append((x: cell.x, y: cell.y, classification: classification))
            case .occupied:
                occupiedCells.append((x: cell.x, y: cell.y, height: cell.height, classification: classification))
            case .unknown:
                break
            }
        }

        if !freeCells.isEmpty {
            remoteGrid.markFreeBatchWithClassification(freeCells)
        }
        if !occupiedCells.isEmpty {
            remoteGrid.markOccupiedBatchWithClassification(occupiedCells)
        }
        mapView.setNeedsDisplay()
        if !meshVoxelView.isHidden { meshVoxelView.refresh() }
    }

    // MARK: - Person follow / naming (controller → host)

    /// Tapping a person follows them; tapping the active person again cancels.
    private func sendFollowPerson(id: String) {
        if let box = personBoxOverlay.people.first(where: { $0.id == id }), box.isActive {
            client.send(RemoteMessage(type: "stopFollowing"))
            return
        }
        var message = RemoteMessage(type: "followPerson")
        message.personID = id
        client.send(message)
    }

    /// Prompt for a name and ask the host to save this person's embedding.
    private func promptNamePerson(id: String) {
        let existingName = personBoxOverlay.people.first(where: { $0.id == id })?.name
        let alert = UIAlertController(
            title: existingName == nil ? "Name this person" : "Rename person",
            message: "The robot will remember them and can follow them by name.",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "Name"
            tf.text = existingName
            tf.autocapitalizationType = .words
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let self = self else { return }
            let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return }
            var message = RemoteMessage(type: "namePerson")
            message.personID = id
            message.personName = name
            self.client.send(message)
        })
        present(alert, animated: true)
    }

    /// Ask the host to delete the saved person matching this box's name.
    private func sendDeleteNamedPerson(id: String) {
        guard let name = personBoxOverlay.people.first(where: { $0.id == id })?.name else { return }
        var message = RemoteMessage(type: "deleteNamedPerson")
        message.personName = name
        client.send(message)
    }

    @objc private func mapViewToggleTapped() {
        showingMesh.toggle()
        mapView.isHidden = showingMesh
        meshVoxelView.isHidden = !showingMesh
        updateMapToggleButton()
        if showingMesh { meshVoxelView.refresh() }
    }

    private func updateMapToggleButton() {
        let destination = showingMesh ? "2D" : "3D"
        var cfg = mapToggleButton.configuration ?? .plain()
        cfg.image = nil
        cfg.title = destination
        cfg.contentInsets = .zero
        mapToggleButton.configuration = cfg
        mapToggleButton.accessibilityLabel = "Switch to \(destination) Map"
        mapToggleButton.toolTip = "Switch to \(destination) Map"
    }

    @objc private func runRouteTapped() {
        client.send(RemoteMessage(type: "runRoute"))
    }

    @objc private func pauseRouteTapped() {
        client.send(RemoteMessage(type: "pauseRoute"))
    }

    @objc private func clearRouteTapped() {
        resetRemoteRoute()
        client.send(RemoteMessage(type: "clearRoute"))
    }

    @objc private func settingsTapped() {
        stopKeyboardDriveIfNeeded()
        pairingSuspendedForSettings = true
        updatePairingActive()
        SettingsPanelViewController.open(makeSettings(), from: self)
    }

    func makeSettings() -> ModeSettings {
        #if targetEnvironment(macCatalyst)
        let settings = RemoteControlSettingsViewController(client: client, discoveredHosts: discoveredHosts, mode: .settings)
        #else
        let settings = RemoteControlSettingsViewController(client: client, discoveredHosts: discoveredHosts)
        #endif
        configurePairingHandoff(settings)
        settingsViewController = settings
        settings.seedServoData(ids: remoteServoIDs, positions: remoteServoPositions, states: remoteServoStates, axisStatuses: remoteServoAxisStatuses)
        settings.setConnected(client.isConnected)
        return settings
    }

    private func configurePairingHandoff(_ settings: RemoteControlSettingsViewController) {
        settings.onPanelVisibilityChanged = { [weak self] visible in
            self?.pairingSuspendedForSettings = visible
            if visible { self?.videoPairingController.setPairingActive(false, keepingCode: true) }
            else {
                Task { @MainActor [weak self] in
                    await Task.yield()
                    self?.updateConnectionUI()
                }
            }
        }
    }

    private func appendChat(_ text: String) {
        chatEntries.append(ChatEntry(commandID: nil, command: "", response: text, terminal: true))
        renderChat()
    }

    private func renderChat() {
        let nearBottom = transcriptView.contentOffset.y + transcriptView.bounds.height >= transcriptView.contentSize.height - 60
        if chatEntries.count > 300 { chatEntries.removeFirst(chatEntries.count - 300) }
        transcriptView.text = chatEntries.map { entry in
            entry.command.isEmpty ? entry.response : "You: \(entry.command)\nRobot: \(entry.response)"
        }.joined(separator: "\n\n")
        nlCommandStopButton.isHidden = activeCommandID == nil
        #if !targetEnvironment(macCatalyst)
        // The box grows with the conversation, up to a few lines; the rest scrolls.
        transcriptView.isHidden = chatEntries.isEmpty
        let width = transcriptView.bounds.width > 0 ? transcriptView.bounds.width : max(chatBox.bounds.width - 24, 200)
        transcriptHeight.constant = min(Self.transcriptMaxHeight, ceil(transcriptView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
        chatBox.layoutIfNeeded()
        #endif
        if nearBottom, !transcriptView.text.isEmpty {
            transcriptView.scrollRangeToVisible(NSRange(location: (transcriptView.text as NSString).length - 1, length: 1))
        }
    }

    private func selectChatPeer() {
        let peerID = RemoteControlIrohSession.shared.connectedPeer?.id
        guard peerID != chatPeerID else { return }
        if let chatPeerID { chatHistory[chatPeerID] = chatEntries }
        chatPeerID = peerID
        chatEntries = peerID.flatMap { chatHistory[$0] } ?? []
        activeCommandID = nil
        receivedChatEvents.removeAll()
        renderChat()
    }

    private func interruptChat() {
        for index in chatEntries.indices where !chatEntries[index].terminal {
            chatEntries[index].response = "Connection lost. Outcome unknown; command will not be resent."
            chatEntries[index].terminal = true
        }
        activeCommandID = nil
        renderChat()
    }

    private func receiveChatEvent(_ message: RemoteMessage) {
        guard let commandID = message.commandID, let event = message.navigationEvent,
              let text = message.message,
              let index = chatEntries.firstIndex(where: { $0.commandID == commandID }),
              !chatEntries[index].terminal else { return }
        if let eventID = message.eventID {
            guard receivedChatEvents.insert(eventID).inserted else { return }
            if receivedChatEvents.count > 1024 { receivedChatEvents = [eventID] }
        }
        chatEntries[index].response = text
        chatEntries[index].terminal = ["arrived", "completed", "stopped", "error"].contains(event)
        if chatEntries[index].terminal, activeCommandID == commandID { activeCommandID = nil }
        renderChat()
    }

    @objc private func tabButtonHovered(_ gesture: UIHoverGestureRecognizer) {
        guard let button = gesture.view else { return }
        let hovering = gesture.state == .began || gesture.state == .changed
        UIView.animate(withDuration: 0.12) {
            button.backgroundColor = hovering ? UIColor.white.withAlphaComponent(0.18) : .clear
            button.layer.cornerRadius = hovering ? 12 : 0
            button.transform = hovering ? CGAffineTransform(scaleX: 1.08, y: 1.08) : .identity
        }
    }

    @objc private func chatTapped() {
        stopKeyboardDriveIfNeeded()
        #if targetEnvironment(macCatalyst)
        guard let scene = view.window?.windowScene else { return }
        PanelWindows.shared.open(.chat, from: scene) { chatPanel }
        #else
        setChatOpen(true)
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    /// Shows the chat box where the toolbar and joystick were, or puts them back.
    private func setChatOpen(_ open: Bool, animated: Bool = true) {
        guard open != chatIsOpen else { return }
        if open {
            stopKeyboardDriveIfNeeded()
        } else {
            stopSpeechRecognition()
            nlCommandField.resignFirstResponder()
        }
        let change = {
            self.chatBox.isHidden = !open
            self.bottomControls.isHidden = open
            self.joystickView.isHidden = open
        }
        if animated, view.window != nil {
            UIView.transition(with: view, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: change)
        } else {
            change()
        }
        if open {
            renderChat()
            nlCommandField.becomeFirstResponder()
        }
    }
    #endif

    @objc private func modelTapped() {
        openModel()
    }

    private func openModel() {
        stopKeyboardDriveIfNeeded()
        #if targetEnvironment(macCatalyst)
        guard let scene = view.window?.windowScene else { return }
        PanelWindows.shared.open(.model, from: scene) { makeModelPanel() }
        #else
        let panel = makeModelPanel()
        present(panel, animated: true)
        #endif
    }

    private func makeModelPanel() -> RobotModelViewController {
        let panel = RobotModelViewController(motors: makeModelMotors())
        modelPanel = panel
        return panel
    }

    func attach(_ editor: RobotModelViewController) {
        modelPanel = editor
        editor.use(makeModelMotors())
    }

    private func makeModelMotors() -> RobotRigMotorController {
        let motors = RobotRigMotorController(commander: RemoteServoCommander(client: client),
            connectionAvailable: { [weak client] in client?.isConnected == true },
            robotIdentity: { RemoteControlIrohSession.shared.connectedPeer.map { "iroh:\($0.id)" } },
            connectionIdentity: { RemoteControlIrohSession.shared.sessionID.uuidString })
        motors.updateIDs(remoteServoIDs)
        return motors
    }

    private func handleKeyboardDrive(_ vector: KeyboardDriveVector?) -> Bool {
        guard let vector else { return false }
        if vector.isActive {
            client.sendDrive(x: vector.x, y: vector.y)
        } else {
            client.sendStopDrive()
        }
        return true
    }

    private func stopKeyboardDriveIfNeeded() {
        _ = handleKeyboardDrive(keyboardDriveState.reset())
        if joystickVector != nil { stopJoystickDrive() }
    }

    /// The host stops the motors 0.75 s after the last drive command, so a held joystick keeps repeating its position.
    private func joystickMoved(x: Float, y: Float) {
        joystickVector = (x, y)
        client.sendDrive(x: x, y: y)
        guard joystickTimer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let vector = self.joystickVector else { return }
                self.client.sendDrive(x: vector.x, y: vector.y)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        joystickTimer = timer
    }

    private func stopJoystickDrive() {
        joystickTimer?.invalidate()
        joystickTimer = nil
        joystickVector = nil
        client.sendStopDrive()
    }

    // MARK: - NL Command Bar

    private func setupNLCommandBar() {
        chatModelButton.translatesAutoresizingMaskIntoConstraints = false
        chatModelButton.accessibilityHint = "Chooses the model that runs navigation commands"
        chatModelButton.toolTip = "AI Model"
        chatModelButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.stopSpeechRecognition()
            #if targetEnvironment(macCatalyst)
            self.chatPanel.present(AISettingsViewController.makeSheet(), animated: true)
            #else
            self.nlCommandField.resignFirstResponder()
            self.present(AISettingsViewController.makeSheet(), animated: true)
            #endif
        }, for: .touchUpInside)
        updateChatModelButton()
        NotificationCenter.default.addObserver(forName: .aiSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateChatModelButton() }
        }
        transcriptView.translatesAutoresizingMaskIntoConstraints = false
        transcriptView.isEditable = false
        transcriptView.backgroundColor = .clear
        transcriptView.textColor = .white
        transcriptView.font = .systemFont(ofSize: 16)
        transcriptView.accessibilityLabel = "Navigation conversation"

        nlCommandField.translatesAutoresizingMaskIntoConstraints = false
        nlCommandField.textColor = .white
        nlCommandField.returnKeyType = .send
        nlCommandField.delegate = self
        nlCommandField.attributedPlaceholder = NSAttributedString(
            string: "Send a command to the robot…",
            attributes: [.foregroundColor: UIColor(white: 1, alpha: 0.45)]
        )

        var micCfg = UIButton.Configuration.plain()
        micCfg.image = UIImage(systemName: "mic.fill")
        micCfg.baseForegroundColor = .white
        nlCommandMicButton.translatesAutoresizingMaskIntoConstraints = false
        nlCommandMicButton.configuration = micCfg
        nlCommandMicButton.addTarget(self, action: #selector(nlMicTapped), for: .touchUpInside)

        var sendCfg = UIButton.Configuration.plain()
        sendCfg.image = UIImage(systemName: "arrow.up.circle.fill")
        sendCfg.baseForegroundColor = UIColor(red: 0.3, green: 0.7, blue: 1.0, alpha: 1)
        nlCommandSendButton.translatesAutoresizingMaskIntoConstraints = false
        nlCommandSendButton.configuration = sendCfg
        nlCommandSendButton.addTarget(self, action: #selector(nlSendTapped), for: .touchUpInside)

        var stopCfg = UIButton.Configuration.plain()
        stopCfg.image = UIImage(systemName: "stop.circle.fill")
        stopCfg.baseForegroundColor = UIColor(red: 1.0, green: 0.4, blue: 0.4, alpha: 1)
        nlCommandStopButton.translatesAutoresizingMaskIntoConstraints = false
        nlCommandStopButton.configuration = stopCfg
        nlCommandStopButton.isHidden = true
        nlCommandStopButton.addTarget(self, action: #selector(nlStopTapped), for: .touchUpInside)
        for (button, title) in [(nlCommandMicButton, "Dictate"), (nlCommandSendButton, "Send"), (nlCommandStopButton, "Stop Navigation")] {
            button.accessibilityLabel = title
            button.toolTip = title
        }
        #if targetEnvironment(macCatalyst)
        setupChatPanel()
        #else
        setupChatBox()
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    /// The conversation so far, the message field with a close button, then the model, dictation and send.
    private func setupChatBox() {
        chatBox.translatesAutoresizingMaskIntoConstraints = false
        chatBox.cornerConfiguration = .corners(radius: .fixed(24))
        chatBox.overrideUserInterfaceStyle = .dark
        chatBox.isHidden = true
        view.addSubview(chatBox)

        var closeCfg = UIButton.Configuration.plain()
        closeCfg.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        closeCfg.baseForegroundColor = .white
        chatCloseButton.configuration = closeCfg
        chatCloseButton.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        chatCloseButton.layer.cornerRadius = 16
        chatCloseButton.accessibilityLabel = "Close Chat"
        chatCloseButton.addAction(UIAction { [weak self] _ in self?.setChatOpen(false) }, for: .touchUpInside)

        transcriptView.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        transcriptView.textContainer.lineFragmentPadding = 0
        transcriptView.font = .systemFont(ofSize: 15)
        transcriptView.isHidden = true
        nlCommandField.font = .systemFont(ofSize: 17)
        nlCommandField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let fieldRow = UIStackView(arrangedSubviews: [nlCommandField, chatCloseButton])
        fieldRow.spacing = 8
        fieldRow.alignment = .center
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        chatModelButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let controls = UIStackView(arrangedSubviews: [chatModelButton, spacer, nlCommandMicButton, nlCommandStopButton, nlCommandSendButton])
        controls.spacing = 4
        controls.alignment = .center
        nlCommandBar.translatesAutoresizingMaskIntoConstraints = false
        let rows = UIStackView(arrangedSubviews: [transcriptView, fieldRow, controls])
        rows.translatesAutoresizingMaskIntoConstraints = false
        rows.axis = .vertical
        rows.spacing = 6
        nlCommandBar.addSubview(rows)
        chatBox.contentView.addSubview(nlCommandBar)
        for symbolButton in [nlCommandMicButton, nlCommandSendButton, nlCommandStopButton] {
            symbolButton.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: symbolButton === nlCommandMicButton ? 17 : 26)
            symbolButton.configuration?.contentInsets = .zero
        }

        let fill = chatBox.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -24)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            chatBox.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            chatBox.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            chatBox.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            chatBox.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
            fill,
            nlCommandBar.topAnchor.constraint(equalTo: chatBox.contentView.topAnchor, constant: 10),
            nlCommandBar.bottomAnchor.constraint(equalTo: chatBox.contentView.bottomAnchor, constant: -10),
            nlCommandBar.leadingAnchor.constraint(equalTo: chatBox.contentView.leadingAnchor, constant: 14),
            nlCommandBar.trailingAnchor.constraint(equalTo: chatBox.contentView.trailingAnchor, constant: -10),
            rows.topAnchor.constraint(equalTo: nlCommandBar.topAnchor),
            rows.bottomAnchor.constraint(equalTo: nlCommandBar.bottomAnchor),
            rows.leadingAnchor.constraint(equalTo: nlCommandBar.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: nlCommandBar.trailingAnchor),
            transcriptHeight,
            nlCommandField.heightAnchor.constraint(equalToConstant: 36),
            chatCloseButton.widthAnchor.constraint(equalToConstant: 32),
            chatCloseButton.heightAnchor.constraint(equalToConstant: 32),
            chatModelButton.heightAnchor.constraint(equalToConstant: 32),
            nlCommandMicButton.widthAnchor.constraint(equalToConstant: 36),
            nlCommandMicButton.heightAnchor.constraint(equalToConstant: 36),
            nlCommandSendButton.widthAnchor.constraint(equalToConstant: 36),
            nlCommandSendButton.heightAnchor.constraint(equalToConstant: 36),
            nlCommandStopButton.widthAnchor.constraint(equalToConstant: 36),
            nlCommandStopButton.heightAnchor.constraint(equalToConstant: 36)
        ])
    }
    #else
    private func setupChatPanel() {
        chatPanel.loadViewIfNeeded()
        chatPanel.view.backgroundColor = UIColor(white: 0.08, alpha: 1)
        chatPanel.onPanelVisibilityChanged = { [weak self] visible in
            if !visible { self?.stopSpeechRecognition() }
        }
        chatPanel.onPanelResignKey = { [weak self] in self?.stopSpeechRecognition() }
        let close = UIButton(type: .system)
        configureIconGlassButton(close, systemImageName: "xmark")
        close.accessibilityLabel = "Close Chat"
        close.toolTip = "Close Chat"
        close.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            PanelPresentation.close(self.chatPanel)
        }, for: .touchUpInside)
        chatPanel.view.addSubview(close)
        chatPanel.view.addSubview(chatModelButton)
        chatPanel.view.addSubview(transcriptView)
        nlCommandBar.translatesAutoresizingMaskIntoConstraints = false
        nlCommandBar.backgroundColor = UIColor(white: 0.08, alpha: 1)
        chatPanel.view.addSubview(nlCommandBar)
        nlCommandField.backgroundColor = UIColor(white: 0.18, alpha: 1)
        nlCommandField.font = .systemFont(ofSize: 15)
        nlCommandField.layer.cornerRadius = 10
        nlCommandField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        nlCommandField.leftViewMode = .always
        nlCommandBar.addSubview(nlCommandField)
        nlCommandBar.addSubview(nlCommandMicButton)
        nlCommandBar.addSubview(nlCommandSendButton)
        nlCommandBar.addSubview(nlCommandStopButton)

        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: chatPanel.view.safeAreaLayoutGuide.topAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: chatPanel.view.trailingAnchor, constant: -12),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            chatModelButton.leadingAnchor.constraint(equalTo: chatPanel.view.leadingAnchor, constant: 12),
            chatModelButton.centerYAnchor.constraint(equalTo: close.centerYAnchor),
            chatModelButton.heightAnchor.constraint(equalToConstant: 44),
            chatModelButton.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -8),
            transcriptView.topAnchor.constraint(equalTo: close.bottomAnchor, constant: 8),
            transcriptView.leadingAnchor.constraint(equalTo: chatPanel.view.leadingAnchor, constant: 12),
            transcriptView.trailingAnchor.constraint(equalTo: chatPanel.view.trailingAnchor, constant: -12),
            transcriptView.bottomAnchor.constraint(equalTo: nlCommandBar.topAnchor, constant: -8),
            nlCommandBar.leadingAnchor.constraint(equalTo: chatPanel.view.leadingAnchor),
            nlCommandBar.trailingAnchor.constraint(equalTo: chatPanel.view.trailingAnchor),
            nlCommandBar.bottomAnchor.constraint(equalTo: chatPanel.view.keyboardLayoutGuide.topAnchor),
            nlCommandBar.heightAnchor.constraint(equalToConstant: 52),

            nlCommandStopButton.trailingAnchor.constraint(equalTo: nlCommandBar.trailingAnchor, constant: -10),
            nlCommandStopButton.centerYAnchor.constraint(equalTo: nlCommandBar.centerYAnchor),
            nlCommandStopButton.widthAnchor.constraint(equalToConstant: 40),
            nlCommandStopButton.heightAnchor.constraint(equalToConstant: 40),

            nlCommandSendButton.trailingAnchor.constraint(equalTo: nlCommandStopButton.leadingAnchor, constant: -2),
            nlCommandSendButton.centerYAnchor.constraint(equalTo: nlCommandBar.centerYAnchor),
            nlCommandSendButton.widthAnchor.constraint(equalToConstant: 40),
            nlCommandSendButton.heightAnchor.constraint(equalToConstant: 40),

            nlCommandMicButton.trailingAnchor.constraint(equalTo: nlCommandSendButton.leadingAnchor, constant: -2),
            nlCommandMicButton.centerYAnchor.constraint(equalTo: nlCommandBar.centerYAnchor),
            nlCommandMicButton.widthAnchor.constraint(equalToConstant: 40),
            nlCommandMicButton.heightAnchor.constraint(equalToConstant: 40),

            nlCommandField.leadingAnchor.constraint(equalTo: nlCommandBar.leadingAnchor, constant: 10),
            nlCommandField.trailingAnchor.constraint(equalTo: nlCommandMicButton.leadingAnchor, constant: -6),
            nlCommandField.centerYAnchor.constraint(equalTo: nlCommandBar.centerYAnchor),
            nlCommandField.heightAnchor.constraint(equalToConstant: 36),
        ])
    }
    #endif

    /// The pill in Chat's corner names the model in use and opens AI settings.
    private func updateChatModelButton() {
        let store = AISettingsStore.shared
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "sparkles")
        configuration.imagePadding = 6
        configuration.title = store.provider.title
        if store.provider == .aiProxy, store.proxyServer == .test { configuration.title = "Intelligram · TEST" }
        configuration.baseForegroundColor = store.setupProblem == nil ? .white : .systemOrange
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        configuration.titleLineBreakMode = .byTruncatingTail
        #if targetEnvironment(macCatalyst)
        chatModelButton.configuration = configuration
        chatModelButton.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        chatModelButton.layer.cornerRadius = 12
        chatModelButton.layer.borderWidth = 1
        chatModelButton.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        #else
        // A capsule that leads to the settings, like the other apps' message boxes.
        var title = AttributedString(configuration.title ?? "")
        title.font = .systemFont(ofSize: 13, weight: .medium)
        configuration.attributedTitle = title
        configuration.image = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 4
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
        chatModelButton.configuration = configuration
        chatModelButton.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        chatModelButton.layer.cornerRadius = 16
        #endif
        chatModelButton.accessibilityLabel = "AI Model: \(store.provider.title)"
    }

    @objc private func nlMicTapped() {
        if isRecording {
            stopSpeechRecognition()
        } else {
            startSpeechRecognition()
        }
    }

    @objc private func nlSendTapped() {
        sendNLCommand()
    }

    @objc private func nlStopTapped() {
        guard let activeCommandID else { return }
        client.sendStopNLCommand(commandID: activeCommandID)
        nlCommandField.text = nil
    }

    private func sendNLCommand() {
        stopSpeechRecognition()
        guard client.isConnected else { return }
        guard let text = nlCommandField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        // A provider that still needs its key doesn't fall back to another model behind the user's back.
        if let problem = AISettingsStore.shared.setupProblem {
            appendChat(problem)
            return
        }
        let commandID = UUID()
        activeCommandID = commandID
        chatEntries.append(ChatEntry(commandID: commandID, command: text,
            response: "Sent. Awaiting host feedback.", terminal: false))
        renderChat()
        client.sendNLCommand(text, commandID: commandID, modelAccess: AISettingsStore.shared.access)
        nlCommandField.resignFirstResponder()
        nlCommandField.text = nil
        nlCommandStopButton.isHidden = false
    }

    // MARK: - Speech Recognition

    private func startSpeechRecognition() {
        let generation = UUID()
        speechGeneration = generation
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard let self, self.speechGeneration == generation, self.chatIsOpen else { return }
                guard status == .authorized else { self.appendChat("Microphone: speech recognition permission denied."); return }
                self.beginSpeechCapture()
            }
        }
    }

    private func beginSpeechCapture() {
        guard audioEngine == nil, !isRecording, client.isConnected else { return }
        sfRecognizer = SFSpeechRecognizer()
        guard let recognizer = sfRecognizer, recognizer.isAvailable else {
            appendChat("Speech recognition is unavailable.")
            return
        }

        do {
            try AVAudioSession.sharedInstance().setCategory(.record, mode: .measurement, options: .duckOthers)
            try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            audioEngine = engine
            let inputNode = engine.inputNode
            let format = inputNode.inputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw NSError(domain: "SpeechRecognition", code: -2, userInfo: [NSLocalizedDescriptionKey: "Microphone input is unavailable"])
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            sfRequest = request
            request.shouldReportPartialResults = true

            sfTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self else { return }
                if let result {
                    self.nlCommandField.text = result.bestTranscription.formattedString
                }
                if result?.isFinal == true || error != nil {
                    self.stopSpeechRecognition()
                }
            }

            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                self?.sfRequest?.append(buffer)
            }

            engine.prepare()
            try engine.start()
            isRecording = true
            updateMicButtonAppearance()
        } catch {
            appendChat("Microphone: \(error.localizedDescription)")
            stopSpeechRecognition()
        }
    }

    private func stopSpeechRecognition() {
        speechGeneration = UUID()
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        sfRequest?.endAudio()
        sfTask?.cancel()
        audioEngine = nil
        sfRequest = nil
        sfTask = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        updateMicButtonAppearance()
    }

    private func updateMicButtonAppearance() {
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: isRecording ? "mic.slash.fill" : "mic.fill")
        cfg.baseForegroundColor = isRecording ? UIColor(red: 1.0, green: 0.4, blue: 0.4, alpha: 1) : .white
        nlCommandMicButton.configuration = cfg
    }

    #if DEBUG
    private var controllerChecksStarted = false

    private func runControllerChecks() async {
        guard !controllerChecksStarted else { return }
        controllerChecksStarted = true
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ControllerChecks")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            func capture(_ name: String, root: UIView) throws {
                root.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: root.bounds).image { _ in root.drawHierarchy(in: root.bounds, afterScreenUpdates: true) }
                try image.pngData()?.write(to: folder.appendingPathComponent(name + ".png"))
            }
            precondition(runButton.isHidden && pauseButton.isHidden && clearButton.isHidden)
            #if targetEnvironment(macCatalyst)
            precondition(nlCommandBar.superview === chatPanel.view)
            #else
            precondition(nlCommandBar.superview === chatBox.contentView && chatBox.isHidden)
            #endif
            precondition(!videoEmptyState.isHidden && cameraVideoView.isHidden && personBoxOverlay.isHidden)
            videoPairingController.prepareEmbeddedChecks()
            try capture("controller-empty", root: view)
            mapView.routeWaypoints = [(0, 1), (1, 2)]
            updateConnectionUI(connected: true)
            precondition(videoEmptyState.isHidden && !cameraVideoView.isHidden && !personBoxOverlay.isHidden)
            for state in ["idle", "routePaused", "paused", "arrived", "following", "followPaused"] {
                navigationState = state
                updateRouteControls(connected: true)
                precondition(!runButton.isHidden && pauseButton.isHidden && !clearButton.isHidden)
            }
            navigationState = "navigating"
            updateRouteControls(connected: true)
            precondition(runButton.isHidden && !pauseButton.isHidden && !clearButton.isHidden)
            try capture("controller-route", root: view)
            for button in [chatButton, modelButton, settingsButton, pauseButton, clearButton] {
                precondition(button.bounds.width >= button.intrinsicContentSize.width, "The toolbar titles fit")
            }
            let originalBounds = view.bounds
            for size in [CGSize(width: 390, height: 844), CGSize(width: 1024, height: 700), CGSize(width: 600, height: 400), CGSize(width: 458, height: 667)] {
                // The last is iPhone Duo's outer screen, with the clock down its trailing edge.
                additionalSafeAreaInsets = .zero
                view.layoutIfNeeded()
                if size.width == 458 { additionalSafeAreaInsets = UIEdgeInsets(top: -view.safeAreaInsets.top, left: 0, bottom: 0, right: 83) }
                view.bounds = CGRect(origin: .zero, size: size)
                updateContentLayoutIfNeeded(force: true)
                view.setNeedsLayout()
                view.layoutIfNeeded()
                precondition(cameraVideoView.bounds.height > 0 && mapView.bounds.height >= 120)
                precondition(mapToggleButton.frame.maxY <= mapView.frame.maxY)
                precondition(bottomControls.frame.minX >= 0 && bottomControls.frame.maxX <= view.bounds.width)
                precondition(abs(cameraVideoView.frame.minY - view.bounds.minY) < 1)
                precondition(abs(mapView.frame.maxY - view.bounds.maxY) < 1)
                precondition(abs(mapView.frame.maxX - view.bounds.maxX) < 1)
                precondition(abs(cameraVideoView.frame.minX - view.bounds.minX) < 1)
                precondition(abs(bottomControls.frame.minX - view.bounds.minX - view.safeAreaInsets.left * (usesWideContentLayout ? 1 : 0) - 12) < 1, "The toolbar sits at the leading edge")
                precondition(abs(joystickView.frame.maxY - bottomControls.frame.maxY) < 1 || joystickView.frame.maxY <= bottomControls.frame.minY - 11,
                             "The joystick sits beside the toolbar, or above it when there is no room")
                precondition(meshVoxelView.frame == mapView.frame)
                precondition(!mapView.showsCompass && !mapCompassView.isHidden)
                precondition(abs(mapToggleButton.frame.midY - mapCompassView.frame.midY) < 1)
                precondition(mapToggleButton.frame.maxX <= mapCompassView.frame.minX + 1 && mapToggleButton.frame.minX >= mapView.frame.minX)
                precondition(mapView.frame.contains(joystickView.frame) && joystickView.isUserInteractionEnabled)
                precondition(!joystickView.frame.intersects(bottomControls.frame) && !joystickView.frame.intersects(mapToggleButton.frame))
                precondition(abs(mapView.frame.maxX - view.safeAreaInsets.right * (usesWideContentLayout ? 1 : 0) - mapCompassView.frame.midX - MapCompassView.compassInset) < 1)
                precondition(mapToggleButton.configuration?.title == "3D")
                mapViewToggleTapped()
                precondition(mapView.isHidden && !meshVoxelView.isHidden && !mapCompassView.isHidden)
                precondition(mapToggleButton.configuration?.title == "2D")
                try capture("controller-3d-\(Int(size.width))x\(Int(size.height))", root: view)
                mapViewToggleTapped()
                precondition(!mapView.isHidden && meshVoxelView.isHidden)
                precondition(mapToggleButton.configuration?.title == "3D")
                precondition(chatButton.backgroundColor == .clear && chatButton.layer.borderWidth == 0)
                try capture("controller-\(Int(size.width))x\(Int(size.height))", root: view)
                videoFallbackImageView.image = UIImage(systemName: "video")
                videoFallbackImageView.isHidden = false
                updateConnectionUI(connected: false)
                view.layoutIfNeeded()
                precondition(!videoEmptyState.isHidden && cameraVideoView.isHidden && personBoxOverlay.isHidden)
                precondition(joystickView.isUserInteractionEnabled && joystickView.alpha == 1, "The joystick still moves while disconnected")
                precondition(videoFallbackImageView.image == nil && videoFallbackImageView.isHidden)
                precondition(videoEmptyState.frame.minY == cameraVideoView.frame.minY)
                precondition(videoEmptyState.frame.maxY <= cameraVideoView.frame.maxY)
                precondition(videoEmptyState.frame.maxY <= bottomControls.frame.minY)
                precondition(videoEmptyState.bounds.height > 0)
                precondition(!videoPairingBackground.isHidden && videoPairingBackground.frame == cameraVideoView.frame)
                videoPairingController.checkEmbeddedLayout()
                try capture("controller-disconnected-\(Int(size.width))x\(Int(size.height))", root: view)
                videoPairingController.checkEmbeddedSpinner()
                try capture("controller-connecting-\(Int(size.width))x\(Int(size.height))", root: view)
                liveCamera.simulate(UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { context in
                    // Bright and busy, the hardest case to read over.
                    for (index, color) in [UIColor.white, .systemYellow, .systemTeal, .lightGray].enumerated() {
                        color.setFill()
                        context.fill(CGRect(x: index * 100, y: 0, width: 100, height: 300))
                    }
                })
                try capture("controller-live-\(Int(size.width))x\(Int(size.height))", root: view)
                liveCamera.simulate(nil)
                videoPairingController.endEmbeddedSpinner()
                videoPairingController.checkEmbeddedScanner()
                try capture("controller-scanner-\(Int(size.width))x\(Int(size.height))", root: view)
                videoPairingController.prepareEmbeddedChecks()
                updateConnectionUI(connected: true)
                precondition(videoEmptyState.isHidden && !cameraVideoView.isHidden)
                precondition(videoPairingBackground.isHidden)
            }
            additionalSafeAreaInsets = .zero
            view.bounds = originalBounds
            updateContentLayoutIfNeeded(force: true)
            updateRouteControls(connected: false)
            precondition(runButton.isHidden && pauseButton.isHidden && clearButton.isHidden)
            resetRemoteRoute()
            precondition(mapView.routeWaypoints.isEmpty)
            let commandID = UUID()
            activeCommandID = commandID
            chatEntries = [ChatEntry(commandID: commandID, command: "Go to the doorway", response: "Sent", terminal: false)]
            var event = RemoteMessage(type: "navigationEvent")
            event.commandID = commandID
            event.eventID = UUID()
            event.navigationEvent = "progress"
            event.message = "Step 1: navigating..."
            let roundTrip = try JSONDecoder().decode(RemoteMessage.self, from: JSONEncoder().encode(event))
            receiveChatEvent(roundTrip)
            receiveChatEvent(roundTrip)
            precondition(chatEntries.count == 1 && chatEntries[0].response == event.message)
            event.eventID = UUID()
            event.navigationEvent = "arrived"
            event.message = "The navigation model reports arrival."
            receiveChatEvent(event)
            precondition(activeCommandID == nil && chatEntries[0].terminal)
            event.eventID = UUID()
            event.message = "Stale progress"
            receiveChatEvent(event)
            precondition(chatEntries[0].response != "Stale progress")
            chatEntries.append(ChatEntry(commandID: UUID(), command: "Go to the table", response: "Thinking...", terminal: false))
            interruptChat()
            precondition(chatEntries.allSatisfy(\.terminal))
            #if targetEnvironment(macCatalyst)
            guard let scene = view.window?.windowScene else { preconditionFailure("Missing test scene") }
            let chatWindow = UIWindow(windowScene: scene)
            chatWindow.rootViewController = chatPanel
            chatWindow.makeKeyAndVisible()
            chatPanel.view.setNeedsLayout()
            chatPanel.view.layoutIfNeeded()
            await Task.yield()
            chatPanel.view.layoutIfNeeded()
            precondition(transcriptView.bounds.height > 100)
            precondition(nlCommandBar.frame.minY >= transcriptView.frame.maxY)
            precondition(nlCommandBar.frame.maxY <= chatPanel.view.bounds.height)
            try capture("chat", root: chatPanel.view)
            chatWindow.isHidden = true
            chatWindow.rootViewController = nil
            #else
            // Chat takes the place of the toolbar and joystick, and gives it back.
            updateConnectionUI(connected: true)
            for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
                view.bounds = CGRect(origin: .zero, size: size)
                updateContentLayoutIfNeeded(force: true)
                setChatOpen(true, animated: false)
                view.layoutIfNeeded()
                precondition(!chatBox.isHidden && bottomControls.isHidden && joystickView.isHidden)
                precondition(!transcriptView.isHidden && transcriptView.bounds.height > 30 && transcriptView.bounds.height <= Self.transcriptMaxHeight)
                precondition(chatBox.frame.minX >= 12 && chatBox.frame.maxX <= view.bounds.width - 12 && chatBox.frame.maxY <= view.bounds.height - 12)
                precondition(chatBox.bounds.width <= 560 && chatBox.frame.minY > 0)
                precondition(chatCloseButton.convert(chatCloseButton.bounds, to: chatBox).maxX <= chatBox.bounds.width)
                precondition(chatModelButton.bounds.width > 40 && nlCommandField.bounds.width > 150)
                try capture("chat-\(Int(size.width))x\(Int(size.height))", root: view)
                chatCloseButton.sendActions(for: .touchUpInside)
                precondition(chatBox.isHidden && !bottomControls.isHidden && !joystickView.isHidden)
            }
            let conversation = chatEntries
            chatEntries = []
            setChatOpen(true, animated: false)
            view.layoutIfNeeded()
            precondition(transcriptView.isHidden, "An empty conversation takes no room")
            try capture("chat-empty", root: view)
            setChatOpen(false, animated: false)
            chatEntries = conversation
            view.bounds = originalBounds
            updateContentLayoutIfNeeded(force: true)
            #endif
            await NLNavigator.runLifecycleChecks()
            try await RemoteControlIrohSession.runPairingIsolationChecks()
            try "PASS: video empty state, stale frame clearing, reconnect, responsive empty state layout, route states, transcript correlation/deduplication, terminal events, disconnect, protocol round trip and navigation cancellation\n".write(to: folder.appendingPathComponent("results.txt"), atomically: true, encoding: .utf8)
            print("CONTROLLER_CHECKS_COMPLETE \(folder.path)")
            exit(0)
        } catch {
            print("CONTROLLER_CHECKS_FAILED \(error)")
            exit(1)
        }
    }
    #endif
}

extension RemoteControlViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === nlCommandField {
            sendNLCommand()
        }
        return true
    }
}

/// Relays `ServoCommanding` operations to the robot host over the remote link.
final class RemoteServoCommander: ServoCommanding {
    private let client: RemoteControlClientService

    init(client: RemoteControlClientService) {
        self.client = client
    }

    private func send(_ type: String, _ build: (inout RemoteMessage) -> Void = { _ in }) {
        var message = RemoteMessage(type: type)
        build(&message)
        client.send(message)
    }

    func rescanServos(from: UInt8, to: UInt8) { send("scanServos") { $0.from = from; $0.to = to } }
    func moveServo(id: UInt8, position: UInt16, speed: UInt16) { send("moveServo") { $0.id = id; $0.position = position; $0.speed = speed } }
    func moveDiscoveredServos(position: UInt16, speed: UInt16, acceleration: UInt8) { send("moveAllServos") { $0.position = position; $0.speed = speed; $0.acceleration = acceleration } }
    func setServoTorque(id: UInt8, enabled: Bool) { send("setServoTorque") { $0.id = id; $0.enabled = enabled } }
    func changeServoID(currentID: UInt8, newID: UInt8) { send("changeServoID") { $0.from = currentID; $0.to = newID } }
    func calibrateServoCenter(id: UInt8) { send("calibrateServoCenter") { $0.id = id } }
    func driveServoWheel(id: UInt8, speed: Int16, acceleration: UInt8) { send("driveServoWheel") { $0.id = id; $0.wheelSpeed = speed; $0.acceleration = acceleration } }
    func setServoPositionMode(id: UInt8) { send("setServoPositionMode") { $0.id = id } }
    func refreshServoState(id: UInt8) { send("refreshServoState") { $0.id = id } }
    func trackServoAxis(id: UInt8) { send("trackServoAxis") { $0.id = id } }
    func jogServo(id: UInt8, degrees: Double) { send("jogServo") { $0.id = id; $0.degrees = degrees } }
    func beginServoJog(id: UInt8, direction: ServoJogDirection, speed: UInt16) { send("beginServoJog") { $0.id = id; $0.direction = direction.rawValue; $0.speed = speed } }
    func stopServoMotion(id: UInt8) { send("stopServoMotion") { $0.id = id } }
    func markServoTravel(id: UInt8, _ mark: ServoTravelMark) { send("markServoTravel") { $0.id = id; $0.mark = mark.rawValue } }
    func moveServoToPercent(id: UInt8, percent: Double, speed: UInt16) { send("moveServoToPercent") { $0.id = id; $0.percent = percent; $0.speed = speed } }
    func moveServoToAngle(id: UInt8, degrees: Double) { send("moveServoToAngle") { $0.id = id; $0.degrees = degrees } }
    func refreshServoAxisStatus(id: UInt8) { send("refreshServoAxisStatus") { $0.id = id } }
    func gripServo(id: UInt8, percent: Double, maxLoad: UInt16) { send("gripServo") { $0.id = id; $0.percent = percent; $0.load = maxLoad } }
}

fileprivate func configureIconGlassButton(_ button: UIButton, systemImageName: String) {
    button.translatesAutoresizingMaskIntoConstraints = false

    var configuration = UIButton.Configuration.plain()
    configuration.image = UIImage(systemName: systemImageName)
    configuration.baseForegroundColor = .white
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
    button.configuration = configuration

    button.tintColor = .white
    button.backgroundColor = UIColor.white.withAlphaComponent(0.16)
    button.layer.cornerRadius = 12
    button.layer.borderWidth = 1
    button.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
    button.layer.shadowColor = UIColor.black.cgColor
    button.layer.shadowOpacity = 0.25
    button.layer.shadowRadius = 12
    button.layer.shadowOffset = CGSize(width: 0, height: 4)
}

