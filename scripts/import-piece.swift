// Imports a Cody chess avatar (GLB) into Broski's setup.
//
//   swift scripts/import-piece.swift <piece.glb> <out.usda> [cap] [split]
//
// `cap` closes the head's underside with a disc (the rook's crown is an open ring, which shows
// when it tilts or hops). `split` (a body height) moves the body above it into the head mesh.
//
// Every Cody avatar has the same rig: `Body0` (a lathe body standing on y = 0), a `Head` node with
// one or more `HeadMesh*` children, and a `Gaze` node holding two pill-shaped eyes. Broski draws
// the body as a 2D silhouette and the eyes as glowing SDFs, so only the head becomes a mesh:
//
// - the head meshes, merged in Head-local space, are written to <out.usda> (pack it with usdzip);
// - the body's lathe profile, the head offset and the eye anchors are printed as a Swift literal
//   for `PersonaCharacter` in Packages/BroskiPersona.
import Foundation
import simd

let args = CommandLine.arguments.dropFirst()
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: import-piece.swift <piece.glb> <out.usda> [cap] [split]\n".data(using: .utf8)!)
    exit(1)
}
let glbPath = args[args.startIndex], outPath = args[args.startIndex + 1]
let options = args.dropFirst(2)
let cap = options.contains("cap")
let split = options.compactMap(Float.init).first
let name = URL(fileURLWithPath: glbPath).deletingPathExtension().lastPathComponent

// MARK: - GLB

let data = try Data(contentsOf: URL(fileURLWithPath: glbPath))
func u32(_ at: Int) -> Int { Int(data.subdata(in: at..<at + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }) }
let jsonLength = u32(12)
let json = try JSONSerialization.jsonObject(with: data.subdata(in: 20..<20 + jsonLength)) as! [String: Any]
let binStart = 20 + jsonLength + 8

let nodes = json["nodes"] as! [[String: Any]]
let meshes = json["meshes"] as! [[String: Any]]
let accessors = json["accessors"] as! [[String: Any]]
let views = json["bufferViews"] as! [[String: Any]]

func floats(_ index: Int) -> [[Float]] {
    let a = accessors[index], v = views[a["bufferView"] as! Int]
    precondition(a["componentType"] as! Int == 5126, "expected float accessor")
    let n = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4][a["type"] as! String]!
    let stride = v["byteStride"] as? Int ?? 4 * n
    let base = binStart + (v["byteOffset"] as? Int ?? 0) + (a["byteOffset"] as? Int ?? 0)
    return (0..<(a["count"] as! Int)).map { i in
        (0..<n).map { c in
            data.subdata(in: base + i * stride + 4 * c..<base + i * stride + 4 * c + 4)
                .withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
        }
    }
}

func ints(_ index: Int) -> [Int] {
    let a = accessors[index], v = views[a["bufferView"] as! Int]
    let size = a["componentType"] as! Int == 5125 ? 4 : 2
    let base = binStart + (v["byteOffset"] as? Int ?? 0) + (a["byteOffset"] as? Int ?? 0)
    return (0..<(a["count"] as! Int)).map { i in
        let o = base + i * size
        return size == 4 ? u32(o) : Int(data.subdata(in: o..<o + 2).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) })
    }
}

func localMatrix(_ node: [String: Any]) -> simd_float4x4 {
    if let m = node["matrix"] as? [Double] {
        let f = m.map(Float.init)
        return simd_float4x4(columns: (SIMD4(f[0], f[1], f[2], f[3]), SIMD4(f[4], f[5], f[6], f[7]),
                                       SIMD4(f[8], f[9], f[10], f[11]), SIMD4(f[12], f[13], f[14], f[15])))
    }
    var m = matrix_identity_float4x4
    if let s = node["scale"] as? [Double] { m = simd_float4x4(diagonal: SIMD4(Float(s[0]), Float(s[1]), Float(s[2]), 1)) }
    if let r = node["rotation"] as? [Double] {
        m = simd_float4x4(simd_quatf(ix: Float(r[0]), iy: Float(r[1]), iz: Float(r[2]), r: Float(r[3]))) * m
    }
    if let t = node["translation"] as? [Double] {
        var tm = matrix_identity_float4x4
        tm.columns.3 = SIMD4(Float(t[0]), Float(t[1]), Float(t[2]), 1)
        m = tm * m
    }
    return m
}

func index(named prefix: String) -> Int? { nodes.firstIndex { ($0["name"] as? String)?.hasPrefix(prefix) == true } }

/// Visits `root`'s descendants with their transform relative to `root`.
func walk(_ root: Int, _ visit: (Int, simd_float4x4) -> Void) {
    func go(_ i: Int, _ m: simd_float4x4) {
        visit(i, m)
        for c in nodes[i]["children"] as? [Int] ?? [] { go(c, m * localMatrix(nodes[c])) }
    }
    for c in nodes[root]["children"] as? [Int] ?? [] { go(c, localMatrix(nodes[c])) }
}

// MARK: - Head mesh (Head-local space)

