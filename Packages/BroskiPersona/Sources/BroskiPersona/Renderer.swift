import Metal
import MetalKit
import ModelIO
import QuartzCore
import simd

/// Must match `PersonaUniforms` in Shaders.metal.
struct PersonaUniforms {
    var viewProjection = matrix_identity_float4x4
    var model = matrix_identity_float4x4
    var eyes = SIMD4<Float>.zero
    var look = SIMD4<Float>.zero
    var gaze = SIMD4<Float>.zero
    var body = SIMD4<Float>.zero
    var canvas = SIMD4<Float>.zero
    var mouth = SIMD4<Float>.zero
    var shoulders = SIMD4<Float>.zero
    var framing = SIMD4<Float>.zero
    var neck = SIMD4<Float>.zero
    var neckShift = SIMD4<Float>.zero
}

/// The renderer and gesture handlers sample the same transition, including a change of
/// direction while the camera is moving.
@MainActor
final class PersonaFraming {
    private var start = 0.0
    private var target = 0.0
    private var began = 0.0
    private var duration = 0.0

    var progress: Double {
        guard duration > 0 else { return target }
        let t = min(max((CACurrentMediaTime() - began) / duration, 0), 1)
        return start + (target - start) * t * t * (3 - 2 * t)
    }

    func setFullBody(_ fullBody: Bool, animated: Bool) {
        let next = fullBody ? 1.0 : 0.0
        guard target != next || !animated else { return }
        start = progress
        target = next
        began = CACurrentMediaTime()
        duration = animated ? 0.54 * abs(target - start) : 0
    }
}

/// Where the persona sits inside a canvas. Shared by the renderer (pixels) and the view (points)
/// so pointer input lines up with what's drawn.
struct PersonaLayout {
    /// The persona "block": a square of side `unit`, centred at `center`.
    let center: SIMD2<Double>
    let unit: Double
    /// Head centre in block units (y down).
    static let headY = -0.19
    static let headHeight = 0.42
    /// The head is drawn 6% larger than Head.usdz against the body: a slightly heroic, friendly
    /// head-to-shoulder ratio (shoulders about 2 head heights wide).
    static let headProportion = 1.06
    /// Crown to chin in model units, as drawn.
    static let headModelHeight = 1.16 * headProportion

    /// `morph` runs from Adam (0) to Eve (1); full-body framing follows the figure's height.
    init(size: CGSize, verticalBias: Double = 0, framing: Double = 0, figureInsets: SIMD2<Double> = .zero,
         morph: Double = 0) {
        let w = Double(size.width), h = Double(size.height)
        let portraitUnit = max(1, min(h * 0.68, w * 1.15))
        // Reserve room for the mobile chrome and turns.
        let top = max(0.10 * h, figureInsets.x)
        let bottom = max(0.10 * h, figureInsets.y)
        let availableHeight = max(1, h - top - bottom)
        // A little headroom also accommodates the perspective projection of the toes.
        let pixelsPerUnit = max(0.1, min(availableHeight / PersonaFigure.span(morph: morph), w * 0.86 / 4.4))
        let figureUnit = pixelsPerUnit * Self.headModelHeight / Self.headHeight
        unit = portraitUnit + (figureUnit - portraitUnit) * framing
        let portraitCenter = h * (0.5 + verticalBias)
        let figureHead = top + availableHeight * 0.5 - PersonaFigure.center(morph: morph) * pixelsPerUnit
        let figureCenter = figureHead - Self.headY * figureUnit
        center = SIMD2(w / 2, portraitCenter + (figureCenter - portraitCenter) * framing)
    }

    var headCenter: SIMD2<Double> { center + SIMD2(0, Self.headY * unit) }

    /// A point in the canvas mapped to -1…1 look space around the head (+y up).
    func lookTarget(for point: CGPoint) -> SIMD2<Double> {
        let d = SIMD2(Double(point.x), Double(point.y)) - headCenter
        return SIMD2(d.x / (0.55 * unit), -d.y / (0.55 * unit))
    }

    func isOnHead(_ point: CGPoint, headSize: Double) -> Bool {
        let d = SIMD2(Double(point.x), Double(point.y)) - headCenter
        let r = SIMD2(0.17, Self.headHeight * 0.55) * unit * headSize
        return simd_length_squared(d / r) <= 1
    }
}

