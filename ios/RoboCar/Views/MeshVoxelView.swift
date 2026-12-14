//
//  MeshVoxelView.swift
//  RoboCar

import UIKit
import SceneKit
import simd

final class MeshVoxelView: UIView {

    var occupancyGrid: OccupancyGrid?

    private var meshAnchors: [MeshAnchorSnapshot] = []
    private let scnView = SCNView()
    private let scene = SCNScene()
    private let geometryRoot = SCNNode()
    private let deviceNode = SCNNode()
    private let cameraNode = SCNNode()

    private var cameraAzimuth: Float = 0
    private var cameraElevation: Float = 0.85
    private var cameraDistance: Float = 8.0
    private var deviceHeight: Float = 0.3   // ARKit Y of the device; updated from devicePosition.z
    private var panOffset = SIMD2<Float>(0, 0)   // ARKit X/Z offset of the orbit pivot from the device

    private var isBuilding = false
    private var needsRebuild = false
    private var hasAutoOrientedCamera = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupSceneView()
        setupScene()
        setupGestures()
        setupLegend()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Setup

    private func setupSceneView() {
        scnView.translatesAutoresizingMaskIntoConstraints = false
        scnView.scene = scene
        scnView.backgroundColor = UIColor(white: 0.06, alpha: 1)
        scnView.allowsCameraControl = false
        scnView.antialiasingMode = .multisampling2X
        addSubview(scnView)
        NSLayoutConstraint.activate([
            scnView.topAnchor.constraint(equalTo: topAnchor),
            scnView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scnView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scnView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func setupScene() {
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light!.type = .ambient
        ambient.light!.color = UIColor(white: 0.45, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light!.type = .directional
        sun.light!.color = UIColor(white: 0.75, alpha: 1)
        sun.eulerAngles = SCNVector3(-Float.pi / 3.2, Float.pi / 4.5, 0)
        scene.rootNode.addChildNode(sun)

        scene.rootNode.addChildNode(geometryRoot)

        let coneGeo = SCNCone(topRadius: 0, bottomRadius: 0.09, height: 0.20)
        coneGeo.firstMaterial!.diffuse.contents = UIColor.cyan
        coneGeo.firstMaterial!.lightingModel = .lambert
        deviceNode.geometry = coneGeo
        scene.rootNode.addChildNode(deviceNode)

        cameraNode.camera = SCNCamera()
        cameraNode.camera!.zFar = 200
        cameraNode.camera!.fieldOfView = 58
        scene.rootNode.addChildNode(cameraNode)
        updateCamera(cx: 0, cz: 0)
    }

    private func setupGestures() {
        let orbit = UIPanGestureRecognizer(target: self, action: #selector(handleOrbit))
        orbit.maximumNumberOfTouches = 1
        addGestureRecognizer(orbit)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        pan.minimumNumberOfTouches = 2
        pan.allowedScrollTypesMask = .all
        pan.delegate = self
        addGestureRecognizer(pan)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))
        pinch.delegate = self
        addGestureRecognizer(pinch)

        let rotation = UIRotationGestureRecognizer(target: self, action: #selector(handleRotation))
        rotation.delegate = self
        addGestureRecognizer(rotation)

        let reset = UITapGestureRecognizer(target: self, action: #selector(handleReset))
        reset.numberOfTapsRequired = 2
        addGestureRecognizer(reset)
    }

    private func setupLegend() {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = UIColor(white: 0, alpha: 0.55)
        container.layer.cornerRadius = 8
        addSubview(container)

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 5
        container.addSubview(stack)

        let entries: [MeshClassification] = [.wall, .floor, .table, .seat, .window, .door]
        for cls in entries {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 5
            row.alignment = .center

            let swatch = UIView()
            swatch.translatesAutoresizingMaskIntoConstraints = false
            swatch.layer.cornerRadius = 3
            let c = cls.color
            swatch.backgroundColor = UIColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
            NSLayoutConstraint.activate([
                swatch.widthAnchor.constraint(equalToConstant: 10),
                swatch.heightAnchor.constraint(equalToConstant: 10),
            ])

            let lbl = UILabel()
            lbl.text = cls.label
            lbl.textColor = UIColor(white: 0.9, alpha: 1)
            lbl.font = .systemFont(ofSize: 10, weight: .medium)

            row.addArrangedSubview(swatch)
            row.addArrangedSubview(lbl)
            stack.addArrangedSubview(row)
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),

            container.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            container.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }

    // MARK: - Camera

    @objc private func handleOrbit(_ g: UIPanGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { return }

        let delta = g.translation(in: self)
        guard delta != .zero else { return }

        cameraAzimuth -= Float(delta.x) * 0.01
        cameraElevation = max(0.1, min(.pi / 2 - 0.05, cameraElevation + Float(delta.y) * 0.01))
        g.setTranslation(.zero, in: self)
        updateCameraForDevice()
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { return }

        let delta = g.translation(in: self)
        guard delta != .zero, bounds.height > 0 else { return }
        g.setTranslation(.zero, in: self)

        // World units per screen point at the pivot (fieldOfView is vertical).
        let fov = Float(cameraNode.camera?.fieldOfView ?? 58) * .pi / 180
        let unitsPerPoint = 2 * cameraDistance * tan(fov / 2) / Float(bounds.height)
        let right = SIMD2<Float>(cos(cameraAzimuth), -sin(cameraAzimuth))
        let forward = SIMD2<Float>(-sin(cameraAzimuth), -cos(cameraAzimuth))
        // Ground motion is foreshortened when looking from a low angle.
        let forwardScale = 1 / max(sin(cameraElevation), 0.3)
        panOffset -= right * Float(delta.x) * unitsPerPoint
        panOffset += forward * Float(delta.y) * unitsPerPoint * forwardScale
        updateCameraForDevice()
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard g.state == .changed else { return }
        cameraDistance = max(1, min(30, cameraDistance / Float(g.scale)))
        g.scale = 1
        updateCameraForDevice()
    }

    @objc private func handleRotation(_ g: UIRotationGestureRecognizer) {
        guard g.state == .changed else { return }
        cameraAzimuth += Float(g.rotation)
        g.rotation = 0
        updateCameraForDevice()
    }

    @objc private func handleReset() {
        panOffset = .zero
        cameraElevation = 0.85
        cameraDistance = 8
        if let heading = occupancyGrid?.devicePosition.heading {
            cameraAzimuth = heading + .pi
        }
        updateCameraForDevice()
    }

    private func updateCameraForDevice() {
        let pos = occupancyGrid?.devicePosition ?? .zero
        updateCamera(cx: pos.x, cz: pos.y)
    }

    // cx/cz are the ARKit X and Z of the device; the camera orbits the device plus panOffset.
    private func updateCamera(cx: Float, cz: Float) {
        let d = cameraDistance
        let px = cx + panOffset.x
        let pz = cz + panOffset.y
        let camX = px + d * cos(cameraElevation) * sin(cameraAzimuth)
        let camZ = pz + d * cos(cameraElevation) * cos(cameraAzimuth)
        let camY = deviceHeight + d * sin(cameraElevation)
        cameraNode.simdPosition = SIMD3(camX, camY, camZ)
        // Built from yaw/pitch directly: look(at:) reuses the node's current up vector, which drifts into a roll.
        cameraNode.simdOrientation = simd_quatf(angle: cameraAzimuth, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: -cameraElevation, axis: SIMD3(1, 0, 0))
    }

    // SceneKit's +Y cone tipped to +Z, then yawed so it points along the ARKit heading (sin h, 0, cos h).
    private func updateDeviceNode(_ pos: DevicePosition) {
        deviceNode.simdPosition = SIMD3(pos.x, pos.z, pos.y)
        deviceNode.simdOrientation = simd_quatf(angle: pos.heading, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0))
    }

    // MARK: - Public Interface

    /// Update device cone and camera without rebuilding mesh geometry.
    func refresh() {
        guard let pos = occupancyGrid?.devicePosition else { return }
        if !hasAutoOrientedCamera {
            hasAutoOrientedCamera = true
            // Start behind the robot so its forward is screen-up, matching the 2D map.
            cameraAzimuth = pos.heading + .pi
        }
        deviceHeight = pos.z
        updateDeviceNode(pos)
        updateCamera(cx: pos.x, cz: pos.y)
    }

    /// Replace stored mesh anchors and trigger an async geometry rebuild.
    func updateMeshAnchors(_ anchors: [MeshAnchorSnapshot]) {
        meshAnchors = anchors
        rebuildMesh()
    }

    // MARK: - Mesh Building

    private func rebuildMesh() {
        guard !isBuilding else {
            needsRebuild = true
            return
        }
        isBuilding = true
        needsRebuild = false

        let anchors = meshAnchors
        let pos = occupancyGrid?.devicePosition ?? .zero

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let nodes = anchors.compactMap { self.makeAnchorNode($0) }
            DispatchQueue.main.async {
                self.geometryRoot.childNodes.forEach { $0.removeFromParentNode() }
                nodes.forEach { self.geometryRoot.addChildNode($0) }
                self.deviceHeight = pos.z
                self.updateDeviceNode(pos)
                self.updateCamera(cx: pos.x, cz: pos.y)
                self.isBuilding = false
                if self.needsRebuild { self.rebuildMesh() }
            }
        }
    }

    private func makeAnchorNode(_ anchor: MeshAnchorSnapshot) -> SCNNode? {
        guard let vData = Data(base64Encoded: anchor.verticesB64),
              let iData = Data(base64Encoded: anchor.indicesB64),
              let cData = Data(base64Encoded: anchor.classificationsB64),
              anchor.transform.count == 16,
              anchor.triangleCount > 0 else { return nil }

        let vertexCount = anchor.vertexCount
        let triangleCount = anchor.triangleCount

        guard vData.count == vertexCount * 12,
              iData.count == triangleCount * 12 else { return nil }

        let localVerts: [Float] = vData.withUnsafeBytes { ptr in
            Array(ptr.bindMemory(to: Float.self))
        }
        let indices: [UInt32] = iData.withUnsafeBytes { ptr in
            Array(ptr.bindMemory(to: UInt32.self))
        }
        let classBytes = Array(cData)
        let vertexColorBytes = anchor.vertexColorsB64.flatMap { Data(base64Encoded: $0) }
        let hasVertexColors = vertexColorBytes?.count == vertexCount * 4

        // Reconstruct column-major 4x4 transform
        let t = anchor.transform
        let mat = simd_float4x4(columns: (
            simd_float4(t[0],  t[1],  t[2],  t[3]),
            simd_float4(t[4],  t[5],  t[6],  t[7]),
            simd_float4(t[8],  t[9],  t[10], t[11]),
            simd_float4(t[12], t[13], t[14], t[15])
        ))

        // Transform vertices to ARKit world space (which maps directly to SceneKit space)
        var worldVerts = [Float](repeating: 0, count: vertexCount * 3)
        for i in 0..<vertexCount {
            let lv = simd_float4(localVerts[i*3], localVerts[i*3+1], localVerts[i*3+2], 1)
            let wv = mat * lv
            worldVerts[i*3]   = wv.x
            worldVerts[i*3+1] = wv.y
            worldVerts[i*3+2] = wv.z
        }

        // Accumulate face normals per vertex for smooth shading
        var accNormals = [simd_float3](repeating: .zero, count: vertexCount)
        for f in 0..<triangleCount {
            let i0 = Int(indices[f*3]), i1 = Int(indices[f*3+1]), i2 = Int(indices[f*3+2])
            guard i0 < vertexCount, i1 < vertexCount, i2 < vertexCount else { continue }
            let v0 = simd_float3(worldVerts[i0*3], worldVerts[i0*3+1], worldVerts[i0*3+2])
            let v1 = simd_float3(worldVerts[i1*3], worldVerts[i1*3+1], worldVerts[i1*3+2])
            let v2 = simd_float3(worldVerts[i2*3], worldVerts[i2*3+1], worldVerts[i2*3+2])
            let faceNorm = simd_normalize(simd_cross(v1 - v0, v2 - v0))
            guard !faceNorm.x.isNaN else { continue }
            accNormals[i0] += faceNorm
            accNormals[i1] += faceNorm
            accNormals[i2] += faceNorm
        }
        var normalFloats = [Float](repeating: 0, count: vertexCount * 3)
        for i in 0..<vertexCount {
            let len = simd_length(accNormals[i])
            let n = len > 0.0001 ? accNormals[i] / len : simd_float3(0, 1, 0)
            normalFloats[i*3]   = n.x
            normalFloats[i*3+1] = n.y
            normalFloats[i*3+2] = n.z
        }

        // Group triangles by classification (skip ceiling = 3)
        var classGroups: [UInt8: [UInt32]] = [:]
        for f in 0..<triangleCount {
            let cls: UInt8 = f < classBytes.count ? classBytes[f] : 0
            guard cls != 3 else { continue }
            if classGroups[cls] == nil { classGroups[cls] = [] }
            classGroups[cls]!.append(contentsOf: [indices[f*3], indices[f*3+1], indices[f*3+2]])
        }
        guard !classGroups.isEmpty else { return nil }

        let posData  = worldVerts.withUnsafeBufferPointer { Data(buffer: $0) }
        let normData = normalFloats.withUnsafeBufferPointer { Data(buffer: $0) }

        let posSource = SCNGeometrySource(data: posData, semantic: .vertex,
            vectorCount: vertexCount, usesFloatComponents: true,
            componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let normSource = SCNGeometrySource(data: normData, semantic: .normal,
            vectorCount: vertexCount, usesFloatComponents: true,
            componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)

        var sources = [posSource, normSource]
        if hasVertexColors, let vertexColorBytes {
            let colorFloats = makeNormalizedColorFloats(from: vertexColorBytes)
            let colorData = colorFloats.withUnsafeBufferPointer { Data(buffer: $0) }
            let colorSource = SCNGeometrySource(data: colorData, semantic: .color,
                vectorCount: vertexCount, usesFloatComponents: true,
                componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
            sources.append(colorSource)
        }

        var elements:  [SCNGeometryElement] = []
        var materials: [SCNMaterial] = []

        for (cls, triIndices) in classGroups.sorted(by: { $0.key < $1.key }) {
            let idxData = triIndices.withUnsafeBufferPointer { Data(buffer: $0) }
            let element = SCNGeometryElement(data: idxData, primitiveType: .triangles,
                primitiveCount: triIndices.count / 3, bytesPerIndex: 4)
            elements.append(element)

            let mat = SCNMaterial()
            if hasVertexColors {
                mat.diffuse.contents = UIColor.white
            } else {
                let classification = MeshClassification(rawValue: cls) ?? .none
                let c = classification.color
                mat.diffuse.contents = UIColor(red: c.r, green: c.g, blue: c.b, alpha: 0.9)
            }
            mat.lightingModel = .lambert
            mat.isDoubleSided = true
            materials.append(mat)
        }

        let geo = SCNGeometry(sources: sources, elements: elements)
        geo.materials = materials
        return SCNNode(geometry: geo)
    }

    private func makeNormalizedColorFloats(from data: Data) -> [Float] {
        var colors: [Float] = []
        colors.reserveCapacity(data.count)
        for byte in data {
            colors.append(Float(byte) / 255.0)
        }
        return colors
    }
}

extension MeshVoxelView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer.view === other.view
    }
}
