import UIKit
import SceneKit
import GLTFKit2
import CryptoKit

final class RobotModelSceneView: SCNView, UIGestureRecognizerDelegate, SCNSceneRendererDelegate {
    struct Part {
        let id: String
        let name: String
        let node: SCNNode
        let rest: simd_float4x4
        let mesh: RobotRigGeometry
        let materials: [SCNMaterial]
    }

    struct ModelNode {
        let id: String
        let name: String
        let parts: Set<String>
        let children: [ModelNode]

        var allParts: Set<String> {
            children.reduce(into: parts) { $0.formUnion($1.allParts) }
        }
    }

    private(set) var parts: [Part] = []
    private(set) var modelHierarchy: ModelNode?
    private let modelRoot = SCNNode()
    private let overlayRoot = SCNNode()
    private let gizmoRoot = SCNNode()
    private let ikRoot = SCNNode()
    private let arrowsRoot = SCNNode()
    private struct ArrowKey: Equatable {
        let origin: SIMD3<Float>
        let direction: SIMD3<Float>
        let linear: Bool
        let scale: Float
    }
    private var arrows: [UUID: (key: ArrowKey, placement: RobotRigArrowPlacement, node: SCNNode, style: ArrowStyle?)] = [:]
    private struct ArrowStyle: Hashable {
        enum Sense: Hashable { case clockwise, counterclockwise, linear }
        let sense: Sense
        let highlighted: Bool
        var hovered = false
    }
    private var arrowMaterials: [ArrowStyle: SCNMaterial] = [:]
    private var partBounds: [(lower: SIMD3<Float>, upper: SIMD3<Float>)] = []
    private let hoverRoot = SCNNode()
    private var hoverNodes: [String: SCNNode] = [:]
    private var pointerHoverParts: Set<String> = []
    private var treeHoverParts: Set<String> = []
    private var hoveredArrow: UUID?
    private var ikTargetHovered = false
    private lazy var hoverMaterial: SCNMaterial = {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = UIColor(red: 0.45, green: 0.82, blue: 1, alpha: 0.4)
        material.writesToDepthBuffer = false
        // Pull the overlay slightly toward the camera so it doesn't z-fight the part it covers.
        material.shaderModifiers = [.geometry: """
            float4 view = scn_node.modelViewTransform * _geometry.position;
            view.xyz *= 0.998;
            _geometry.position = scn_node.inverseModelViewTransform * view;
            """]
        return material
    }()
    /// Parts to highlight while the pointer is over the given part outside IK; empty when it isn't pickable.
    var hoverParts: ((String) -> Set<String>)?
    var onArrowPick: ((UUID) -> Void)?
    /// Joint delta from an arrow drag: degrees for rotary joints, model units along the axis for linear ones.
    var onArrowDrag: ((UUID, Float, UIGestureRecognizer.State) -> Void)?
    private var arrowItems: [UUID: AxisArrow] = [:]
    private var arrowDrag: (id: UUID, start: CGPoint, direction: CGPoint, unitsPerPixel: Float)?
    private var ikTarget: SIMD3<Float>?
    private var hoveredHandle: String?
    private var activeHandle: String?
    private var ikPlaneDrag: (target: SIMD3<Float>, screen: CGPoint, depth: Float)?
    private var movableAxis: RobotRigAxis?
    private var axisDrag: (axis: RobotRigAxis, direction: SIMD3<Float>, parameter: Float)?
    private lazy var axisPan = UIPanGestureRecognizer(target: self, action: #selector(dragAxis(_:)))
    private let cameraNode = SCNNode()
    private var radius: Float = 1
    private var modelCenter = SIMD3<Float>.zero
    private var framedSize = CGSize.zero
    private var framedTransform: simd_float4x4?
    private var partHighlights: [String: UInt8] = [:]
    // Parts stay in the scene for picking but render through merged per-group meshes in batchRoot.
    private static let partCategory = 1 << 1
    private let batchRoot = SCNNode()
    private var batches: [UUID?: (node: SCNNode, members: Set<String>)] = [:]
    private var batchChunks: [String: [BatchChunk]] = [:]

    private struct SourceLayout: Hashable {
        let semantic: String
        let floats: Bool
        let components: Int
        let bytes: Int
    }

    private struct BatchKey: Hashable {
        let material: ObjectIdentifier
        let layout: [SourceLayout]
    }

    private struct BatchChunk {
        let key: BatchKey
        let material: SCNMaterial
        let data: [Data]
        let vertexCount: Int
        let indices: [UInt32]
    }

    private final class BatchBucket {
        let material: SCNMaterial
        var data: [Data]
        var vertexCount = 0
        var indices: [UInt32] = []
        init(material: SCNMaterial, sources: Int) {
            self.material = material
            data = Array(repeating: Data(), count: sources)
        }
    }
    var onPick: ((String, Int) -> Void)?
    var onAxisMove: ((RobotRigAxis, UIGestureRecognizer.State) -> Void)?
    var onHelperPick: ((String, SIMD3<Float>) -> Void)?
    var onIKDragBegan: (() -> Void)?
    var onIKMove: ((SIMD3<Float>, UIGestureRecognizer.State) -> Void)?
    /// Parts of the selected group, which drag the IK target along with them.
    var ikDragParts = Set<String>()

    struct JointHUD: Equatable {
        let id: UUID
        let pivot: SIMD3<Float>
        let title: String
        let detail: String
        let highlighted: Bool
    }
    var onJointPick: ((UUID) -> Void)?
    var jointPicking = false
    private let jointsRoot = SCNNode()
    private var jointPivots: [UUID: SIMD3<Float>] = [:]
    private var jointMarkers: [UUID: SCNNode] = [:]
    private var hoveredJoint: UUID?
    var onEmptyPick: (() -> Void)?
    /// Modifier keys held during the most recent tap, so callers can treat Shift/Command taps as additive.
    private(set) var pickModifiers: UIKeyModifierFlags = []
    private var hudItems: [JointHUD] = []
    private var hudViews: [UUID: UILabel] = [:]
    private let hudLines = CAShapeLayer()
    private var hudLink: CADisplayLink?
    private var modelBounds: (SIMD3<Float>, SIMD3<Float>)?
    private weak var editorView: UIView?
    private var editorJointID: UUID?
    private final class HUDFrameTarget {
        weak var view: RobotModelSceneView?
        init(_ view: RobotModelSceneView) { self.view = view }
        @objc func tick(_ link: CADisplayLink) {
            guard let view else { link.invalidate(); return }
            view.layoutHUD()
        }
    }

    /// Lens shift that moves the middle of the picture to the middle of the uncovered area, in clip-space units.
    /// Shared with the render thread, which applies it to whichever camera is drawing, so orbiting stays centred there.
    private final class Lens {
        private let lock = NSLock()
        private var shift = SIMD2<Float>(0, 0)
        private var size = CGSize.zero
        func set(shift: SIMD2<Float>? = nil, size: CGSize? = nil) {
            lock.lock(); defer { lock.unlock() }
            if let shift { self.shift = shift }
            if let size { self.size = size }
        }
        var values: (SIMD2<Float>, CGSize) { lock.lock(); defer { lock.unlock() }; return (shift, size) }
    }
    private let lens = Lens()
    private nonisolated(unsafe) let lensCamera = SCNCamera()
    private var lensShift = SIMD2<Float>(0, 0)
    private var lensAnimation: (from: SIMD2<Float>, to: SIMD2<Float>, start: CFTimeInterval)?
    private var lensLink: CADisplayLink?
    private final class LensFrameTarget {
        weak var view: RobotModelSceneView?
        init(_ view: RobotModelSceneView) { self.view = view }
        @objc func tick(_ link: CADisplayLink) {
            guard let view else { link.invalidate(); return }
            view.stepLens()
        }
    }

    init() {
        super.init(frame: .zero, options: nil)
        delegate = self
        scene = SCNScene()
        scene?.rootNode.addChildNode(modelRoot)
        scene?.rootNode.addChildNode(batchRoot)
        scene?.rootNode.addChildNode(overlayRoot)
        scene?.rootNode.addChildNode(gizmoRoot)
        scene?.rootNode.addChildNode(ikRoot)
        scene?.rootNode.addChildNode(arrowsRoot)
        scene?.rootNode.addChildNode(hoverRoot)
        scene?.rootNode.addChildNode(jointsRoot)
        scene?.rootNode.addChildNode(cameraNode)
        hudLines.strokeColor = UIColor.white.withAlphaComponent(0.8).cgColor
        hudLines.fillColor = UIColor.white.cgColor
        hudLines.lineWidth = 1
        layer.addSublayer(hudLines)
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.categoryBitMask = ~Self.partCategory
        pointOfView = cameraNode
        backgroundColor = UIColor(white: 0.10, alpha: 1)
        autoenablesDefaultLighting = true
        allowsCameraControl = true
        #if targetEnvironment(macCatalyst)
        antialiasingMode = .multisampling4X
        #else
        antialiasingMode = .multisampling2X
        #endif
        defaultCameraController.interactionMode = .orbitTurntable
        axisPan.maximumNumberOfTouches = 1
        axisPan.delegate = self
        for gesture in gestureRecognizers ?? [] { gesture.require(toFail: axisPan) }
        addGestureRecognizer(axisPan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(pick(_:)))
        tap.require(toFail: axisPan)
        addGestureRecognizer(tap)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hoverHandle(_:))))
        accessibilityLabel = "Robot model"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func install(_ imported: SCNScene) throws {
        var collected: [Part] = []
        var triangleCount = 0
        var sharedMaterials: [ObjectIdentifier: SCNMaterial] = [:]
        func visit(_ node: SCNNode, path: String) throws -> ModelNode {
            var nodeParts = Set<String>()
            guard node.skinner == nil, node.morpher == nil else { throw RobotRigError.invalid("Skinned or morphing meshes are not supported") }
            if let geometry = node.geometry {
                guard let source = geometry.sources(for: .vertex).first else { throw RobotRigError.invalid("Mesh has no positions") }
                let positions = try Self.positions(source)
                var triangles: [RobotRigTriangle] = []
                var indicesByElement: [[UInt32]] = []
                let rest = node.simdWorldTransform
                guard abs(simd_determinant(rest)) > 1e-12 else { throw RobotRigError.invalid("Mesh has a singular transform") }
                for (elementIndex, element) in geometry.elements.enumerated() {
                    let indices = try Self.triangleIndices(element, vertexCount: positions.count)
                    indicesByElement.append(indices)
                    for start in stride(from: 0, to: indices.count, by: 3) {
                        let points = indices[start..<(start + 3)].map { index -> SIMD3<Float> in
                            let point = rest * SIMD4(positions[Int(index)], 1)
                            return SIMD3(point.x, point.y, point.z)
                        }
                        triangles.append(RobotRigTriangle(first: points[0], second: points[1], third: points[2], element: elementIndex, face: start / 3))
                    }
                }
                triangleCount += triangles.count
                guard triangleCount <= 1_000_000 else { throw RobotRigError.invalid("Model exceeds 1,000,000 triangles after mesh instances are expanded") }
                if !triangles.isEmpty {
                    let mesh = try RobotRigGeometry(triangles: triangles)
                    let components = mesh.components()
                    guard collected.count + components.count <= 2000 else { throw RobotRigError.invalid("Model exceeds 2,000 selectable parts") }
                    for (componentIndex, component) in components.enumerated() {
                        var elements: [SCNGeometryElement] = []
                        var componentTriangles: [RobotRigTriangle] = []
                        for elementIndex in geometry.elements.indices {
                            var subset: [UInt32] = []
                            for triangleIndex in component where triangles[triangleIndex].element == elementIndex {
                                var triangle = triangles[triangleIndex]
                                let offset = triangle.face * 3
                                subset.append(contentsOf: indicesByElement[elementIndex][offset..<(offset + 3)])
                                triangle.face = subset.count / 3 - 1
                                componentTriangles.append(triangle)
                            }
                            elements.append(SCNGeometryElement(indices: subset, primitiveType: .triangles))
                        }
                        let partGeometry = SCNGeometry(sources: geometry.sources, elements: elements)
                        partGeometry.materials = geometry.materials.map { material in
                            if let shared = sharedMaterials[ObjectIdentifier(material)] { return shared }
                            let copy = material.copy() as! SCNMaterial
                            sharedMaterials[ObjectIdentifier(material)] = copy
                            return copy
                        }
                        let partNode = SCNNode(geometry: partGeometry)
                        let id = "\(path)/component/\(componentIndex)"
                        nodeParts.insert(id)
                        partNode.name = id
                        partNode.simdTransform = rest
                        let name = (node.name?.isEmpty == false ? node.name! : "Mesh \(collected.count + 1)") + (components.count > 1 ? " [\(componentIndex + 1)]" : "")
                        collected.append(Part(id: id, name: name, node: partNode, rest: rest,
                                              mesh: try RobotRigGeometry(triangles: componentTriangles), materials: partGeometry.materials))
                    }
                }
            }
            let children = try node.childNodes.enumerated().map { index, child in
                try visit(child, path: "\(path)/\(index)")
            }.filter { !$0.allParts.isEmpty }
            return ModelNode(id: path, name: node.name?.isEmpty == false ? node.name! : (path == "scene" ? "Model" : "Node \(path.split(separator: "/").last ?? "")"), parts: nodeParts, children: children)
        }
        let hierarchy = try visit(imported.rootNode, path: "scene")
        guard !collected.isEmpty else { throw RobotRigError.invalid("No selectable triangle meshes") }
        parts = collected
        partHighlights = [:]
        batchChunks = [:]
        batches = [:]
        batchRoot.childNodes.forEach { $0.removeFromParentNode() }
        modelHierarchy = hierarchy
        modelRoot.childNodes.forEach { $0.removeFromParentNode() }
        overlayRoot.childNodes.forEach { $0.removeFromParentNode() }
        arrows.values.forEach { $0.node.removeFromParentNode() }
        arrows = [:]
        jointMarkers.values.forEach { $0.removeFromParentNode() }
        jointMarkers = [:]
        hoverNodes.values.forEach { $0.removeFromParentNode() }
        hoverNodes = [:]
        pointerHoverParts = []
        treeHoverParts = []
        partBounds = parts.map { part in
            part.mesh.triangles.reduce((lower: SIMD3<Float>(repeating: .greatestFiniteMagnitude), upper: SIMD3<Float>(repeating: -.greatestFiniteMagnitude))) { bounds, triangle in
                (simd_min(bounds.lower, simd_min(triangle.first, simd_min(triangle.second, triangle.third))),
                 simd_max(bounds.upper, simd_max(triangle.first, simd_max(triangle.second, triangle.third))))
            }
        }
        for part in parts { modelRoot.addChildNode(part.node) }
        frameAll()
    }

    func frameAll() {
        var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var upper = -lower
        for bounds in partBounds {
            lower = simd_min(lower, bounds.lower)
            upper = simd_max(upper, bounds.upper)
        }
        guard !parts.isEmpty else { return }
        modelCenter = (lower + upper) / 2
        radius = max(simd_length(upper - lower) / 2, 0.001)
        let direction = simd_normalize(SIMD3<Float>(0.5, 0.3, 1))
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), direction))
        let up = simd_cross(direction, right)
        var visible = bounds.inset(by: framingInsets)
        if visible.width < 80 || visible.height < 80 { visible = bounds }
        let fullTan = tan(Float(cameraNode.camera?.fieldOfView ?? 60) * .pi / 360)
        let tanV = fullTan * (bounds.height > 0 ? Float(visible.height / bounds.height) : 1)
        let tanH = fullTan * (bounds.height > 0 ? Float(visible.width / bounds.height) : 1)
        var distance = radius * 1.1
        for index in 0..<8 {
            let corner = SIMD3(index & 1 == 0 ? lower.x : upper.x, index & 2 == 0 ? lower.y : upper.y, index & 4 == 0 ? lower.z : upper.z)
            let offset = corner - modelCenter
            let depth = simd_dot(offset, direction)
            distance = max(distance, abs(simd_dot(offset, right)) * 1.15 / tanH + depth, abs(simd_dot(offset, up)) * 1.15 / tanV + depth)
        }
        cameraNode.camera?.zNear = Double(radius / 1000)
        cameraNode.camera?.zFar = Double(max(radius * 100, distance * 4))
        // The lens shift puts the model in the middle of the uncovered area.
        cameraNode.simdPosition = modelCenter + direction * distance
        cameraNode.look(at: SCNVector3(modelCenter))
        // User camera control orbits a free-camera copy; switch back so the controller and view agree.
        pointOfView = cameraNode
        defaultCameraController.target = SCNVector3(modelCenter)
        defaultCameraController.pointOfView = cameraNode
        framedSize = bounds.size
        framedTransform = cameraNode.simdTransform
    }

    /// Edges covered by floating controls; the model is framed in what remains, and the world's centre moves to its middle.
    var framingInsets: UIEdgeInsets = .zero {
        didSet {
            guard framingInsets != oldValue else { return }
            updateLens(animated: window != nil && !bounds.isEmpty && UIView.areAnimationsEnabled)
            refitIfUntouched()
        }
    }

    private var lensTarget: SIMD2<Float> {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let visible = bounds.inset(by: framingInsets)
        guard visible.width >= 80, visible.height >= 80 else { return .zero }
        return SIMD2(Float(2 * (visible.midX - bounds.midX) / bounds.width), Float(-2 * (visible.midY - bounds.midY) / bounds.height))
    }

    private func updateLens(animated: Bool) {
        let target = lensTarget
        guard animated, target != lensShift else {
            lensAnimation = nil
            lensLink?.invalidate()
            lensLink = nil
            rendersContinuously = false
            applyLens(target)
            return
        }
        lensAnimation = (lensShift, target, CACurrentMediaTime())
        if lensLink == nil {
            let link = CADisplayLink(target: LensFrameTarget(self), selector: #selector(LensFrameTarget.tick(_:)))
            link.add(to: .main, forMode: .common)
            lensLink = link
        }
        rendersContinuously = true
    }

    fileprivate func stepLens() {
        guard let animation = lensAnimation else { return }
        let t = Float(min(1, (CACurrentMediaTime() - animation.start) / 0.35))
        let eased = 1 - pow(1 - t, 3)
        applyLens(animation.from + (animation.to - animation.from) * eased)
        if t >= 1 { updateLens(animated: false) }
    }

    private func applyLens(_ shift: SIMD2<Float>) {
        lensShift = shift
        lens.set(shift: shift)
        // Keep hit tests and projected labels in step before the next frame is drawn.
        if let camera = pointOfView?.camera { Self.applyLens(shift, size: bounds.size, to: camera, scratch: lensCamera) }
        layoutHUD()
    }

    private nonisolated static func applyLens(_ shift: SIMD2<Float>, size: CGSize, to camera: SCNCamera, scratch: SCNCamera) {
        guard size.width > 0, size.height > 0 else { return }
        scratch.fieldOfView = camera.fieldOfView
        scratch.projectionDirection = camera.projectionDirection
        scratch.zNear = camera.zNear
        scratch.zFar = camera.zFar
        scratch.usesOrthographicProjection = camera.usesOrthographicProjection
        scratch.orthographicScale = camera.orthographicScale
        var offset = matrix_identity_float4x4
        offset.columns.3 = SIMD4(shift.x, shift.y, 0, 1)
        camera.projectionTransform = SCNMatrix4(offset * simd_float4x4(scratch.projectionTransform(withViewportSize: size)))
    }

    nonisolated func renderer(_ renderer: SCNSceneRenderer, willRenderScene scene: SCNScene, atTime time: TimeInterval) {
        let (shift, size) = lens.values
        // The camera controller may draw through its own copy and changes its field of view as it zooms, so refresh each frame.
        if let camera = renderer.pointOfView?.camera { Self.applyLens(shift, size: size, to: camera, scratch: lensCamera) }
    }

    /// Refits unless the user has since moved the camera.
    private func refitIfUntouched() {
        // Any touch switches to the camera controller's own copy, so compare where the camera is, not which one it is.
        guard !parts.isEmpty, let framedTransform, let pointOfView, let camera = pointOfView.camera, let framed = cameraNode.camera,
              abs(camera.fieldOfView - framed.fieldOfView) < 0.01,
              simd_almost_equal_elements(pointOfView.simdWorldTransform, framedTransform, max(radius, 1) * 1e-3) else { return }
        frameAll()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        lens.set(size: bounds.size)
        if lensAnimation == nil { updateLens(animated: false) }
        if bounds.size != framedSize { refitIfUntouched() }
    }

    /// Shows tappable red pivot dots and floating 2D labels that stay clear of the model's screen bounds.
    func showJoints(markers: [(UUID, SIMD3<Float>)], huds: [JointHUD]) {
        jointPivots = Dictionary(markers, uniquingKeysWith: { first, _ in first })
        for (id, node) in jointMarkers where jointPivots[id] == nil {
            node.removeFromParentNode()
            jointMarkers[id] = nil
        }
        for (id, point) in jointPivots {
            let node = jointMarkers[id] ?? {
                let node = SCNNode(geometry: SCNSphere(radius: CGFloat(radius * 0.018)))
                node.geometry?.firstMaterial?.lightingModel = .constant
                node.geometry?.firstMaterial?.readsFromDepthBuffer = false
                node.renderingOrder = 103
                jointsRoot.addChildNode(node)
                jointMarkers[id] = node
                return node
            }()
            if node.simdPosition != point { node.simdPosition = point }
        }
        updateJointMarkerAppearance()
        guard huds != hudItems else { return }
        hudItems = huds
        let ids = Set(huds.map(\.id))
        for (id, label) in hudViews where !ids.contains(id) {
            label.removeFromSuperview()
            hudViews[id] = nil
        }
        for item in huds {
            let label = hudViews[item.id] ?? {
                let label = UILabel()
                label.numberOfLines = 2
                label.textAlignment = .center
                label.textColor = .white
                label.backgroundColor = UIColor.black.withAlphaComponent(0.72)
                label.layer.cornerRadius = 6
                label.layer.masksToBounds = true
                label.isUserInteractionEnabled = false
                addSubview(label)
                hudViews[item.id] = label
                return label
            }()
            let text = NSMutableAttributedString(string: item.title, attributes: [.font: UIFont.monospacedSystemFont(ofSize: 11, weight: .bold)])
            text.append(NSAttributedString(string: "\n" + item.detail, attributes: [.font: UIFont.monospacedSystemFont(ofSize: 10, weight: .regular)]))
            label.attributedText = text
            label.layer.borderWidth = item.highlighted ? 1.5 : 0.5
            label.layer.borderColor = (item.highlighted ? UIColor.systemYellow : UIColor.white.withAlphaComponent(0.4)).cgColor
            label.accessibilityLabel = "\(item.title), \(item.detail)"
            let size = label.sizeThatFits(CGSize(width: 200, height: 60))
            label.bounds.size = CGSize(width: size.width + 12, height: size.height + 6)
        }
        updateHUDLink()
        layoutHUD()
    }

    private func updateJointMarkerAppearance() {
        for (id, node) in jointMarkers {
            let hovered = id == hoveredJoint
            node.simdScale = SIMD3(repeating: hovered ? 1.7 : 1)
            node.geometry?.firstMaterial?.diffuse.contents = hovered ? UIColor.white : UIColor.systemGreen
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateHUDLink()
    }

    /// Positions a view owned by a sibling container (so SceneKit gestures don't see its touches) next to a joint.
    func showJointEditor(_ view: UIView?, for id: UUID?) {
        guard view !== editorView || id != editorJointID else { return }
        editorView = view
        editorJointID = id
        updateHUDLink()
        layoutHUD()
    }

    private func updateHUDLink() {
        let needed = window != nil && (!hudItems.isEmpty || editorView != nil)
        if needed, hudLink == nil {
            let link = CADisplayLink(target: HUDFrameTarget(self), selector: #selector(HUDFrameTarget.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 60, preferred: 30)
            link.add(to: .main, forMode: .common)
            hudLink = link
        } else if !needed {
            hudLink?.invalidate()
            hudLink = nil
            hudLines.path = nil
        }
    }

    private func layoutHUD() {
        hudLines.frame = bounds
        guard !hudItems.isEmpty || editorView != nil, bounds.width > 0, bounds.height > 0 else { hudLines.path = nil; return }
        var modelRect = CGRect.null
        if let (lower, upper) = modelBounds {
            for index in 0..<8 {
                let corner = SIMD3(index & 1 == 0 ? lower.x : upper.x, index & 2 == 0 ? lower.y : upper.y, index & 4 == 0 ? lower.z : upper.z)
                let projected = projectPoint(SCNVector3(corner))
                guard projected.z > 0, projected.z < 1 else { continue }
                modelRect = modelRect.union(CGRect(x: CGFloat(projected.x), y: CGFloat(projected.y), width: 0, height: 0))
            }
        }
        let safe = safeAreaInsets, covered = framingInsets
        var area = bounds.inset(by: UIEdgeInsets(top: max(safe.top, covered.top), left: max(safe.left, covered.left),
                                                 bottom: max(safe.bottom, covered.bottom), right: max(safe.right, covered.right))).insetBy(dx: 6, dy: 6)
        if area.isNull || area.height < 80 { area = bounds.inset(by: safe).insetBy(dx: 6, dy: 6) }
        if modelRect.isNull { modelRect = CGRect(x: area.midX, y: area.midY, width: 0, height: 0) }
        let center = CGPoint(x: modelRect.midX, y: modelRect.midY)
        var placed: [(view: UIView, anchor: CGPoint, frame: CGRect)] = []
        var entries: [(UIView, SIMD3<Float>)] = hudItems.compactMap { item in
            guard let label = hudViews[item.id] else { return nil }
            guard item.id != editorJointID || editorView == nil else { label.isHidden = true; return nil }
            return (label, item.pivot)
        }
        if let editorView, let id = editorJointID, let pivot = jointPivots[id] ?? hudItems.first(where: { $0.id == id })?.pivot {
            entries.append((editorView, pivot))
        }
        for (view, pivot) in entries {
            let projected = projectPoint(SCNVector3(pivot))
            guard projected.z > 0, projected.z < 1 else { view.isHidden = true; continue }
            view.isHidden = false
            let anchor = CGPoint(x: CGFloat(projected.x), y: CGFloat(projected.y))
            var dx = anchor.x - center.x, dy = anchor.y - center.y
            let length = hypot(dx, dy)
            if length < 1 { dx = 0; dy = -1 } else { dx /= length; dy /= length }
            let size = view.bounds.size
            let reachX = modelRect.width / 2 + size.width / 2 + 14
            let reachY = modelRect.height / 2 + size.height / 2 + 14
            let distance = min(abs(dx) > 0.0001 ? reachX / abs(dx) : .infinity, abs(dy) > 0.0001 ? reachY / abs(dy) : .infinity)
            let middle = CGPoint(x: center.x + dx * distance, y: center.y + dy * distance)
            placed.append((view, anchor, CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height)))
        }
        func clamp(_ frame: CGRect) -> CGRect {
            CGRect(x: min(max(frame.minX, area.minX), max(area.minX, area.maxX - frame.width)),
                   y: min(max(frame.minY, area.minY), max(area.minY, area.maxY - frame.height)),
                   width: frame.width, height: frame.height)
        }
        for index in placed.indices { placed[index].frame = clamp(placed[index].frame) }
        for _ in 0..<8 {
            var moved = false
            for first in placed.indices {
                for second in placed.indices where second > first {
                    let overlap = placed[first].frame.insetBy(dx: -3, dy: -3).intersection(placed[second].frame)
                    guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
                    moved = true
                    let a = placed[first].frame, b = placed[second].frame
                    if overlap.width < overlap.height {
                        let shift = (overlap.width + 3) / 2 * (a.midX <= b.midX ? 1 : -1)
                        placed[first].frame.origin.x -= shift
                        placed[second].frame.origin.x += shift
                    } else {
                        let shift = (overlap.height + 3) / 2 * (a.midY <= b.midY ? 1 : -1)
                        placed[first].frame.origin.y -= shift
                        placed[second].frame.origin.y += shift
                    }
                    placed[first].frame = clamp(placed[first].frame)
                    placed[second].frame = clamp(placed[second].frame)
                }
            }
            if !moved { break }
        }
        let path = UIBezierPath()
        let lines = UIBezierPath()
        for item in placed {
            item.view.frame = item.view.superview === self ? item.frame : convert(item.frame, to: item.view.superview)
            let edge = CGPoint(x: min(max(item.anchor.x, item.frame.minX), item.frame.maxX),
                               y: min(max(item.anchor.y, item.frame.minY), item.frame.maxY))
            lines.move(to: item.anchor)
            lines.addLine(to: edge)
            path.append(UIBezierPath(ovalIn: CGRect(x: item.anchor.x - 2.5, y: item.anchor.y - 2.5, width: 5, height: 5)))
        }
        path.append(lines)
        hudLines.path = path.cgPath
    }

    private func jointHit(at point: CGPoint) -> UUID? {
        if let item = hudItems.first(where: { hudViews[$0.id].map { !$0.isHidden && $0.frame.insetBy(dx: -4, dy: -4).contains(point) } == true }) {
            return item.id
        }
        var best: (UUID, CGFloat)?
        let right = (pointOfView ?? cameraNode).simdWorldRight * radius * 0.018
        for (id, pivot) in jointPivots {
            let projected = projectPoint(SCNVector3(pivot))
            guard projected.z > 0, projected.z < 1 else { continue }
            let edge = projectPoint(SCNVector3(pivot + right))
            let reach = max(10, 1.5 * hypot(CGFloat(edge.x - projected.x), CGFloat(edge.y - projected.y)))
            let distance = hypot(CGFloat(projected.x) - point.x, CGFloat(projected.y) - point.y)
            if distance <= reach, distance < (best?.1 ?? .infinity) { best = (id, distance) }
        }
        return best?.0
    }

    func update(document: RobotRigDocument, angles: [UUID: Float], selected: Set<String>, isolated: Bool, colliding: Set<String> = [], hidden hiddenParts: Set<String> = []) {
        let transforms = document.transforms(angles: angles)
        var owners: [String: UUID] = [:]
        for group in document.groups.reversed() {
            for part in group.parts { owners[part] = group.id }
        }
        var members: [UUID?: Set<String>] = [:]
        for part in parts {
            let transform = (owners[part.id].flatMap { transforms[$0] } ?? matrix_identity_float4x4) * part.rest
            if part.node.simdTransform != transform { part.node.simdTransform = transform }
            let hidden = hiddenParts.contains(part.id) || (isolated && !selected.contains(part.id) && !colliding.contains(part.id))
            if part.node.isHidden != hidden { part.node.isHidden = hidden }
            let highlight: UInt8 = colliding.contains(part.id) ? 2 : selected.contains(part.id) ? 1 : 0
            if batchChunks[part.id] == nil { batchChunks[part.id] = Self.batchChunks(for: part) }
            let batched = highlight == 0 && !hidden && batchChunks[part.id]?.isEmpty == false
            let category = batched ? Self.partCategory : 1
            if part.node.categoryBitMask != category { part.node.categoryBitMask = category }
            if batched { members[owners[part.id], default: []].insert(part.id) }
            // Reassigning materials re-uploads them; telemetry refreshes would otherwise stall rendering.
            guard partHighlights[part.id, default: 0] != highlight else { continue }
            partHighlights[part.id] = highlight
            part.node.geometry?.materials = highlight == 0 ? part.materials : part.materials.map { material in
                let copy = material.copy() as! SCNMaterial
                copy.emission.contents = highlight == 2 ? UIColor.systemRed : UIColor(red: 0.05, green: 0.35, blue: 0.3, alpha: 1)
                return copy
            }
        }
        for (owner, batch) in batches where members[owner] == nil {
            batch.node.removeFromParentNode()
            batches[owner] = nil
        }
        for (owner, ids) in members {
            if batches[owner]?.members != ids {
                batches[owner]?.node.removeFromParentNode()
                let node = makeBatch(ids)
                batchRoot.addChildNode(node)
                batches[owner] = (node, ids)
            }
            let transform = owner.flatMap { transforms[$0] } ?? matrix_identity_float4x4
            if let node = batches[owner]?.node, node.simdTransform != transform { node.simdTransform = transform }
        }
        let (lower, upper) = modelRoot.boundingBox
        modelBounds = parts.isEmpty ? nil : (SIMD3<Float>(lower), SIMD3<Float>(upper))
        syncHoverTransforms()
    }

    func showAxis(_ axis: RobotRigAxis?, surface: RobotRigSurface? = nil, partID: String? = nil, transform: simd_float4x4 = matrix_identity_float4x4, movable: Bool = false) {
        guard axisDrag == nil, ikPlaneDrag == nil else { return }
        ikTarget = nil
        hoveredHandle = nil
        ikRoot.childNodes.forEach { $0.removeFromParentNode() }
        overlayRoot.childNodes.forEach { $0.removeFromParentNode() }
        gizmoRoot.childNodes.forEach { $0.removeFromParentNode() }
        movableAxis = movable ? axis : nil
        overlayRoot.simdTransform = transform
        guard let axis else { return }
        let line = SCNNode(geometry: SCNCylinder(radius: CGFloat(radius * 0.002), height: CGFloat(radius * 1.2)))
        line.simdPosition = axis.origin
        line.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: axis.direction)
        line.geometry?.firstMaterial?.lightingModel = .constant
        line.geometry?.firstMaterial?.diffuse.contents = UIColor.white.withAlphaComponent(0.35)
        overlayRoot.addChildNode(line)
        let pivot = SCNNode(geometry: SCNSphere(radius: CGFloat(radius * 0.025)))
        pivot.simdPosition = axis.origin
        pivot.geometry?.firstMaterial?.diffuse.contents = UIColor.systemGreen
        overlayRoot.addChildNode(pivot)
        if movable { showMoveHandles(axis) }
        if let surface, let part = parts.first(where: { $0.id == partID }) {
            let vertices = surface.triangles.sorted().flatMap { index in
                let triangle = part.mesh.triangles[index]
                return [triangle.first, triangle.second, triangle.third].map { SCNVector3($0 + axis.direction * radius * 0.0002) }
            }
            let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)], elements: [SCNGeometryElement(indices: Array(0..<UInt32(vertices.count)), primitiveType: .triangles)])
            geometry.firstMaterial?.diffuse.contents = UIColor.systemYellow.withAlphaComponent(0.7)
            geometry.firstMaterial?.isDoubleSided = true
            overlayRoot.addChildNode(SCNNode(geometry: geometry))
        }
    }

    struct AxisArrow {
        let id: UUID
        let axis: RobotRigAxis
        /// +1 or -1 so the arrow shows the motor's positive sense relative to `axis.direction`.
        let sign: Float
        let linear: Bool
        let transform: simd_float4x4
        let highlighted: Bool
    }

    /// Floating direction arrows placed in rest pose clear of the model and each other, then carried by each joint's transform.
    func showAxisArrows(_ items: [AxisArrow]) {
        arrowItems = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(items.map(\.id))
        for (id, arrow) in arrows where !ids.contains(id) {
            arrow.node.removeFromParentNode()
            arrows[id] = nil
        }
        var pending: [(UUID, ArrowKey)] = []
        for item in items {
            let key = ArrowKey(origin: item.axis.origin, direction: item.axis.direction * item.sign, linear: item.linear, scale: radius)
            guard arrows[item.id]?.key != key else { continue }
            arrows[item.id]?.node.removeFromParentNode()
            arrows[item.id] = nil
            pending.append((item.id, key))
        }
        var obstacles = arrows.values.flatMap { $0.placement.samples(origin: $0.key.origin, direction: $0.key.direction) }
        for (id, key) in pending {
            let reach = radius * 0.85
            let nearby = parts.indices.filter { index in
                let bounds = partBounds[index]
                return simd_length(simd_max(simd_max(bounds.lower - key.origin, key.origin - bounds.upper), .zero)) <= reach
            }
            let placement = RobotRigArrowPlacement.place(origin: key.origin, direction: key.direction, linear: key.linear, scale: radius,
                                                         triangles: nearby.lazy.flatMap { self.parts[$0].mesh.triangles }, obstacles: obstacles)
            obstacles += placement.samples(origin: key.origin, direction: key.direction)
            let node = SCNNode()
            node.name = id.uuidString
            node.addChildNode(Self.arrowNode(placement, origin: key.origin, direction: key.direction))
            arrowsRoot.addChildNode(node)
            arrows[id] = (key, placement, node, nil)
        }
        for item in items {
            guard let arrow = arrows[item.id] else { continue }
            if arrow.node.simdTransform != item.transform { arrow.node.simdTransform = item.transform }
            // Seen facing the axis face (from +direction), a positive right-hand turn is counterclockwise.
            applyArrowStyle(item.id, ArrowStyle(sense: item.linear ? .linear : item.sign > 0 ? .counterclockwise : .clockwise,
                                                highlighted: item.highlighted, hovered: item.id == hoveredArrow))
        }
    }

    private func applyArrowStyle(_ id: UUID, _ style: ArrowStyle) {
        guard var arrow = arrows[id], arrow.style != style else { return }
        let material = arrowMaterials[style] ?? {
            let color: UIColor = switch style.sense {
            case .clockwise: .systemBlue
            case .counterclockwise: .systemGreen
            case .linear: UIColor(white: 0.85, alpha: 1)
            }
            let material = SCNMaterial()
            material.diffuse.contents = style.highlighted || style.hovered ? color : color.withAlphaComponent(0.55)
            material.emission.contents = style.hovered ? UIColor(white: 0.55, alpha: 1)
                : style.highlighted ? color.withAlphaComponent(0.6) : UIColor(white: 0.1, alpha: 1)
            arrowMaterials[style] = material
            return material
        }()
        arrow.node.enumerateHierarchy { node, _ in node.geometry?.materials = [material] }
        arrow.node.childNodes.first?.simdScale = SIMD3(repeating: style.hovered ? 1.12 : 1)
        arrow.style = style
        arrows[id] = arrow
    }

    private func arrowID(at point: CGPoint) -> UUID? {
        hitTest(point, options: [.rootNode: arrowsRoot, .searchMode: SCNHitTestSearchMode.closest.rawValue]).first.flatMap { arrowID(for: $0.node) }
    }

    private func arrowID(for hitNode: SCNNode) -> UUID? {
        var node = hitNode
        while let parent = node.parent, parent !== arrowsRoot { node = parent }
        return node.name.flatMap(UUID.init(uuidString:))
    }

    /// Starts dragging a joint along its arrow, measuring pointer motion along the arrow's on-screen tangent at the grab point.
    func beginArrowDrag(at point: CGPoint) -> Bool {
        guard jointPicking, arrowDrag == nil, axisDrag == nil, ikPlaneDrag == nil,
              let hit = hitTest(point, options: [.rootNode: arrowsRoot, .searchMode: SCNHitTestSearchMode.closest.rawValue]).first,
              let id = arrowID(for: hit.node), let item = arrowItems[id] else { return false }
        let grab = SIMD3<Float>(hit.worldCoordinates)
        let origin4 = item.transform * SIMD4(item.axis.origin, 1)
        let direction4 = item.transform * SIMD4(item.axis.direction, 0)
        let origin = SIMD3(origin4.x, origin4.y, origin4.z)
        let direction = simd_normalize(SIMD3(direction4.x, direction4.y, direction4.z))
        var tangent = direction
        var worldPerUnit: Float = 1
        if !item.linear {
            let offset = grab - origin
            let radial = offset - direction * simd_dot(offset, direction)
            let distance = simd_length(radial)
            guard distance > radius * 1e-4 else { return false }
            tangent = simd_cross(direction, radial) / distance
            worldPerUnit = distance * .pi / 180
        }
        let step = radius * 0.01
        let a = projectPoint(SCNVector3(grab)), b = projectPoint(SCNVector3(grab + tangent * step))
        let screen = CGPoint(x: CGFloat(b.x - a.x), y: CGFloat(b.y - a.y))
        let pixels = hypot(screen.x, screen.y)
        guard pixels > 0.5 else { return false }
        arrowDrag = (id, point, CGPoint(x: screen.x / pixels, y: screen.y / pixels), step / Float(pixels) / worldPerUnit)
        if let style = arrows[id]?.style {
            hoveredArrow = id
            applyArrowStyle(id, ArrowStyle(sense: style.sense, highlighted: style.highlighted, hovered: true))
        }
        return true
    }

    /// Highlights parts hovered in the sidebar hierarchy alongside whatever the pointer is over in the viewport.
    func setTreeHover(_ parts: Set<String>) {
        guard parts != treeHoverParts else { return }
        treeHoverParts = parts
        updateHoverOverlay()
    }

    private func updatePointerHover(at point: CGPoint?) {
        var arrow: UUID?
        var joint: UUID?
        var target = false
        var hovered: Set<String> = []
        if let point, axisDrag == nil, ikPlaneDrag == nil, arrowDrag == nil, hoveredHandle == nil {
            if jointPicking { arrow = arrowID(at: point) }
            if jointPicking, arrow == nil { joint = jointHit(at: point) }
            if arrow == nil, joint == nil, ikTarget != nil {
                target = hitTest(point, options: [.rootNode: ikRoot]).contains { $0.node.name == "IK Target" }
            }
            if arrow == nil, joint == nil, !target,
               let hit = hitTest(point, options: [.rootNode: modelRoot, .searchMode: SCNHitTestSearchMode.closest.rawValue]).first,
               let part = parts.first(where: { $0.node === hit.node }) {
                hovered = ikTarget == nil ? hoverParts?(part.id) ?? [] : ikDragParts.contains(part.id) ? ikDragParts : []
            }
            if target { hovered = ikDragParts }
        }
        if arrow != hoveredArrow {
            let previous = hoveredArrow
            hoveredArrow = arrow
            for id in [previous, arrow].compactMap({ $0 }) {
                if let style = arrows[id]?.style {
                    applyArrowStyle(id, ArrowStyle(sense: style.sense, highlighted: style.highlighted, hovered: id == arrow))
                }
            }
        }
        if target != ikTargetHovered {
            ikTargetHovered = target
            updateIKTargetAppearance()
        }
        if joint != hoveredJoint {
            hoveredJoint = joint
            updateJointMarkerAppearance()
        }
        if hovered != pointerHoverParts {
            pointerHoverParts = hovered
            updateHoverOverlay()
        }
    }

    private func updateIKTargetAppearance() {
        guard let node = ikRoot.childNode(withName: "IK Target", recursively: false) else { return }
        node.simdScale = SIMD3(repeating: ikTargetHovered || ikPlaneDrag != nil ? 1.35 : 1)
        node.geometry?.firstMaterial?.diffuse.contents = ikTargetHovered || ikPlaneDrag != nil ? UIColor.white : UIColor.systemPink
    }

    private func updateHoverOverlay() {
        let wanted = pointerHoverParts.union(treeHoverParts)
        for (id, node) in hoverNodes where !wanted.contains(id) {
            node.removeFromParentNode()
            hoverNodes[id] = nil
        }
        for part in parts where wanted.contains(part.id) && hoverNodes[part.id] == nil {
            guard let geometry = part.node.geometry?.copy() as? SCNGeometry else { continue }
            geometry.materials = [hoverMaterial]
            let node = SCNNode(geometry: geometry)
            node.renderingOrder = 50
            hoverRoot.addChildNode(node)
            hoverNodes[part.id] = node
        }
        syncHoverTransforms()
    }

    private func syncHoverTransforms() {
        guard !hoverNodes.isEmpty else { return }
        for part in parts {
            guard let node = hoverNodes[part.id] else { continue }
            if node.simdTransform != part.node.simdTransform { node.simdTransform = part.node.simdTransform }
            if node.isHidden != part.node.isHidden { node.isHidden = part.node.isHidden }
        }
    }

    private static func arrowNode(_ placement: RobotRigArrowPlacement, origin: SIMD3<Float>, direction: SIMD3<Float>) -> SCNNode {
        let node = SCNNode()
        node.simdPosition = origin + direction * placement.height
        node.simdOrientation = RobotRigArrowPlacement.orientation(direction)
        let cone = SCNCone(topRadius: 0, bottomRadius: CGFloat(placement.head), height: CGFloat(placement.headLength))
        if placement.linear {
            let shaftLength = placement.length - placement.headLength
            let shaft = SCNNode(geometry: SCNCylinder(radius: CGFloat(placement.tube), height: CGFloat(shaftLength)))
            shaft.simdPosition = SIMD3(placement.offset, shaftLength / 2, 0)
            let tip = SCNNode(geometry: cone)
            tip.simdPosition = SIMD3(placement.offset, shaftLength + placement.headLength / 2, 0)
            node.addChildNode(shaft)
            node.addChildNode(tip)
            return node
        }
        let sweep = RobotRigArrowPlacement.sweep
        let segments = 48, sides = 12
        var vertices: [SCNVector3] = [], normals: [SCNVector3] = [], indices: [UInt32] = []
        for index in 0...segments {
            let angle = sweep * Float(index) / Float(segments)
            let outward = SIMD3<Float>(cos(angle), 0, -sin(angle))
            for side in 0..<sides {
                let phi = 2 * Float.pi * Float(side) / Float(sides)
                let normal = outward * cos(phi) + SIMD3(0, sin(phi), 0)
                vertices.append(SCNVector3(outward * placement.offset + normal * placement.tube))
                normals.append(SCNVector3(normal))
            }
        }
        for index in 0..<segments {
            for side in 0..<sides {
                let a = UInt32(index * sides + side), b = UInt32(index * sides + (side + 1) % sides)
                indices += [a, a + UInt32(sides), b, b, a + UInt32(sides), b + UInt32(sides)]
            }
        }
        node.addChildNode(SCNNode(geometry: SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
                                                        elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])))
        let cap = SCNNode(geometry: SCNSphere(radius: CGFloat(placement.tube)))
        cap.simdPosition = SIMD3(placement.offset, 0, 0)
        node.addChildNode(cap)
        let tangent = SIMD3<Float>(-sin(sweep), 0, -cos(sweep))
        let tip = SCNNode(geometry: cone)
        tip.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: tangent)
        tip.simdPosition = SIMD3(cos(sweep), 0, -sin(sweep)) * placement.offset + tangent * placement.headLength / 2
        node.addChildNode(tip)
        return node
    }

    private func showMoveHandles(_ axis: RobotRigAxis) {
        let directions: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
        let colors: [UIColor] = [.systemRed, .systemGreen, .systemBlue]
        let names = ["X", "Y", "Z"]
        gizmoRoot.simdPosition = axis.origin
        for index in directions.indices {
            let handle = SCNNode()
            handle.name = names[index]
            handle.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: directions[index])
            let shaft = SCNNode(geometry: SCNCylinder(radius: CGFloat(radius * 0.012), height: CGFloat(radius * 0.42)))
            shaft.position.y = radius * 0.25
            let tip = SCNNode(geometry: SCNCone(topRadius: 0, bottomRadius: CGFloat(radius * 0.045), height: CGFloat(radius * 0.16)))
            tip.position.y = radius * 0.54
            for node in [shaft, tip] {
                node.name = names[index]
                let material = SCNMaterial()
                material.lightingModel = .constant
                material.diffuse.contents = colors[index]
                material.readsFromDepthBuffer = false
                material.writesToDepthBuffer = false
                node.geometry?.materials = [material]
                node.renderingOrder = 100
                handle.addChildNode(node)
            }
            gizmoRoot.addChildNode(handle)
            let text = SCNText(string: names[index], extrusionDepth: 0)
            text.font = .systemFont(ofSize: 1, weight: .bold)
            text.firstMaterial = tip.geometry?.firstMaterial
            let label = SCNNode(geometry: text)
            label.simdScale = SIMD3(repeating: radius * 0.07)
            label.simdPosition = directions[index] * radius * 0.69
            label.constraints = [SCNBillboardConstraint()]
            label.renderingOrder = 100
            gizmoRoot.addChildNode(label)
        }
        updateHandleAppearance()
    }

    private func handleName(at point: CGPoint) -> String? {
        hitTest(point, options: [.rootNode: gizmoRoot, .searchMode: SCNHitTestSearchMode.all.rawValue])
            .first(where: { ["X", "Y", "Z"].contains($0.node.name ?? "") })?.node.name
    }

    @objc private func hoverHandle(_ gesture: UIHoverGestureRecognizer) {
        let point = gesture.state == .began || gesture.state == .changed ? gesture.location(in: self) : nil
        updateHandleHover(at: point)
        updatePointerHover(at: point)
    }

    func updateHandleHover(at point: CGPoint?) {
        hoveredHandle = point.flatMap { handleName(at: $0) }
        updateHandleAppearance()
    }

    private func updateHandleAppearance() {
        let colors: [String: UIColor] = ["X": .systemRed, "Y": .systemGreen, "Z": .systemBlue]
        for handle in gizmoRoot.childNodes {
            guard let name = handle.name, let color = colors[name] else { continue }
            let highlighted = name == activeHandle || (activeHandle == nil && name == hoveredHandle)
            for node in handle.childNodes {
                node.geometry?.firstMaterial?.diffuse.contents = highlighted ? UIColor.white : color
                node.geometry?.firstMaterial?.emission.contents = highlighted ? color : UIColor.black
            }
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === axisPan else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        let location = axisPan.location(in: self)
        let translation = axisPan.translation(in: self)
        return beginAxisDrag(at: CGPoint(x: location.x - translation.x, y: location.y - translation.y))
            || beginArrowDrag(at: CGPoint(x: location.x - translation.x, y: location.y - translation.y))
    }

    func showIK(target: SIMD3<Float>, endpoint: SIMD3<Float>, parts: Set<String>) {
        ikTarget = target
        movableAxis = RobotRigAxis(origin: target, direction: SIMD3(0, 1, 0))
        overlayRoot.childNodes.forEach { $0.removeFromParentNode() }
        gizmoRoot.childNodes.forEach { $0.removeFromParentNode() }
        ikRoot.childNodes.forEach { $0.removeFromParentNode() }
        showMoveHandles(movableAxis!)
        for (point, color, name) in [(target, UIColor.systemPink, "IK Target"), (endpoint, UIColor.systemCyan, "IK Helper")] {
            let node = SCNNode(geometry: SCNSphere(radius: CGFloat(radius * 0.035)))
            node.simdPosition = point
            node.name = name
            node.geometry?.firstMaterial?.lightingModel = .constant
            node.geometry?.firstMaterial?.diffuse.contents = color
            node.geometry?.firstMaterial?.readsFromDepthBuffer = false
            node.renderingOrder = 101
            ikRoot.addChildNode(node)
        }
        updateIKTargetAppearance()
        let line = SCNGeometry(sources: [SCNGeometrySource(vertices: [SCNVector3(endpoint), SCNVector3(target)])],
                               elements: [SCNGeometryElement(indices: [Int32(0), 1], primitiveType: .line)])
        line.firstMaterial?.lightingModel = .constant
        line.firstMaterial?.diffuse.contents = UIColor.systemPink
        line.firstMaterial?.readsFromDepthBuffer = false
        let node = SCNNode(geometry: line)
        node.renderingOrder = 100
        ikRoot.addChildNode(node)
    }

    func beginAxisDrag(at point: CGPoint) -> Bool {
        guard let axis = movableAxis, axisDrag == nil, ikPlaneDrag == nil else { return false }
        guard let name = handleName(at: point) else {
            guard let target = ikTarget else { return false }
            // Background drags fall through to camera orbit.
            let hits = hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
            let targetHit = hits.contains { $0.node.parent === ikRoot }
            let partHit = hits.first(where: { hit in parts.contains { $0.node === hit.node } })
            let selectedHit = partHit.map { hit in parts.contains { $0.node === hit.node && ikDragParts.contains($0.id) } } ?? false
            guard targetHit || selectedHit else { return false }
            ikPlaneDrag = (target, point, projectPoint(SCNVector3(target)).z)
            updateHandleHover(at: nil)
            onIKDragBegan?()
            return true
        }
        let direction: SIMD3<Float>
        switch name {
        case "X": direction = SIMD3(1, 0, 0)
        case "Y": direction = SIMD3(0, 1, 0)
        default: direction = SIMD3(0, 0, 1)
        }
        guard let parameter = axisParameter(at: point, origin: axis.origin, direction: direction) else { return false }
        axisDrag = (axis, direction, parameter)
        activeHandle = name
        hoveredHandle = nil
        updateHandleAppearance()
        if ikTarget != nil { onIKDragBegan?() }
        return true
    }

    private func axisParameter(at point: CGPoint, origin: SIMD3<Float>, direction: SIMD3<Float>) -> Float? {
        let near = SIMD3<Float>(unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 0)))
        let far = SIMD3<Float>(unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 1)))
        let ray = simd_normalize(far - near)
        let alignment = simd_dot(ray, direction)
        let denominator = 1 - alignment * alignment
        guard denominator > 0.005 else { return nil }
        let offset = origin - near
        let parameter = (alignment * simd_dot(ray, offset) - simd_dot(direction, offset)) / denominator
        return parameter.isFinite ? parameter : nil
    }

    @objc private func dragAxis(_ gesture: UIPanGestureRecognizer) {
        moveAxisDrag(to: gesture.location(in: self), state: gesture.state)
    }

    func moveAxisDrag(to point: CGPoint, state: UIGestureRecognizer.State) {
        if let drag = arrowDrag {
            let aborted = state == .cancelled || state == .failed
            if aborted || state == .ended { arrowDrag = nil }
            let along = (point.x - drag.start.x) * drag.direction.x + (point.y - drag.start.y) * drag.direction.y
            onArrowDrag?(drag.id, aborted ? 0 : Float(along) * drag.unitsPerPixel, state)
            return
        }
        if let drag = ikPlaneDrag {
            let finished = state == .ended || state == .cancelled || state == .failed
            let start = SIMD3<Float>(unprojectPoint(SCNVector3(Float(drag.screen.x), Float(drag.screen.y), drag.depth)))
            let end = SIMD3<Float>(unprojectPoint(SCNVector3(Float(point.x), Float(point.y), drag.depth)))
            let target = state == .cancelled || state == .failed ? drag.target : drag.target + end - start
            if finished { ikPlaneDrag = nil }
            onIKMove?(target, state)
            return
        }
        guard let drag = axisDrag else { return }
        var axis = drag.axis
        if state != .cancelled && state != .failed,
           let parameter = axisParameter(at: point, origin: axis.origin, direction: drag.direction) {
            axis.origin += drag.direction * (parameter - drag.parameter)
        }
        let finished = state == .ended || state == .cancelled || state == .failed
        if finished {
            activeHandle = nil
            updateHandleAppearance()
        }
        if ikTarget != nil {
            if finished { axisDrag = nil }
            onIKMove?(axis.origin, state)
            return
        }
        axisDrag = nil
        showAxis(axis, movable: true)
        if !finished { axisDrag = drag }
        onAxisMove?(axis, state)
    }

    func cancelAxisDrag() {
        if let drag = arrowDrag {
            arrowDrag = nil
            onArrowDrag?(drag.id, 0, .cancelled)
        }
        activeHandle = nil
        hoveredHandle = nil
        updateHandleAppearance()
        if let drag = ikPlaneDrag {
            ikPlaneDrag = nil
            onIKMove?(drag.target, .cancelled)
            return
        }
        guard let drag = axisDrag else { return }
        axisDrag = nil
        if ikTarget != nil {
            onIKMove?(drag.axis.origin, .cancelled)
            return
        }
        showAxis(drag.axis, movable: true)
        onAxisMove?(drag.axis, .cancelled)
    }

    @objc private func pick(_ gesture: UITapGestureRecognizer) {
        pickModifiers = gesture.modifierFlags
        pick(at: gesture.location(in: self))
        pickModifiers = []
    }

    func pick(at point: CGPoint) {
        if jointPicking, axisDrag == nil, ikPlaneDrag == nil, let id = arrowID(at: point) {
            onArrowPick?(id)
            return
        }
        if jointPicking, axisDrag == nil, ikPlaneDrag == nil, let id = jointHit(at: point) {
            onJointPick?(id)
            return
        }
        if axisDrag == nil, ikPlaneDrag == nil, hitTest(point, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue]).isEmpty {
            onEmptyPick?()
            return
        }
        guard movableAxis == nil || ikTarget != nil else { return }
        guard let hit = hitTest(point, options: [.rootNode: modelRoot, .searchMode: SCNHitTestSearchMode.closest.rawValue]).first,
              let part = parts.first(where: { $0.node === hit.node }),
              let triangle = part.mesh.triangles.firstIndex(where: { $0.element == hit.geometryIndex && $0.face == hit.faceIndex }) else { return }
        if let onHelperPick {
            let local = part.node.simdConvertPosition(SIMD3<Float>(hit.worldCoordinates), from: nil)
            let rest = part.rest * SIMD4(local, 1)
            onHelperPick(part.id, SIMD3(rest.x, rest.y, rest.z))
            return
        }
        onPick?(part.id, triangle)
    }

    #if DEBUG
    var shownArrowIDs: Set<UUID> { Set(arrows.keys) }

    var renderedMeshNodeCount: Int {
        batchRoot.childNodes.reduce(0) { $0 + $1.childNodes.count } + parts.filter { $0.node.categoryBitMask != Self.partCategory && !$0.node.isHidden }.count
    }
    #endif

    private func makeBatch(_ ids: Set<String>) -> SCNNode {
        var buckets: [BatchKey: BatchBucket] = [:]
        for id in ids.sorted() {
            for chunk in batchChunks[id] ?? [] {
                let bucket = buckets[chunk.key] ?? BatchBucket(material: chunk.material, sources: chunk.data.count)
                buckets[chunk.key] = bucket
                for index in bucket.data.indices { bucket.data[index].append(chunk.data[index]) }
                let base = UInt32(bucket.vertexCount)
                bucket.indices.append(contentsOf: chunk.indices.lazy.map { $0 + base })
                bucket.vertexCount += chunk.vertexCount
            }
        }
        let node = SCNNode()
        for (key, bucket) in buckets {
            let sources = zip(key.layout, bucket.data).map { layout, data in
                SCNGeometrySource(data: data, semantic: SCNGeometrySource.Semantic(rawValue: layout.semantic), vectorCount: bucket.vertexCount,
                                  usesFloatComponents: layout.floats, componentsPerVector: layout.components, bytesPerComponent: layout.bytes,
                                  dataOffset: 0, dataStride: layout.components * layout.bytes)
            }
            let geometry = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: bucket.indices, primitiveType: .triangles)])
            geometry.materials = [bucket.material]
            node.addChildNode(SCNNode(geometry: geometry))
        }
        return node
    }

    /// Bakes a part's rest transform into compact vertex buffers; empty when its buffers can't be merged.
    private static func batchChunks(for part: Part) -> [BatchChunk] {
        guard let geometry = part.node.geometry, !part.materials.isEmpty, !geometry.sources.isEmpty else { return [] }
        let transformed: Set<SCNGeometrySource.Semantic> = [.vertex, .normal, .tangent]
        for source in geometry.sources where transformed.contains(source.semantic) {
            guard source.usesFloatComponents, source.bytesPerComponent == 4, source.componentsPerVector >= 3 else { return [] }
        }
        let rest = part.rest
        let linear = simd_float3x3(SIMD3(rest.columns.0.x, rest.columns.0.y, rest.columns.0.z),
                                   SIMD3(rest.columns.1.x, rest.columns.1.y, rest.columns.1.z),
                                   SIMD3(rest.columns.2.x, rest.columns.2.y, rest.columns.2.z))
        let normalMatrix = linear.inverse.transpose
        let mirrored = linear.determinant < 0
        let layout = geometry.sources.map {
            SourceLayout(semantic: $0.semantic.rawValue, floats: $0.usesFloatComponents, components: $0.componentsPerVector, bytes: $0.bytesPerComponent)
        }
        let vertexCount = geometry.sources.map(\.vectorCount).min() ?? 0
        var chunks: [BatchChunk] = []
        for (elementIndex, element) in geometry.elements.enumerated() where element.primitiveCount > 0 {
            guard var indices = try? triangleIndices(element, vertexCount: vertexCount) else { return [] }
            var remap: [UInt32: UInt32] = [:]
            var order: [Int] = []
            for index in indices.indices {
                let original = indices[index]
                if let mapped = remap[original] {
                    indices[index] = mapped
                } else {
                    let mapped = UInt32(order.count)
                    remap[original] = mapped
                    order.append(Int(original))
                    indices[index] = mapped
                }
            }
            // Baking a mirroring transform flips winding, which the node transform used to compensate for.
            if mirrored {
                for start in stride(from: 0, to: indices.count, by: 3) { indices.swapAt(start + 1, start + 2) }
            }
            var data: [Data] = []
            for source in geometry.sources {
                let size = source.componentsPerVector * source.bytesPerComponent
                let highest = order.max() ?? 0
                guard source.dataOffset >= 0, source.dataStride >= size,
                      source.dataOffset + highest * source.dataStride + size <= source.data.count else { return [] }
                var output = Data(count: order.count * size)
                source.data.withUnsafeBytes { input in
                    output.withUnsafeMutableBytes { out in
                        for (vertex, original) in order.enumerated() {
                            let from = source.dataOffset + original * source.dataStride
                            let to = vertex * size
                            out.baseAddress!.advanced(by: to).copyMemory(from: input.baseAddress!.advanced(by: from), byteCount: size)
                            guard transformed.contains(source.semantic) else { continue }
                            let value = SIMD3(input.loadUnaligned(fromByteOffset: from, as: Float.self),
                                              input.loadUnaligned(fromByteOffset: from + 4, as: Float.self),
                                              input.loadUnaligned(fromByteOffset: from + 8, as: Float.self))
                            var result: SIMD3<Float>
                            switch source.semantic {
                            case .vertex:
                                let point = rest * SIMD4(value, 1)
                                result = SIMD3(point.x, point.y, point.z)
                            case .normal:
                                result = normalMatrix * value
                            default:
                                result = linear * value
                            }
                            if source.semantic != .vertex, simd_length_squared(result) > 0 { result = simd_normalize(result) }
                            out.storeBytes(of: result.x, toByteOffset: to, as: Float.self)
                            out.storeBytes(of: result.y, toByteOffset: to + 4, as: Float.self)
                            out.storeBytes(of: result.z, toByteOffset: to + 8, as: Float.self)
                        }
                    }
                }
                data.append(output)
            }
            let material = part.materials[elementIndex % part.materials.count]
            chunks.append(BatchChunk(key: BatchKey(material: ObjectIdentifier(material), layout: layout), material: material,
                                     data: data, vertexCount: order.count, indices: indices))
        }
        return chunks
    }

    private static func positions(_ source: SCNGeometrySource) throws -> [SIMD3<Float>] {
        guard source.usesFloatComponents, source.bytesPerComponent == 4, source.componentsPerVector >= 3,
              source.vectorCount <= 1_500_000, source.dataStride >= 12, source.dataOffset >= 0 else { throw RobotRigError.invalid("Unsupported position buffer") }
        return try source.data.withUnsafeBytes { bytes in
            try (0..<source.vectorCount).map { index in
                let offset = source.dataOffset + index * source.dataStride
                guard offset <= bytes.count - 12 else { throw RobotRigError.invalid("Truncated position buffer") }
                return SIMD3(bytes.loadUnaligned(fromByteOffset: offset, as: Float.self),
                             bytes.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                             bytes.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
            }
        }
    }

    private static func triangleIndices(_ element: SCNGeometryElement, vertexCount: Int) throws -> [UInt32] {
        guard element.primitiveType == .triangles, element.primitiveCount <= 500_000,
              [1, 2, 4].contains(element.bytesPerIndex) else { throw RobotRigError.invalid("Only triangle primitives are supported") }
        let count = element.primitiveCount * 3
        guard element.data.count >= count * element.bytesPerIndex else { throw RobotRigError.invalid("Truncated index buffer") }
        return try element.data.withUnsafeBytes { bytes in
            try (0..<count).map { index in
                let offset = index * element.bytesPerIndex
                let value: UInt32
                switch element.bytesPerIndex {
                case 1: value = UInt32(bytes.load(fromByteOffset: offset, as: UInt8.self))
                case 2: value = UInt32(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
                default: value = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                }
                guard value < vertexCount else { throw RobotRigError.invalid("Index outside vertex buffer") }
                return value
            }
        }
    }
}

enum RobotModelStorage {
    static let library = RobotModelLibrary(root: root)
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("RobotModels", isDirectory: true)
    }

    static func stage(_ url: URL) throws -> (URL, String) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size >= 20, size <= 100 * 1024 * 1024 else { throw RobotRigError.invalid("GLB must be between 20 bytes and 100 MB") }
        let data = try Data(contentsOf: url)
        try validateGLB(data)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let directory = root.appendingPathComponent(hash, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent("model.glb")
        try data.write(to: target, options: .atomic)
        return (target, hash)
    }

    static func validateGLB(_ data: Data) throws {
        guard data.count >= 20 else { throw RobotRigError.invalid("Truncated GLB") }
        let header = data.withUnsafeBytes { bytes in
            stride(from: 0, to: 20, by: 4).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)) }
        }
        guard header[0] == 0x46546C67, header[1] == 2, header[2] == data.count,
              header[4] == 0x4E4F534A, header[3] <= data.count - 20,
              let json = try JSONSerialization.jsonObject(with: data.subdata(in: 20..<(20 + Int(header[3])))) as? [String: Any] else {
            throw RobotRigError.invalid("Invalid GLB 2.0 file")
        }
        let extensions = json["extensionsRequired"] as? [String] ?? []
        let supported: Set<String> = ["KHR_materials_unlit", "KHR_texture_transform", "EXT_meshopt_compression", "KHR_mesh_quantization", "EXT_texture_webp"]
        guard Set(extensions).isSubset(of: supported) else { throw RobotRigError.invalid("Unsupported required GLB extensions: \(extensions.joined(separator: ", "))") }
        guard (json["skins"] as? [Any] ?? []).isEmpty else { throw RobotRigError.invalid("Rig editor requires rigid meshes, not skinning") }
        for key in ["buffers", "images"] {
            for resource in json[key] as? [[String: Any]] ?? [] {
                guard resource["uri"] == nil else { throw RobotRigError.invalid("GLB resources must be embedded in its binary buffer") }
                if let length = resource["byteLength"] as? Int {
                    guard length >= 0, length <= 128 * 1024 * 1024 else { throw RobotRigError.invalid("Decoded buffer exceeds 128 MB") }
                }
            }
        }
        for buffer in json["bufferViews"] as? [[String: Any]] ?? [] {
            if let extensions = buffer["extensions"] as? [String: Any],
               let compression = extensions["EXT_meshopt_compression"] as? [String: Any] {
                guard let count = compression["count"] as? Int, let stride = compression["byteStride"] as? Int,
                      count >= 0, count <= 1_500_000, stride > 0, stride <= 256,
                      count * stride <= 128 * 1024 * 1024 else { throw RobotRigError.invalid("Compressed buffer exceeds decoding limits") }
            }
        }
        var count = 0
        for accessor in json["accessors"] as? [[String: Any]] ?? [] {
            let length = accessor["count"] as? Int ?? 0
            guard length >= 0, length <= 1_500_000 else { throw RobotRigError.invalid("Oversized geometry accessor") }
            count += length
            guard count < 12_000_000 else { throw RobotRigError.invalid("Model geometry is too large") }
        }
        for mesh in json["meshes"] as? [[String: Any]] ?? [] {
            for primitive in mesh["primitives"] as? [[String: Any]] ?? [] {
                guard (primitive["mode"] as? Int ?? 4) == 4,
                      (primitive["targets"] as? [Any] ?? []).isEmpty else { throw RobotRigError.invalid("Only rigid triangle meshes are supported") }
            }
        }
    }

    static func loadDocument(at url: URL, hash: String) throws -> RobotRigDocument {
        let state = url.deletingLastPathComponent().appendingPathComponent("rig.json")
        guard FileManager.default.fileExists(atPath: state.path) else { return RobotRigDocument(assetHash: hash) }
        let document = try JSONDecoder().decode(RobotRigDocument.self, from: Data(contentsOf: state))
        guard document.assetHash == hash else { throw RobotRigError.invalid("Rig does not match the model") }
        return document
    }

    static func save(_ document: RobotRigDocument, at url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(document).write(to: url.deletingLastPathComponent().appendingPathComponent("rig.json"), options: .atomic)
        UserDefaults.standard.set(document.assetHash, forKey: "RobotModel.lastAsset")
    }
}