@MainActor
final class PersonaRenderer: NSObject, MTKViewDelegate {
    let engine: PersonaEngine
    let framing: PersonaFraming
    var darkTarget: Double = 0
    var verticalBias: Double = 0
    var figureInsets = SIMD2<Double>.zero

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let headPipeline: MTLRenderPipelineState
    private let headDepth: MTLDepthStencilState
    private let headMesh: MTKMesh
    private let adamMesh: MTKMesh
    private let eveMesh: MTKMesh
    /// Eve's vertices line up with Adam's, so the two can be blended on the GPU.
    private let canMorph: Bool
    /// The figure to show. Changing it morphs from the current shape (interruptible).
    var figure = PersonaFigure.adam
    var reduceMotion = false
    private let morph = Spring(0)
    private let figurePipeline: MTLRenderPipelineState
    private var dark = Spring(0)
    private var lastTime = CACurrentMediaTime()

    static let sampleCount = 4

    init?(view: MTKView, engine: PersonaEngine, framing: PersonaFraming) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeDefaultLibrary(bundle: .module)
        else { return nil }
        self.device = device
        self.queue = queue
        self.engine = engine
        self.framing = framing

        // Load the head from USDZ, re-laid out as interleaved position + normal.
        let mdlDescriptor = MDLVertexDescriptor()
        mdlDescriptor.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
        mdlDescriptor.attributes[1] = MDLVertexAttribute(name: MDLVertexAttributeNormal, format: .float3, offset: 12, bufferIndex: 0)
        mdlDescriptor.layouts[0] = MDLVertexBufferLayout(stride: 24)
        func loadMesh(_ name: String) -> MTKMesh? {
            guard let url = Bundle.module.url(forResource: name, withExtension: "usdz") else { return nil }
            let asset = MDLAsset(url: url, vertexDescriptor: mdlDescriptor, bufferAllocator: MTKMeshBufferAllocator(device: device))
            guard let model = asset.childObjects(of: MDLMesh.self).first as? MDLMesh else { return nil }
            return try? MTKMesh(mesh: model, device: device)
        }
        guard let headMesh = loadMesh("Head"),
              let adamMesh = loadMesh(PersonaFigure.adam.resource),
              let eveMesh = loadMesh(PersonaFigure.eve.resource),
              let vertexDescriptor = MTKMetalVertexDescriptorFromModelIO(mdlDescriptor)
        else { return nil }
        self.headMesh = headMesh
        self.adamMesh = adamMesh
        self.eveMesh = eveMesh
        canMorph = adamMesh.vertexCount == eveMesh.vertexCount
            && adamMesh.submeshes.map(\.indexCount) == eveMesh.submeshes.map(\.indexCount)
        // Figure input: Adam's position + normal in buffer 0, Eve's in buffer 2 (1 is uniforms).
        let figureDescriptor = MTLVertexDescriptor()
        for (attribute, buffer) in [(0, 0), (2, 2)] {
            figureDescriptor.attributes[attribute].format = .float3
            figureDescriptor.attributes[attribute].bufferIndex = buffer
            figureDescriptor.attributes[attribute + 1].format = .float3
            figureDescriptor.attributes[attribute + 1].offset = 12
            figureDescriptor.attributes[attribute + 1].bufferIndex = buffer
            figureDescriptor.layouts[buffer].stride = 24
        }

        func pipeline(_ vertex: String, _ fragment: String, _ vd: MTLVertexDescriptor?) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.vertexDescriptor = vd
            d.rasterSampleCount = Self.sampleCount
            d.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            let c = d.colorAttachments[0]!
            c.pixelFormat = view.colorPixelFormat
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let head = pipeline("headVertex", "headFragment", vertexDescriptor),
              let figure = pipeline("figureVertex", "figureFragment", figureDescriptor)
        else { return nil }
        headPipeline = head
        figurePipeline = figure

        let hd = MTLDepthStencilDescriptor()
        hd.depthCompareFunction = .less
        hd.isDepthWriteEnabled = true
        headDepth = device.makeDepthStencilState(descriptor: hd)!
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    /// Jump straight to the current figure (first appearance).
    func settleFigure() {
        morph.value = figure.morph
        morph.velocity = 0
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = now - lastTime
        lastTime = now
        engine.step(dt)
        let darkness = dark.step(darkTarget, min(dt, 0.05), 9)

        let bg = 1 - darkness
        view.clearColor = MTLClearColor(red: bg, green: bg, blue: bg, alpha: 1)

        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return }

