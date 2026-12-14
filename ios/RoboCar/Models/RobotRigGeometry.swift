import Foundation
import simd

struct RobotRigTriangle {
    var first: SIMD3<Float>
    var second: SIMD3<Float>
    var third: SIMD3<Float>
    var element: Int
    var face: Int

    var cross: SIMD3<Float> { simd_cross(second - first, third - first) }
    var area: Float { simd_length(cross) * 0.5 }
    var center: SIMD3<Float> { (first + second + third) / 3 }
}

struct RobotRigSurface {
    var triangles: Set<Int>
    var axis: RobotRigAxis
}

struct RobotRigGeometry {
    let triangles: [RobotRigTriangle]
    let tolerance: Float
    let neighbors: [[Int]]

    private struct VertexKey: Hashable {
        let components: SIMD3<Int64>
    }
    private struct Edge: Hashable {
        let lower: Int
        let upper: Int
    }

    init(triangles: [RobotRigTriangle]) throws {
        guard !triangles.isEmpty, triangles.count <= 1_000_000 else { throw RobotRigError.invalid("Unsupported triangle count") }
        var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var upper = -lower
        for triangle in triangles {
            for point in [triangle.first, triangle.second, triangle.third] {
                guard point.isFinite, simd_length(point) < 1e10 else { throw RobotRigError.invalid("Invalid model coordinates") }
                lower = simd_min(lower, point)
                upper = simd_max(upper, point)
            }
        }
        let tolerance = max(simd_length(upper - lower) * 1e-6, 1e-8)
        self.tolerance = tolerance
        self.triangles = triangles
        var vertexIDs: [VertexKey: Int] = [:]
        var edges: [Edge: [Int]] = [:]
        for (index, triangle) in triangles.enumerated() {
            let ids = [triangle.first, triangle.second, triangle.third].map { point -> Int in
                let scaled = (point - lower) / tolerance
                let key = VertexKey(components: SIMD3(Int64(scaled.x.rounded()), Int64(scaled.y.rounded()), Int64(scaled.z.rounded())))
                if let existing = vertexIDs[key] { return existing }
                let next = vertexIDs.count
                vertexIDs[key] = next
                return next
            }
            for offset in 0..<3 {
                let start = ids[offset]
                let end = ids[(offset + 1) % 3]
                if start != end { edges[Edge(lower: min(start, end), upper: max(start, end)), default: []].append(index) }
            }
        }
        var neighbors = Array(repeating: [Int](), count: triangles.count)
        for faces in edges.values where faces.count == 2 && faces[0] != faces[1] {
            neighbors[faces[0]].append(faces[1])
            neighbors[faces[1]].append(faces[0])
        }
        self.neighbors = neighbors
    }

    func components() -> [[Int]] {
        var visited = Set<Int>()
        var result: [[Int]] = []
        for start in triangles.indices where !visited.contains(start) {
            var component = [start]
            visited.insert(start)
            var cursor = 0
            while cursor < component.count {
                for next in neighbors[component[cursor]] where visited.insert(next).inserted { component.append(next) }
                cursor += 1
            }
            result.append(component.sorted())
        }
        return result
    }

