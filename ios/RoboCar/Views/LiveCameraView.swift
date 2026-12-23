//
//  LiveCameraView.swift
//  RoboCar
//

import ARKit
import RealityKit
import UIKit

/// This device's camera with the LiDAR mesh drawn over it, as on the brain's screen. The controller shows it behind the
/// pairing code while no robot is connected. Devices without LiDAR show nothing.
final class LiveCameraView: UIView {
    static var isSupported: Bool { ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) }

    /// Made when first needed and let go in `stop()`, because the brain has its own.
    private var arView: ARView?
    private let dimming = UIView()
    private var failed = false
    /// The session is running, though the first picture may still be on its way.
    private(set) var isRunning = false
    /// Whether there is a picture to see.
    private(set) var isShowing = false {
        didSet {
            guard isShowing != oldValue else { return }
            onShowingChanged?(isShowing)
            UIView.animate(withDuration: isShowing ? 0.4 : 0) { self.alpha = self.isShowing ? 1 : 0 }
        }
    }
    var onShowingChanged: ((Bool) -> Void)?
    /// Darkened under the pairing code and buttons; clear while scanning.
    var isDimmed = true {
        didSet { dimming.alpha = isDimmed ? 0.5 : 0 }
    }
    var capturedImage: CVPixelBuffer? { isRunning ? arView?.session.currentFrame?.capturedImage : nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .black
        alpha = 0
        dimming.backgroundColor = .black
        dimming.alpha = 0.5
        fill(with: dimming)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func fill(with subview: UIView) {
        subview.frame = bounds
        subview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(subview)
    }

    func start() {
        guard !isRunning, !failed, Self.isSupported else { return }
        let arView = arView ?? makeARView()
        self.arView = arView
        let configuration = ARWorldTrackingConfiguration()
        configuration.sceneReconstruction = .mesh
        arView.session.run(configuration)
        isRunning = true
    }

    /// Frees the camera but keeps the last picture, for something opening on top.
    func pause() {
        failed = false
        guard isRunning else { return }
        isRunning = false
        arView?.session.pause()
    }

    /// Frees the camera and the view.
    func stop() {
        pause()
        isShowing = false
        arView?.session.delegate = nil
        arView?.removeFromSuperview()
        arView = nil
    }

    private func makeARView() -> ARView {
        let arView = ARView(frame: bounds)
        arView.automaticallyConfigureSession = false
        arView.debugOptions = [.showSceneUnderstanding]
        arView.renderOptions = [.disablePersonOcclusion, .disableDepthOfField, .disableMotionBlur]
        arView.session.delegate = self
        fill(with: arView)
        bringSubviewToFront(dimming)
        return arView
    }

    #if DEBUG
    /// Simulators have no camera, so a picture stands in for it. Nil takes it away.
    func simulate(_ image: UIImage?) {
        subviews.filter { $0 is UIImageView }.forEach { $0.removeFromSuperview() }
        if let image {
            let picture = UIImageView(image: image)
            picture.contentMode = .scaleAspectFill
            fill(with: picture)
            bringSubviewToFront(dimming)
        }
        isShowing = image != nil
        layer.removeAllAnimations()
    }
    #endif
}

extension LiveCameraView: ARSessionDelegate {
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        if isRunning, !isShowing { isShowing = true }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        // Usually no camera access. Tried again after something else was open.
        print("[LiveCamera] \(error.localizedDescription)")
        stop()
        failed = true
    }
}