        let zoom = framing.progress
        let target = figure.morph
        if reduceMotion || !canMorph {
            morph.value = target
            morph.velocity = 0
        } else {
            _ = morph.step(target, min(dt, 0.05), 6.5)   // about 0.8 s, eased, interruptible
        }
        let blend = min(max(morph.value, 0), 1)
        let portraitDistance = Float(max(engine.tuning.perspective, 300) / 500)
        var camera = SIMD3<Float>(0, -Float(PersonaFigure.center(morph: blend) * zoom), portraitDistance + 18 * Float(zoom))
        var uniforms = makeUniforms(size: view.drawableSize, displayScale: view.drawableSize.height / max(1, view.bounds.height),
                                    darkness: darkness, zoom: zoom, morph: blend, camera: camera)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PersonaUniforms>.stride, index: 0)

        encoder.setDepthStencilState(headDepth)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.back)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PersonaUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&camera, length: MemoryLayout<SIMD3<Float>>.stride, index: 1)
        // One figure in both framings: portrait is the same mesh with the camera in close.
        encoder.setRenderPipelineState(figurePipeline)
        // Without matching topology (a stale asset), show the target figure without morphing.
        let base = canMorph || figure == .adam ? adamMesh : eveMesh
        let shape = canMorph ? eveMesh : base
        encoder.setVertexBuffer(shape.vertexBuffers[0].buffer, offset: shape.vertexBuffers[0].offset, index: 2)
        drawMesh(base, encoder: encoder)
        encoder.setRenderPipelineState(headPipeline)
        drawMesh(headMesh, encoder: encoder)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    private func drawMesh(_ mesh: MTKMesh, encoder: MTLRenderCommandEncoder) {
        for (i, buffer) in mesh.vertexBuffers.enumerated() {
            encoder.setVertexBuffer(buffer.buffer, offset: buffer.offset, index: i)
        }
        for sub in mesh.submeshes {
            encoder.drawIndexedPrimitives(type: sub.primitiveType, indexCount: sub.indexCount,
                                          indexType: sub.indexType, indexBuffer: sub.indexBuffer.buffer,
                                          indexBufferOffset: sub.indexBuffer.offset)
        }
    }

    private func makeUniforms(size: CGSize, displayScale: Double, darkness: Double, zoom: Double, morph: Double,
                              camera: SIMD3<Float>) -> PersonaUniforms {
        let pose = engine.pose
        let tuning = engine.tuning
        let layout = PersonaLayout(size: size, verticalBias: verticalBias, framing: zoom, figureInsets: figureInsets * displayScale,
                                   morph: morph)
        let w = Double(size.width), h = Double(max(size.height, 1))

        // Camera: the head always projects to the same size; "perspective" only changes distortion.
        let distance = camera.z
        let headPx = PersonaLayout.headHeight * layout.unit * (tuning.headSize + (1 - tuning.headSize) * zoom)
        let visible = Float(PersonaLayout.headModelHeight * h / headPx)
        let fov = 2 * atan(visible / 2 / distance)
        let projection = perspective(fovY: fov, aspect: Float(w / h), near: 0.1, far: 50)
        let view = translation(0, -camera.y, -distance)
        let head = layout.headCenter
        let ndc = SIMD2<Float>(Float(2 * head.x / w - 1), Float(1 - 2 * head.y / h))
        let viewProjection = translation(ndc.x, ndc.y + 2 * camera.y / visible, 0) * projection * view

        // Head pose: the neck bends as an arc from its base to the skull, and the head rides its top.
        // Bending the whole column (rather than pivoting the head inside it) keeps a tilt from shearing the neck.
        let quat = simd_quatf(angle: Float(pose.yaw), axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: Float(-pose.pitch), axis: SIMD3(1, 0, 0))
            * simd_quatf(angle: Float(pose.roll), axis: SIMD3(0, 0, 1))
        let angle = quat.angle
        let axis = angle > 1e-5 ? quat.axis : SIMD3<Float>(0, 1, 0)
        let top = SIMD3<Float>(0, NeckArc.top, NeckArc.z)
        let rotation = simd_float4x4(quat)
        let headScale = Float(1 + (tuning.headSize - 1) * zoom)
        let scale = simd_float4x4(diagonal: SIMD4(headScale, headScale, headScale, 1))
        // Grow the head about where the neck enters the skull, so the join stays put.
        let anchor = SIMD3<Float>(0, -0.45, -0.08)
        let proportion = Float(PersonaLayout.headProportion)
        let grow = translation(anchor.x, anchor.y, anchor.z)
            * simd_float4x4(diagonal: SIMD4(proportion, proportion, proportion, 1))
            * translation(-anchor.x, -anchor.y, -anchor.z)
        let shift = SIMD3<Float>(Float(pose.bodyShift) * 1.5, Float(pose.lift), Float(pose.lean))
        let crown = top + NeckArc.offset(axis: axis, angle: angle, s: 1) + shift
        let model = translation(crown.x, crown.y, crown.z) * rotation * scale * translation(-top.x, -top.y, -top.z)
            * grow

        var u = PersonaUniforms()
        u.viewProjection = viewProjection
        u.framing.x = Float(zoom)
        u.framing.y = Float(canMorph ? morph : 0)
        u.model = model
        u.neck = SIMD4(axis, angle)
        u.neckShift = SIMD4(0, shift.y, shift.z, 0)
        u.eyes = SIMD4(Float(pose.blinkL), Float(pose.blinkR), Float(pose.smile), Float(pose.glow))
        u.look = SIMD4(Float(pose.glowWidth), Float(tuning.shading), Float(darkness), Float(pose.eyeScale))
        u.gaze = SIMD4(Float(pose.eye.x), Float(pose.eye.y), Float(pose.time), Float(pose.squint))
        u.body = SIMD4(0, Float(pose.bodyShift), Float(pose.breath), 0)
        u.shoulders = SIMD4(Float(pose.shoulderL), Float(pose.shoulderR), Float(pose.shoulderWidth), 0)
        u.mouth = SIMD4(Float(pose.mouthOpen), Float(pose.mouthWide), Float(pose.mouthRound), Float(pose.smile))
        u.canvas = SIMD4(Float(layout.center.x), Float(layout.center.y), Float(layout.unit), Float(1 / layout.unit))
        return u
    }
}