    func surface(at seed: Int, angularTolerance: Float = 1) throws -> RobotRigSurface {
        guard triangles.indices.contains(seed), angularTolerance.isFinite, (0.01...5).contains(angularTolerance) else {
            throw RobotRigError.invalid("Invalid face selection")
        }
        let base = triangles[seed]
        guard base.area > tolerance * tolerance else { throw RobotRigError.invalid("Degenerate face") }
        let normal = simd_normalize(base.cross)
        let threshold = cos(angularTolerance * .pi / 180)
        var accepted: Set<Int> = [seed]
        var checked: Set<Int> = [seed]
        var pending = [seed]
        var cursor = 0
        while cursor < pending.count {
            for next in neighbors[pending[cursor]] where checked.insert(next).inserted {
                let triangle = triangles[next]
                guard triangle.area > tolerance * tolerance,
                      simd_dot(normal, simd_normalize(triangle.cross)) >= threshold,
                      [triangle.first, triangle.second, triangle.third].allSatisfy({ abs(simd_dot($0 - base.first, normal)) <= tolerance * 4 }) else { continue }
                accepted.insert(next)
                pending.append(next)
            }
            cursor += 1
        }
        var total: Double = 0
        var weighted = SIMD3<Double>.zero
        for index in accepted {
            let triangle = triangles[index]
            let area = Double(triangle.area)
            weighted += SIMD3<Double>(triangle.center) * area
            total += area
        }
        guard total > 0 else { throw RobotRigError.invalid("Empty surface") }
        return RobotRigSurface(triangles: accepted, axis: RobotRigAxis(origin: SIMD3<Float>(weighted / total), direction: normal))
    }
}

/// Where a joint's direction arrow floats: `height` along the signed axis from its origin, `offset` out from the axis.
/// Rotary arrows sweep around local +Y (the signed axis) by the right-hand rule; linear arrows run along it from `height`.
struct RobotRigArrowPlacement: Equatable {
    var height: Float
    var offset: Float
    var linear: Bool
    var tube: Float
    var head: Float
    var headLength: Float
    var length: Float

    static let sweep: Float = 1.5 * .pi

    static func orientation(_ direction: SIMD3<Float>) -> simd_quatf { simd_quatf(from: SIMD3(0, 1, 0), to: direction) }

    func samples(origin: SIMD3<Float>, direction: SIMD3<Float>) -> [SIMD3<Float>] {
        let rotation = Self.orientation(direction)
        let base = origin + direction * height
        if linear { return (0...8).map { base + rotation.act(SIMD3(offset, length * Float($0) / 8, 0)) } }
        return (0...24).map { index in
            let angle = Self.sweep * Float(index) / 24
            return base + rotation.act(SIMD3(offset * cos(angle), 0, -offset * sin(angle)))
        }
    }