let headNode = index(named: "Head")!
let rootNode = (json["scenes"] as! [[String: Any]])[0]["nodes"] as! [Int]
var points: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [Int] = []
var eyes: [(center: SIMD3<Float>, normal: SIMD3<Float>, half: SIMD2<Float>)] = []

// Eyes may hang off the head (most pieces) or off the root (the rook): find them in scene space,
// then express them relative to the head.
var global: [Int: simd_float4x4] = [:]
func globals(_ i: Int, _ parent: simd_float4x4) {
    global[i] = parent * localMatrix(nodes[i])
    for c in nodes[i]["children"] as? [Int] ?? [] { globals(c, global[i]!) }
}
for r in rootNode { globals(r, matrix_identity_float4x4) }
let toHead = global[headNode]!.inverse
for (i, node) in nodes.enumerated() where (node["name"] as? String)?.hasPrefix("Eye") == true {
    let m = toHead * global[i]!
    let a = accessors[((meshes[node["mesh"] as! Int]["primitives"] as! [[String: Any]])[0]["attributes"] as! [String: Int])["POSITION"]!]
    let lo = (a["min"] as! [Double]).map(Float.init), hi = (a["max"] as! [Double]).map(Float.init)
    let c = m * SIMD4(0, 0, 0, 1), n = m * SIMD4(0, 0, 1, 0)
    var normal = simd_normalize(SIMD3(n.x, n.y, n.z))
    // Eyes on the far side of the head (the knight's) still carry the near eye's +z frame.
    if simd_dot(normal, SIMD3(c.x, 0, c.z)) < 0 { normal = -normal }
    eyes.append((SIMD3(c.x, c.y, c.z), normal, SIMD2(hi[0] - lo[0], hi[1] - lo[1]) / 2))
}

walk(headNode) { i, m in
    let nodeName = nodes[i]["name"] as? String ?? ""
    guard let meshIndex = nodes[i]["mesh"] as? Int, nodeName.hasPrefix("HeadMesh") else { return }
    let prim = (meshes[meshIndex]["primitives"] as! [[String: Any]])[0]
    let attrs = prim["attributes"] as! [String: Int]
    let pos = floats(attrs["POSITION"]!)
    let nor = floats(attrs["NORMAL"]!)
    let normalMatrix = simd_float3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                                     SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                                     SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)).inverse.transpose
    // Some meshes are non-indexed triangle soups: weld identical vertices as they're added.
    let local = (prim["indices"] as? Int).map(ints) ?? Array(0..<pos.count)
    var weld: [String: Int] = [:]
    var remap = [Int](repeating: -1, count: pos.count)
    for (v, (p, n)) in zip(pos, nor).enumerated() {
        let w = m * SIMD4(p[0], p[1], p[2], 1)
        let nn = simd_normalize(normalMatrix * SIMD3(n[0], n[1], n[2]))
        let key = String(format: "%.5f %.5f %.5f %.3f %.3f %.3f", w.x, w.y, w.z, nn.x, nn.y, nn.z)
        if let existing = weld[key] { remap[v] = existing; continue }
        remap[v] = points.count
        weld[key] = points.count
        points.append(SIMD3(w.x, w.y, w.z))
        normals.append(nn)
    }
    indices += local.map { remap[$0] }
}

// MARK: - Body profile (lathe radius by height, simplified)

let bodyNode = index(named: "Body0")!
let bodyAttrs = ((meshes[nodes[bodyNode]["mesh"] as! Int]["primitives"] as! [[String: Any]])[0]["attributes"]) as! [String: Int]
// Sample every triangle edge at fixed heights, so the outer radius is found even between vertex rings.
var buckets: [Int: Float] = [:]
let step: Float = 0.005
let bodyPoints = floats(bodyAttrs["POSITION"]!).map { SIMD3($0[0], $0[1], $0[2]) }
let bodyIndices = ints(((meshes[nodes[bodyNode]["mesh"] as! Int]["primitives"] as! [[String: Any]])[0]["indices"]) as! Int)
func radius(_ p: SIMD3<Float>) -> Float { (p.x * p.x + p.z * p.z).squareRoot() }
for t in stride(from: 0, to: bodyIndices.count, by: 3) {
    for (i, j) in [(0, 1), (1, 2), (2, 0)] {
        var a = bodyPoints[bodyIndices[t + i]], b = bodyPoints[bodyIndices[t + j]]
        if a.y > b.y { swap(&a, &b) }
        let k0 = Int((a.y / step).rounded(.up)), k1 = Int((b.y / step).rounded(.down))
        guard k0 <= k1 else { continue }
        for k in k0...k1 {
            let s = b.y > a.y ? (Float(k) * step - a.y) / (b.y - a.y) : 0
            buckets[k] = max(buckets[k] ?? 0, radius(simd_mix(a, b, SIMD3(repeating: s))))
        }
    }
}
var raw = buckets.keys.sorted().map { SIMD2(Float($0) * step, buckets[$0]!) }
if let split {
    raw = raw.filter { $0.x <= split + 1e-4 }

    // Body triangles above the split join the head mesh, moved into Head-local space.
    let bodyNormals = floats(bodyAttrs["NORMAL"]!).map { SIMD3($0[0], $0[1], $0[2]) }
    let m = toHead * global[bodyNode]!
    var remap: [Int: Int] = [:]
    for t in stride(from: 0, to: bodyIndices.count, by: 3) {
        let tri = bodyIndices[t..<t + 3]
        guard tri.allSatisfy({ bodyPoints[$0].y >= split - 0.02 }) else { continue }
        for v in tri {
            if remap[v] == nil {
                let w = m * SIMD4(bodyPoints[v], 1), n = m * SIMD4(bodyNormals[v], 0)
                remap[v] = points.count
                points.append(SIMD3(w.x, w.y, w.z))
                normals.append(simd_normalize(SIMD3(n.x, n.y, n.z)))
            }
            indices.append(remap[v]!)
        }
    }
}