// MARK: - Matrices

private func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let ys = 1 / tan(fovY / 2)
    let xs = ys / aspect
    let zs = far / (near - far)
    return simd_float4x4(columns: (
        SIMD4(xs, 0, 0, 0),
        SIMD4(0, ys, 0, 0),
        SIMD4(0, 0, zs, -1),
        SIMD4(0, 0, zs * near, 0)
    ))
}

private func translation(_ x: Float, _ y: Float, _ z: Float) -> simd_float4x4 {
    var m = matrix_identity_float4x4
    m.columns.3 = SIMD4(x, y, z, 1)
    return m
}

private func rotationX(_ a: Float) -> simd_float4x4 {
    simd_float4x4(simd_quatf(angle: a, axis: SIMD3(1, 0, 0)))
}

private func rotationY(_ a: Float) -> simd_float4x4 {
    simd_float4x4(simd_quatf(angle: a, axis: SIMD3(0, 1, 0)))
}

private func rotationZ(_ a: Float) -> simd_float4x4 {
    simd_float4x4(simd_quatf(angle: a, axis: SIMD3(0, 0, 1)))
}

/// The neck's bend, shared with `figureVertex`: a column from `base` to `top` whose rotation
/// grows linearly along its length, so its spine follows an arc. `top` sits at chin height: the
/// skull below a higher pivot would swing against the neck's lean.
enum NeckArc {
    static let base: Float = -1.20
    static let top: Float = -0.66
    static let z: Float = -0.06

    /// How far the spine point at `s` (0 at the base, 1 at the top) moves from the straight column.
    static func offset(axis a: SIMD3<Float>, angle: Float, s: Float) -> SIMD3<Float> {
        guard angle > 1e-4 else { return .zero }
        let up = SIMD3<Float>(0, 1, 0)
        let sx = sin(angle * s) / angle, cx = (1 - cos(angle * s)) / angle
        let along = up * sx + simd_cross(a, up) * cx + a * simd_dot(a, up) * (s - sx)
        return (top - base) * (along - up * s)
    }
}