    /// Searches a conservative axisymmetric occupancy grid (distance along vs. away from the axis) for the
    /// nearest slot clear of geometry and obstacle points, preferring the positive side of the axis.
    static func place<S: Sequence>(origin: SIMD3<Float>, direction: SIMD3<Float>, linear: Bool, scale: Float,
                                   triangles: S, obstacles: [SIMD3<Float>] = []) -> Self where S.Element == RobotRigTriangle {
        let cell = scale * 0.01
        let tube = scale * 0.008, head = scale * 0.03, headLength = scale * 0.08, length = scale * 0.2
        let margin = scale * 0.015
        let extent = head + margin
        let span = scale * 0.6, reach = scale * 0.4
        let minimum = scale * 0.06
        let rows = Int((2 * span / cell).rounded()) + 1
        let columns = Int((reach / cell).rounded()) + 1
        let rotation = orientation(direction)
        let u = rotation.act(SIMD3(1, 0, 0)), w = rotation.act(SIMD3(0, 0, 1))
        func lower(_ value: Float, _ start: Float, _ count: Int) -> Int { Int(min(max(((value - start) / cell).rounded(.down), -1), Float(count))) }
        func upper(_ value: Float, _ start: Float, _ count: Int) -> Int { Int(min(max(((value - start) / cell).rounded(.up), -1), Float(count))) }
        var occupied = [Bool](repeating: false, count: rows * columns)
        func mark(_ h0: Float, _ h1: Float, _ r0: Float, _ r1: Float) {
            let i0 = max(0, lower(h0, -span, rows)), i1 = min(rows - 1, upper(h1, -span, rows))
            let j0 = max(0, lower(r0, 0, columns)), j1 = min(columns - 1, upper(r1, 0, columns))
            guard i0 <= i1, j0 <= j1 else { return }
            for i in i0...i1 { for j in j0...j1 { occupied[i * columns + j] = true } }
        }
        func local(_ point: SIMD3<Float>) -> SIMD3<Float> {
            let offset = point - origin
            return SIMD3(simd_dot(offset, direction), simd_dot(offset, u), simd_dot(offset, w))
        }
        for triangle in triangles {
            let a = local(triangle.first), b = local(triangle.second), c = local(triangle.third)
            let h0 = min(a.x, b.x, c.x), h1 = max(a.x, b.x, c.x)
            guard h1 >= -span, h0 <= span else { continue }
            let pa = SIMD2(a.y, a.z), pb = SIMD2(b.y, b.z), pc = SIMD2(c.y, c.z)
            let r0 = distanceToOrigin(pa, pb, pc)
            guard r0 <= reach else { continue }
            mark(h0, h1, r0, max(simd_length(pa), simd_length(pb), simd_length(pc)))
        }
        for point in obstacles {
            let p = local(point)
            let r = simd_length(SIMD2(p.y, p.z))
            mark(p.x - head, p.x + head, r - head, r + head)
        }
        let stride = columns + 1
        var sums = [Int](repeating: 0, count: (rows + 1) * stride)
        for i in 0..<rows {
            for j in 0..<columns {
                sums[(i + 1) * stride + j + 1] = (occupied[i * columns + j] ? 1 : 0) + sums[i * stride + j + 1] + sums[(i + 1) * stride + j] - sums[i * stride + j]
            }
        }
        func free(_ h0: Float, _ h1: Float, _ r0: Float, _ r1: Float) -> Bool {
            let i0 = max(0, lower(h0, -span, rows)), i1 = min(rows - 1, upper(h1, -span, rows))
            let j0 = max(0, lower(r0, 0, columns)), j1 = min(columns - 1, upper(r1, 0, columns))
            guard i0 <= i1, j0 <= j1 else { return true }
            return sums[(i1 + 1) * stride + j1 + 1] - sums[i0 * stride + j1 + 1] - sums[(i1 + 1) * stride + j0] + sums[i0 * stride + j0] == 0
        }
        func make(_ height: Float, _ offset: Float) -> Self {
            Self(height: height, offset: offset, linear: linear, tube: tube, head: head, headLength: headLength, length: length)
        }
        let ring = Array(Swift.stride(from: minimum, through: scale * 0.25, by: cell))
        var best: (score: Float, placement: Self)?
        for offset in linear ? [0] + ring : ring {
            for i in 0..<rows {
                let h = -span + Float(i) * cell
                let (h0, h1) = linear ? (h - margin, h + length + margin) : (h - extent, h + extent)
                guard h0 >= -span, h1 <= span else { continue }
                let center = linear ? h + length / 2 : h
                let score = (center < 0 ? 1.5 : 1) * abs(center) + offset - (linear ? 0 : minimum)
                // Extra outward clearance keeps arrows from hiding inside hollow meshes like tubes and housings.
                guard score < best?.score ?? .infinity, free(h0, h1, max(0, offset - extent), offset + extent + scale * 0.1) else { continue }
                best = (score, make(h, offset))
            }
        }
        return best?.placement ?? make(span + extent, linear ? 0 : minimum)
    }

    private static func distanceToOrigin(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Float {
        func cross(_ p: SIMD2<Float>, _ q: SIMD2<Float>) -> Float { p.x * q.y - p.y * q.x }
        let d1 = cross(b - a, -a), d2 = cross(c - b, -b), d3 = cross(a - c, -c)
        if !((d1 < 0 || d2 < 0 || d3 < 0) && (d1 > 0 || d2 > 0 || d3 > 0)) { return 0 }
        func segment(_ p: SIMD2<Float>, _ q: SIMD2<Float>) -> Float {
            let edge = q - p, squared = simd_length_squared(edge)
            let t = squared > 0 ? simd_clamp(-simd_dot(p, edge) / squared, 0, 1) : 0
            return simd_length(p + edge * t)
        }
        return min(segment(a, b), segment(b, c), segment(c, a))
    }
}