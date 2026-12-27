import UIKit
import AVFoundation
import Vision
import UniformTypeIdentifiers

final class RemoteConnectionStatusView: UIStackView {
    private let label = UILabel()
    private let disconnectButton = UIButton(type: .system)
    private let open: (UIViewController) -> Void

    init(open: @escaping (UIViewController) -> Void) {
        self.open = open
        super.init(frame: .zero)
        axis = .horizontal
        alignment = .center
        spacing = 8
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
        backgroundColor = UIColor(white: 0.12, alpha: 0.95)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        addArrangedSubview(label)
        let devices = UIButton(type: .system)
        devices.setImage(UIImage(systemName: "qrcode.viewfinder"), for: .normal)
        devices.accessibilityLabel = "Paired devices"
        devices.addTarget(self, action: #selector(showDevices), for: .touchUpInside)
        disconnectButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        disconnectButton.accessibilityLabel = "Disconnect controller"
        disconnectButton.addTarget(self, action: #selector(disconnect), for: .touchUpInside)
        for button in [devices, disconnectButton] {
            button.tintColor = .white
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            addArrangedSubview(button)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .remotePeersChanged, object: nil)
        refresh()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func refresh() {
        let transport = RemoteControlIrohSession.shared
        label.text = transport.connectedPeer.map { "Controller connected: \($0.name)" } ?? "No controller connected"
        label.textColor = transport.isConnected ? .systemGreen : .white
        disconnectButton.isEnabled = transport.isConnected
        disconnectButton.alpha = transport.isConnected ? 1 : 0.35
    }

    @objc private func disconnect() { RemoteControlIrohSession.shared.disconnect(byUser: true) }

    @objc private func showDevices() {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { open(controller); return }
            responder = current.next
        }
    }
}

/// While the board is looked for, its Bluetooth glyph pulses in blue.
private final class BoardButton: UIButton {
    var isLooking = false {
        didSet {
            guard isLooking != oldValue else { return }
            configuration?.imageColorTransformer = isLooking ? UIConfigurationColorTransformer { _ in .systemBlue } : nil
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let imageView else { return }
        if isLooking {
            guard imageView.layer.animation(forKey: "pulse") == nil else { return }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.35
            pulse.duration = 0.8
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            // Survives the app going to the background.
            pulse.isRemovedOnCompletion = false
            imageView.layer.add(pulse, forKey: "pulse")
        } else {
            imageView.layer.removeAnimation(forKey: "pulse")
        }
    }
}

final class RemotePairingViewController: UITableViewController, AVCaptureMetadataOutputObjectsDelegate, UIDocumentPickerDelegate {
    private let transport = RemoteControlIrohSession.shared
    private let frameProvider: (() -> CVPixelBuffer?)?
    private let embedded: Bool
    private var pairingActive = false
    private let pairingSurface = UIView()
    private let cameraSurface = UIView()
    private let invitationContent = UIScrollView()
    private let scannerControls = UIStackView()
    private let pairingActions = UIStackView()
    /// Connects the robot's ESP32 board to this device, which then becomes the robot's brain.
    private lazy var boardButton: BoardButton = {
        let button = BoardButton(type: .system)
        configure(button, title: "Bluetooth", image: nil, action: #selector(connectBoard))
        button.configuration?.image = Self.bluetoothIcon
        return button
    }()

    /// The Bluetooth rune, which SF Symbols doesn't include.
    private static let bluetoothIcon = UIGraphicsImageRenderer(size: CGSize(width: 22, height: 22)).image { context in
        context.cgContext.translateBy(x: 4.75, y: 1)
        let rune = UIBezierPath()
        rune.move(to: CGPoint(x: 1.5, y: 5.5))
        for point in [CGPoint(x: 11, y: 14.5), CGPoint(x: 6.25, y: 19), CGPoint(x: 6.25, y: 1), CGPoint(x: 11, y: 5.5), CGPoint(x: 1.5, y: 14.5)] {
            rune.addLine(to: point)
        }
        rune.lineWidth = 1.7
        rune.lineCapStyle = .round
        rune.lineJoinStyle = .round
        rune.stroke()
    }.withRenderingMode(.alwaysTemplate)
    private let inviteStack = UIStackView()
    /// The title and buttons, beside the code where the pane is too short to stack them.
    private let sideColumn = UIStackView()
    private let inviteTitle = UILabel()
    private let codeFrame = UIView()
    private let alternativeLabel = UILabel()
    private var stackedConstraints: [NSLayoutConstraint] = []
    private var sideBySide: Bool?
    private static let columnWidth: CGFloat = 144
    private let cameraStatusLabel = UILabel()
    private let invitationSubtitle = UILabel()
    private var codeWidth: NSLayoutConstraint?
    private let imageView = UIImageView()
    private let codeSpinner = UIActivityIndicatorView(style: .medium)
    private let statusLabel = UILabel()
    private let capture = AVCaptureSession()
    private let captureQueue = DispatchQueue(label: "com.robocar.pairing.camera")
    private var preview: AVCaptureVideoPreviewLayer?
    private var scanning = false
    /// The camera behind this screen. While it runs it also reads the codes, as only one thing can use the camera.
    weak var liveCamera: LiveCameraView?
    var showsLiveCamera = false {
        didSet { tableView.backgroundColor = showsLiveCamera ? .clear : UIColor(white: 0.055, alpha: 1) }
    }
    private var scansLiveCamera = false
    private var processing = false
    private var hasShownInitialQR = false
    /// The pairing code last drawn, to tell it from a camera frame in the same view.
    private var codeImage: UIImage?
    /// The token of the invitation that code holds.
    private var shownToken: String?
    private var scanAttempt = UUID()
    private let previewContext = CIContext()
    private var timer: Timer?
    private var scanTimer: Timer?
    private var operation: Task<Void, Never>?
    private var peers: [RemotePeer] { transport.store?.peers ?? [] }

    init(frameProvider: (() -> CVPixelBuffer?)? = nil, embedded: Bool = false) {
        self.frameProvider = frameProvider
        self.embedded = embedded
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func show(from owner: UIViewController, frameProvider: (() -> CVPixelBuffer?)? = nil) {
        let sheet = RemotePairingViewController(frameProvider: frameProvider)
        let navigation = UINavigationController(rootViewController: sheet)
        navigation.modalPresentationStyle = .overFullScreen
        owner.present(navigation, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if embedded {
            setupEmbeddedUI()
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .remotePeersChanged, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(backgrounded), name: UIApplication.didEnterBackgroundNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(foregrounded), name: UIApplication.didBecomeActiveNotification, object: nil)
            return
        }
        title = "Paired Devices"
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(image: UIImage(systemName: "qrcode"), style: .plain, target: self, action: #selector(showQR)),
            UIBarButtonItem(image: UIImage(systemName: "qrcode.viewfinder"), style: .plain, target: self, action: #selector(scan)),
            UIBarButtonItem(image: UIImage(systemName: "photo"), style: .plain, target: self, action: #selector(importQR))
        ]
        navigationItem.rightBarButtonItems?[0].accessibilityLabel = "Show pairing QR"
        navigationItem.rightBarButtonItems?[1].accessibilityLabel = "Scan pairing QR"
        navigationItem.rightBarButtonItems?[2].accessibilityLabel = "Import pairing QR image"
        let header = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 330))
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .white
        imageView.layer.magnificationFilter = .nearest
        imageView.clipsToBounds = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 15, weight: .medium)
        statusLabel.numberOfLines = 2
        statusLabel.textAlignment = .center
        header.addSubview(imageView)
        header.addSubview(statusLabel)
        addCodeSpinner()
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            imageView.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 260),
            imageView.heightAnchor.constraint(equalTo: imageView.widthAnchor),
            statusLabel.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 12),
            statusLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16)
        ])
        tableView.tableHeaderView = header
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .remotePeersChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(backgrounded), name: UIApplication.didEnterBackgroundNotification, object: nil)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if embedded { return }
        guard !hasShownInitialQR else { return }
        hasShownInitialQR = true
        showQR()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if embedded {
            let height = view.bounds.height - view.safeAreaInsets.top - view.safeAreaInsets.bottom
            let width = view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right - 48
            let beside = height < 380 && width >= 160 + 20 + Self.columnWidth
            arrangeInvitation(sideBySide: beside)
            // Equal buttons, unless that would wrap the longer title.
            pairingActions.distribution = beside || width >= 2 * Self.columnWidth + 10 ? .fillEqually : .fill
            invitationSubtitle.isHidden = height < 440
            let room = beside ? min(height - 32, width - 20 - Self.columnWidth) : height - 160
            codeWidth?.constant = min(216, max(160, room))
        }
        preview?.frame = embedded ? cameraSurface.bounds : imageView.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if embedded { setPairingActive(false) }
    }

    /// `keepingCode` leaves the code valid while something covers this screen for a moment (Settings, a sheet),
    /// so the same code is there on the way back.
    func setPairingActive(_ active: Bool, keepingCode: Bool = false) {
        guard embedded else { return }
        guard pairingActive != active else {
            // Kept for a pause, and now it's over for good.
            if !active, !keepingCode, shownToken != nil { stopPairing() }
            return
        }
        pairingActive = active
        if active {
            updateBoardButton()
            let remaining = transport.invitation?.expiresAt.timeIntervalSinceNow ?? 0
            if let shownToken, transport.invitation?.token == shownToken, imageView.image === codeImage, codeImage != nil,
               remaining > 5, !scanning {
                renewCode(after: remaining)
            } else {
                showQR()
            }
        } else if keepingCode, !scanning, !processing, imageView.image === codeImage, codeImage != nil {
            timer?.invalidate()
            timer = nil
        } else {
            stopPairing()
        }
    }

    private func setupEmbeddedUI() {
        tableView.isScrollEnabled = false
        tableView.separatorStyle = .none
        tableView.backgroundColor = UIColor(white: 0.055, alpha: 1)
        tableView.backgroundView = pairingSurface
        cameraSurface.translatesAutoresizingMaskIntoConstraints = false
        cameraSurface.backgroundColor = .black
        cameraSurface.clipsToBounds = true
        pairingSurface.addSubview(cameraSurface)
        invitationContent.translatesAutoresizingMaskIntoConstraints = false
        invitationContent.contentInsetAdjustmentBehavior = .never
        invitationContent.contentInset.bottom = 12
        pairingSurface.addSubview(invitationContent)

        let title = inviteTitle
        title.text = "Connect Your Robot"
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        title.textColor = .white
        title.numberOfLines = 0
        let subtitle = invitationSubtitle
        subtitle.text = "Scan this code from the device on your robot, or connect to the robot's board over Bluetooth."
        subtitle.font = .systemFont(ofSize: 14)
        subtitle.textColor = UIColor.white.withAlphaComponent(0.65)
        subtitle.textAlignment = .center
        subtitle.numberOfLines = 0
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .white
        imageView.layer.magnificationFilter = .nearest
        imageView.layer.minificationFilter = .nearest
        imageView.accessibilityLabel = "Controller pairing QR code"
        imageView.isAccessibilityElement = true
        codeFrame.backgroundColor = .white
        codeFrame.layer.cornerRadius = 8
        codeFrame.addSubview(imageView)
        addCodeSpinner()
        statusLabel.text = "Preparing pairing code..."
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.isHidden = true
        alternativeLabel.text = "or"
        alternativeLabel.font = .systemFont(ofSize: 14)
        alternativeLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        alternativeLabel.textAlignment = .center
        pairingActions.translatesAutoresizingMaskIntoConstraints = false
        pairingActions.addArrangedSubview(embeddedButton("Scan", image: "qrcode.viewfinder", action: #selector(scan)))
        pairingActions.addArrangedSubview(boardButton)
        pairingActions.spacing = 10
        pairingActions.distribution = .fillEqually
        NotificationCenter.default.addObserver(self, selector: #selector(boardChanged), name: .esp32ConnectionChanged, object: nil)
        let content = inviteStack
        content.translatesAutoresizingMaskIntoConstraints = false
        content.alignment = .center
        invitationContent.addSubview(content)
        sideColumn.axis = .vertical
        sideColumn.spacing = 10

        cameraStatusLabel.text = "Scan the robot's pairing code"
        cameraStatusLabel.font = .systemFont(ofSize: 15, weight: .medium)
        cameraStatusLabel.textColor = .white
        cameraStatusLabel.textAlignment = .center
        cameraStatusLabel.numberOfLines = 0
        cameraStatusLabel.layer.shadowColor = UIColor.black.cgColor
        cameraStatusLabel.layer.shadowOpacity = 1
        cameraStatusLabel.layer.shadowRadius = 4
        let cancelButton = embeddedButton("Show My Code", image: "qrcode", action: #selector(showQR))
        scannerControls.translatesAutoresizingMaskIntoConstraints = false
        scannerControls.axis = .vertical
        scannerControls.spacing = 12
        scannerControls.addArrangedSubview(cameraStatusLabel)
        scannerControls.addArrangedSubview(cancelButton)
        pairingSurface.addSubview(scannerControls)
        let preferredHeight = invitationContent.contentLayoutGuide.heightAnchor.constraint(equalTo: invitationContent.frameLayoutGuide.heightAnchor, constant: -12)
        preferredHeight.priority = .defaultLow
        let codeWidth = codeFrame.widthAnchor.constraint(equalToConstant: 216)
        self.codeWidth = codeWidth
        NSLayoutConstraint.activate([
            cameraSurface.topAnchor.constraint(equalTo: pairingSurface.topAnchor),
            cameraSurface.bottomAnchor.constraint(equalTo: pairingSurface.bottomAnchor),
            cameraSurface.leadingAnchor.constraint(equalTo: pairingSurface.leadingAnchor),
            cameraSurface.trailingAnchor.constraint(equalTo: pairingSurface.trailingAnchor),
            invitationContent.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            // Overflow scrolls under the pane edge instead of clipping above an empty strip.
            invitationContent.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            invitationContent.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            invitationContent.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            invitationContent.contentLayoutGuide.widthAnchor.constraint(equalTo: invitationContent.frameLayoutGuide.widthAnchor),
            preferredHeight,
            content.centerXAnchor.constraint(equalTo: invitationContent.contentLayoutGuide.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: invitationContent.contentLayoutGuide.centerYAnchor),
            content.widthAnchor.constraint(equalTo: invitationContent.frameLayoutGuide.widthAnchor),
            content.topAnchor.constraint(greaterThanOrEqualTo: invitationContent.contentLayoutGuide.topAnchor, constant: 4),
            content.bottomAnchor.constraint(lessThanOrEqualTo: invitationContent.contentLayoutGuide.bottomAnchor, constant: -4),
            codeWidth,
            codeFrame.heightAnchor.constraint(equalTo: codeFrame.widthAnchor),
            imageView.topAnchor.constraint(equalTo: codeFrame.topAnchor, constant: 4),
            imageView.bottomAnchor.constraint(equalTo: codeFrame.bottomAnchor, constant: -4),
            imageView.leadingAnchor.constraint(equalTo: codeFrame.leadingAnchor, constant: 4),
            imageView.trailingAnchor.constraint(equalTo: codeFrame.trailingAnchor, constant: -4),
            scannerControls.centerXAnchor.constraint(equalTo: invitationContent.centerXAnchor),
            scannerControls.widthAnchor.constraint(equalTo: invitationContent.widthAnchor),
            scannerControls.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
        arrangeInvitation(sideBySide: false)
        updateEmbeddedMode()
    }

    private func arrangeInvitation(sideBySide beside: Bool) {
        guard sideBySide != beside else { return }
        sideBySide = beside
        NSLayoutConstraint.deactivate(stackedConstraints)
        for item in [inviteTitle, invitationSubtitle, codeFrame, alternativeLabel, pairingActions, statusLabel, sideColumn] { item.removeFromSuperview() }
        inviteTitle.textAlignment = beside ? .natural : .center
        statusLabel.textAlignment = beside ? .natural : .center
        pairingActions.axis = beside ? .vertical : .horizontal
        inviteStack.axis = beside ? .horizontal : .vertical
        inviteStack.spacing = beside ? 20 : 8
        if beside {
            for item in [inviteTitle, pairingActions, statusLabel] { sideColumn.addArrangedSubview(item) }
            sideColumn.setCustomSpacing(16, after: inviteTitle)
            for item in [codeFrame, sideColumn] { inviteStack.addArrangedSubview(item) }
            stackedConstraints = []
        } else {
            for item in [inviteTitle, invitationSubtitle, codeFrame, alternativeLabel, pairingActions, statusLabel] { inviteStack.addArrangedSubview(item) }
            inviteStack.setCustomSpacing(20, after: invitationSubtitle)
            stackedConstraints = [inviteTitle, invitationSubtitle, statusLabel].map { $0.widthAnchor.constraint(equalTo: inviteStack.widthAnchor) }
                + [pairingActions.widthAnchor.constraint(lessThanOrEqualTo: inviteStack.widthAnchor)]
        }
        NSLayoutConstraint.activate(stackedConstraints)
    }

    @objc private func connectBoard() {
        let ble = ESP32BLEManager.shared
        guard ble.connectionState == .disconnected else {
            ble.disconnect()
            return
        }
        // The board takes over from looking for the last brain, which resumes if no board is found.
        transport.disconnect()
        ble.startScanning()
    }

    @objc private func boardChanged() {
        updateBoardButton()
        updateProblem()
        if pairingActive, ESP32BLEManager.shared.connectionState == .disconnected { transport.resumeAutomaticConnection() }
    }

    /// Under the buttons: why the code or the board isn't working.
    private func updateProblem(code: String? = nil) {
        statusLabel.text = code ?? ESP32BLEManager.shared.connectProblem
        statusLabel.isHidden = statusLabel.text == nil
    }

    /// The Bluetooth button shows when the board is looked for. A brain is reconnected without one: Scan only opens the camera.
    private func updateBoardButton() {
        let ble = ESP32BLEManager.shared
        let looking = ble.connectionState != .disconnected && ble.connectionState != .connected
        boardButton.isLooking = looking
        boardButton.accessibilityValue = looking ? ble.connectionState.displayText : nil
        boardButton.accessibilityHint = looking ? "Stops looking for the board" : "Connects the robot's board"
    }

    private func addCodeSpinner() {
        codeSpinner.translatesAutoresizingMaskIntoConstraints = false
        codeSpinner.color = .darkGray
        codeSpinner.hidesWhenStopped = true
        imageView.superview?.addSubview(codeSpinner)
        NSLayoutConstraint.activate([
            codeSpinner.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            codeSpinner.centerYAnchor.constraint(equalTo: imageView.centerYAnchor)
        ])
    }

    private func embeddedButton(_ title: String?, image: String?, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        configure(button, title: title, image: image, action: action)
        return button
    }

    private func configure(_ button: UIButton, title: String?, image: String?, action: Selector) {
        var configuration = UIButton.Configuration.filled()
        configuration.title = title
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.image = image.flatMap { UIImage(systemName: $0) }
        configuration.imagePadding = 8
        configuration.baseBackgroundColor = UIColor(white: 0.18, alpha: 1)
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .medium
        button.configuration = configuration
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func updateEmbeddedMode() {
        guard embedded else { return }
        cameraSurface.isHidden = !scanning || scansLiveCamera
        liveCamera?.isDimmed = !scanning
        scannerControls.isHidden = !scanning
        invitationContent.isHidden = scanning
        pairingActions.isHidden = scanning
    }

    @objc private func foregrounded() {
        guard embedded, pairingActive, view.window != nil, !transport.isConnected else { return }
        showQR()
    }

    @objc private func refresh() {
        if embedded && !pairingActive { return }
        if embedded && transport.isConnected {
            setPairingActive(false)
            return
        }
        if timer != nil, imageView.image != nil, transport.invitation == nil {
            imageView.image = nil
            if embedded {
                // The code was used. Pairing normally follows; if it doesn't, offer a new one.
                codeSpinner.startAnimating()
                renewCode(after: 20)
            } else {
                timer?.invalidate()
                timer = nil
            }
        }
        if !embedded { statusLabel.text = transport.status }
        if !embedded { tableView.reloadData() }
    }

    /// Shows a new code later, if one is still wanted then.
    private func renewCode(after seconds: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.timer = nil
            guard !self.transport.isConnected, !self.scanning, !self.processing, self.view.window != nil,
                  UIApplication.shared.applicationState == .active,
                  !self.embedded || self.pairingActive else { return }
            self.showQR()
        }
    }

    @objc private func showQR() {
        guard !transport.isConnected, !embedded || pairingActive else { return }
        stopScanning()
        timer?.invalidate()
        timer = nil
        // A code that is being replaced stays up until the new one is ready, so renewing doesn't flash a spinner.
        let replacing = imageView.image != nil && imageView.image === codeImage
        if !replacing {
            imageView.image = nil
            if !embedded {
                statusLabel.text = "Preparing pairing code..."
                statusLabel.isHidden = false
            }
            codeSpinner.startAnimating()
        }
        operation?.cancel()
        operation = Task {
            do {
                let text = try await transport.showInvitation()
                guard !Task.isCancelled, !transport.isConnected, !embedded || pairingActive else { return }
                renderInvitation(text)
                shownToken = transport.invitation?.token
                if embedded { updateProblem() } else { statusLabel.text = nil }
                renewCode(after: RemotePairingInvitation.lifetime)
            } catch {
                guard !Task.isCancelled else { return }
                // The code that was kept on screen no longer works.
                imageView.image = nil
                codeSpinner.startAnimating()
                guard embedded else { showError(error); return }
                // Keep trying rather than leaving an empty code.
                if case RemotePairingError.cancelled = error {} else {
                    updateProblem(code: "Couldn't make a code. Check the internet connection.")
                }
                renewCode(after: 3)
            }
        }
    }

    @objc private func scan() {
        guard !transport.isConnected, !embedded || pairingActive else { return }
        operation?.cancel()
        transport.cancelPairing()
        timer?.invalidate()
        imageView.image = nil
        codeSpinner.stopAnimating()
        guard !scanning else { stopScanning(); return }
        scanning = true
        scansLiveCamera = liveCamera?.isRunning == true
        updateEmbeddedMode()
        let attempt = UUID()
        scanAttempt = attempt
        statusLabel.text = "Checking camera access"
        cameraStatusLabel.text = "Checking camera access"
        Task {
            let authorized: Bool
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                authorized = true
            case .notDetermined:
                authorized = await AVCaptureDevice.requestAccess(for: .video)
            default:
                authorized = false
            }
            guard scanning, scanAttempt == attempt else { return }
            guard authorized else {
                stopScanning()
                showCameraAccessDenied()
                if embedded { showQR() }
                return
            }
            statusLabel.text = "Scanning"
            cameraStatusLabel.text = "Scan the robot's pairing code"
            let liveFrames: (() -> CVPixelBuffer?)? = scansLiveCamera ? { [weak self] in self?.liveCamera?.capturedImage } : nil
            if let frameProvider = frameProvider ?? liveFrames {
                scanTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
                    guard let self, self.scanning, self.scanAttempt == attempt, !self.processing else { return }
                    guard let buffer = frameProvider() else {
                        self.statusLabel.text = "Camera frames unavailable"
                        return
                    }
                    self.statusLabel.text = "Scanning"
                    let image = CIImage(cvPixelBuffer: buffer)
                    if !self.embedded, let preview = self.previewContext.createCGImage(image, from: image.extent) {
                        self.imageView.image = UIImage(cgImage: preview)
                    }
                    let request = VNDetectBarcodesRequest()
                    request.symbologies = [.qr]
                    try? VNImageRequestHandler(cvPixelBuffer: buffer).perform([request])
                    if let text = request.results?.first?.payloadStringValue { self.consume(text) }
                }
                return
            }
            do {
                if capture.inputs.isEmpty {
                    guard let camera = AVCaptureDevice.default(for: .video) else { throw RemotePairingError.cancelled }
                    let input = try AVCaptureDeviceInput(device: camera)
                    let output = AVCaptureMetadataOutput()
                    guard capture.canAddInput(input), capture.canAddOutput(output) else { throw RemotePairingError.cancelled }
                    capture.addInput(input)
                    capture.addOutput(output)
                    output.setMetadataObjectsDelegate(self, queue: .main)
                    output.metadataObjectTypes = [.qr]
                }
                let preview = AVCaptureVideoPreviewLayer(session: capture)
                preview.videoGravity = .resizeAspectFill
                let surface = embedded ? cameraSurface : imageView
                preview.frame = surface.bounds
                surface.layer.addSublayer(preview)
                self.preview = preview
                let capture = capture
                captureQueue.async { capture.startRunning() }
            } catch { stopScanning(); showError(error) }
        }
    }

    private func renderInvitation(_ text: String) {
        codeSpinner.stopAnimating()
        let filter = CIFilter(name: "CIQRCodeGenerator")
        filter?.setValue(Data(text.utf8), forKey: "inputMessage")
        filter?.setValue("M", forKey: "inputCorrectionLevel")
        if let output = filter?.outputImage,
           let image = CIContext().createCGImage(output.transformed(by: CGAffineTransform(scaleX: 6, y: 6)),
               from: output.extent.applying(CGAffineTransform(scaleX: 6, y: 6))) {
            codeImage = UIImage(cgImage: image)
            imageView.image = codeImage
        }
    }

    #if DEBUG
    func prepareEmbeddedChecks() {
        stopScanning()
        let payload = "robocar-pairing-ui-check-" + String(repeating: "0123456789abcdef", count: 24)
        renderInvitation(payload)
        precondition(imageView.image != nil)
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: CIContext(), options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let features = detector?.features(in: CIImage(cgImage: imageView.image!.cgImage!))
        precondition((features?.first as? CIQRCodeFeature)?.messageString == payload)
        statusLabel.text = nil
        statusLabel.isHidden = true
    }

    func checkEmbeddedLayout() {
        view.layoutIfNeeded()
        precondition(!invitationContent.isHidden && !pairingActions.isHidden)
        precondition(pairingActions.arrangedSubviews.count == 2)
        precondition(statusLabel.isHidden && statusLabel.text == nil)
        precondition(cameraSurface.isHidden && scannerControls.isHidden)
        let actionsFrame = pairingActions.convert(pairingActions.bounds, to: invitationContent)
        precondition(invitationContent.bounds.contains(actionsFrame))
        precondition((pairingActions.arrangedSubviews.first as? UIButton)?.configuration?.title == "Scan")
        precondition(invitationContent.bounds.height > 0)
        precondition(imageView.bounds.width >= 152 && imageView.bounds.height >= 152)
        precondition(imageView.frame.minX == 4 && imageView.frame.minY == 4)
        let visibleCode = imageView.convert(imageView.bounds, to: invitationContent)
        precondition(invitationContent.bounds.contains(visibleCode))
        precondition(sideBySide == true ? actionsFrame.minX > visibleCode.maxX : actionsFrame.minY > visibleCode.maxY)
        for case let button as UIButton in pairingActions.arrangedSubviews {
            precondition(button.bounds.height < 50 && button.bounds.width >= button.intrinsicContentSize.width - 1, "The button titles fit on one line")
        }
    }

    /// Shows the Bluetooth button looking for the board, for a layout check and a screenshot.
    func checkEmbeddedSpinner() {
        view.layoutIfNeeded()
        let before = pairingActions.arrangedSubviews.map(\.frame)
        boardButton.isLooking = true
        view.layoutIfNeeded()
        precondition(pairingActions.arrangedSubviews.map(\.frame) == before, "Looking for the board doesn't move the buttons")
        precondition(!invitationContent.isHidden && imageView.image != nil, "The pairing code stays")
    }

    func endEmbeddedSpinner() { boardButton.isLooking = false }

    var showsCodeOrSpinner: Bool { pairingActive && (imageView.image != nil || codeSpinner.isAnimating) }

    func checkEmbeddedScanner() {
        scanning = true
        updateEmbeddedMode()
        view.layoutIfNeeded()
        precondition(invitationContent.isHidden && pairingActions.isHidden)
        precondition(!cameraSurface.isHidden && !scannerControls.isHidden)
        precondition(cameraSurface.bounds == pairingSurface.bounds)
        precondition(scannerControls.frame.maxY <= view.bounds.maxY)
        stopScanning()
        precondition(cameraSurface.isHidden && preview == nil)
        scanning = true
        updateEmbeddedMode()
    }
    #endif

    private func showCameraAccessDenied() {
        let restricted = AVCaptureDevice.authorizationStatus(for: .video) == .restricted
        statusLabel.text = restricted ? "Camera access restricted" : "Camera access denied"
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: "Camera Access", message: restricted
            ? "Camera access is restricted on this device."
            : "Allow camera access in Settings to scan a pairing QR code.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if !restricted {
            alert.addAction(UIAlertAction(title: "Open Settings", style: .default) { _ in
                #if targetEnvironment(macCatalyst)
                let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
                #else
                let address = UIApplication.openSettingsURLString
                #endif
                if let url = URL(string: address) { UIApplication.shared.open(url) }
            })
        }
        present(alert, animated: true)
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard scanning, let text = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        consume(text)
    }

    private func consume(_ text: String) {
        guard !processing else { return }
        processing = true
        stopScanning()
        timer?.invalidate()
        timer = nil
        operation?.cancel()
        statusLabel.text = "Connecting to device"
        operation = Task {
            defer { processing = false }
            do { try await transport.pair(text); refresh() }
            catch {
                guard !Task.isCancelled else { return }
                showError(error)
            }
        }
    }

    @objc private func importQR() {
        stopScanning()
        timer?.invalidate()
        timer = nil
        operation?.cancel()
        transport.cancelPairing()
        imageView.image = nil
        codeSpinner.stopAnimating()
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let image = UIImage(contentsOfFile: url.path)?.cgImage else { return }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        if let text = request.results?.first?.payloadStringValue { consume(text) }
        else { showError(RemotePairingError.invalidInvitation) }
    }

    private func stopScanning() {
        scanning = false
        scansLiveCamera = false
        updateEmbeddedMode()
        scanAttempt = UUID()
        scanTimer?.invalidate()
        scanTimer = nil
        preview?.removeFromSuperlayer()
        preview = nil
        let capture = capture
        captureQueue.async { if capture.isRunning { capture.stopRunning() } }
    }

    @objc private func backgrounded() {
        guard !embedded || pairingActive || shownToken != nil else { return }
        stopPairing()
    }

    private func stopPairing() {
        stopScanning()
        timer?.invalidate()
        timer = nil
        operation?.cancel()
        transport.cancelPairing()
        shownToken = nil
        imageView.image = nil
        // An empty code box always has a spinner.
        if embedded { codeSpinner.startAnimating() } else { codeSpinner.stopAnimating() }
    }

    @objc private func close() {
        backgrounded()
        dismiss(animated: true)
    }

    private func showError(_ error: Error) {
        codeSpinner.stopAnimating()
        guard view.window != nil else { return }
        if embedded {
            updateProblem(code: error.localizedDescription)
            codeSpinner.startAnimating()
            renewCode(after: 6)
            return
        }
        statusLabel.isHidden = false
        statusLabel.text = error.localizedDescription
    }

    override func numberOfSections(in tableView: UITableView) -> Int { embedded ? 0 : 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 1 : peers.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "Connection" : "Remembered Devices"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.numberOfLines = 2
        if indexPath.section == 0 {
            cell.textLabel?.text = transport.isConnected ? "Disconnect \(transport.connectedPeer?.name ?? "device")" : "No device connected"
            cell.imageView?.image = UIImage(systemName: "link")
        } else {
            let peer = peers[indexPath.row]
            cell.textLabel?.text = peer.name
            cell.detailTextLabel?.text = String(peer.id.prefix(12))
            cell.accessoryType = peer.id == transport.connectedPeer?.id ? .checkmark : .none
            let remove = UIButton(type: .system)
            remove.setImage(UIImage(systemName: "trash"), for: .normal)
            remove.tintColor = .systemRed
            remove.accessibilityLabel = "Delete \(peer.name)"
            remove.toolTip = "Delete remembered device"
            remove.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
            remove.addAction(UIAction { [weak self] _ in
                self?.confirmRemoval(of: peer)
            }, for: .touchUpInside)
            cell.accessoryView = remove
            cell.imageView?.image = peer.id == transport.connectedPeer?.id
                ? UIImage(systemName: "checkmark.circle.fill") : UIImage(systemName: "desktopcomputer")
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 { transport.disconnect(byUser: true) }
        else if transport.role == .controller {
            transport.connectToPeer(peers[indexPath.row].id)
        }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 1 else { return nil }
        let peer = peers[indexPath.row]
        let action = UIContextualAction(style: .destructive, title: "Remove Pairing") { [weak self] _, _, completion in
            guard let self else { completion(false); return }
            self.confirmRemoval(of: peer, completion: completion)
        }
        return UISwipeActionsConfiguration(actions: [action])
    }

    private func confirmRemoval(of peer: RemotePeer, completion: @escaping (Bool) -> Void = { _ in }) {
        let alert = UIAlertController(title: "Remove \(peer.name)?", message: "A new QR scan will be required to connect again.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completion(false) })
        alert.addAction(UIAlertAction(title: "Remove Pairing", style: .destructive) { [weak self] _ in
            guard let self else { completion(false); return }
            do { try self.transport.removePeer(peer.id); completion(true) }
            catch { self.showError(error); completion(false) }
        })
        present(alert, animated: true)
    }
}