/// Ramer–Douglas–Peucker: drop points that sit within `epsilon` of the simplified outline.
func simplify(_ pts: [SIMD2<Float>], _ epsilon: Float) -> [SIMD2<Float>] {
    guard pts.count > 2 else { return pts }
    let a = pts.first!, b = pts.last!, ab = b - a
    var worst = 0, worstD: Float = 0
    for i in 1..<pts.count - 1 {
        let ap = pts[i] - a
        let d = abs(ab.x * ap.y - ab.y * ap.x) / max(simd_length(ab), 1e-6)
        if d > worstD { worstD = d; worst = i }
    }
    if worstD <= epsilon { return [a, b] }
    return simplify(Array(pts[...worst]), epsilon).dropLast() + simplify(Array(pts[worst...]), epsilon)
}
let profile = simplify(raw, 0.0025)
if cap {
    // A downward-facing disc across the head's base, just inside its outline.
    let lowest = points.map(\.y).min()!
    let rim = points.filter { $0.y < lowest + 0.02 }.map { ($0.x * $0.x + $0.z * $0.z).squareRoot() }.max()!
    let center = points.count
    points.append(SIMD3(0, lowest + 0.001, 0)); normals.append(SIMD3(0, -1, 0))
    let n = 96
    for i in 0..<n {
        let a = Float(i) / Float(n) * 2 * .pi
        points.append(SIMD3(sin(a) * rim * 0.995, lowest + 0.001, cos(a) * rim * 0.995)); normals.append(SIMD3(0, -1, 0))
    }
    for i in 0..<n {
        // Counter-clockwise seen from below.
        indices += [center, center + 1 + (i + 1) % n, center + 1 + i]
    }
}
let headOffset = global[headNode]!.columns.3
let lo = points.reduce(SIMD3<Float>(repeating: .infinity)) { simd_min($0, $1) }
let hi = points.reduce(SIMD3<Float>(repeating: -.infinity)) { simd_max($0, $1) }

// MARK: - Output

func f(_ v: Float) -> String { String(format: "%.5f", v) }
func list<T>(_ xs: [T], _ fmt: (T) -> String) -> String { "[" + xs.map(fmt).joined(separator: ", ") + "]" }
let prim = name.prefix(1).uppercased() + name.dropFirst()

let usda = """
#usda 1.0
(
    defaultPrim = "\(prim)"
    doc = "Cody \(name) head, imported from \(name).glb by scripts/import-piece.swift."
    metersPerUnit = 1
    upAxis = "Y"
)

def Xform "\(prim)" (
    kind = "component"
)
{
    def Mesh "Head"
    {
        uniform bool doubleSided = 0
        uniform token subdivisionScheme = "none"
        uniform token orientation = "rightHanded"
        float3[] extent = [(\(f(lo.x)), \(f(lo.y)), \(f(lo.z))), (\(f(hi.x)), \(f(hi.y)), \(f(hi.z)))]
        int[] faceVertexCounts = \(list(Array(repeating: 3, count: indices.count / 3)) { String($0) })
        int[] faceVertexIndices = \(list(indices) { String($0) })
        point3f[] points = \(list(points) { "(\(f($0.x)), \(f($0.y)), \(f($0.z)))" })
        normal3f[] normals = \(list(normals) { "(\(f($0.x)), \(f($0.y)), \(f($0.z)))" }) (
            interpolation = "vertex"
        )
    }
}

"""
try usda.write(toFile: outPath, atomically: true, encoding: .utf8)

func v3(_ v: SIMD3<Float>) -> String { "SIMD3(\(f(v.x)), \(f(v.y)), \(f(v.z)))" }
print("""
// \(name).glb: \(points.count) head vertices, \(indices.count / 3) triangles
// head extent (Head-local): \(f(lo.x)) \(f(lo.y)) \(f(lo.z))  …  \(f(hi.x)) \(f(hi.y)) \(f(hi.z))
headOffset: \(f(headOffset.y)),
eyes: [
\(eyes.map { "    PieceEye(center: \(v3($0.center)), normal: \(v3($0.normal)), half: SIMD2(\(f($0.half.x)), \(f($0.half.y))))," }.joined(separator: "\n"))
],
profile: [
\(profile.map { "    SIMD2(\(f($0.x)), \(f($0.y)))," }.joined(separator: "\n"))
]
""")
