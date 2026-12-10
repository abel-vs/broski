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
    var shade = SIMD4<Float>.zero
    var eyeA = SIMD4<Float>.zero
    var eyeB = SIMD4<Float>.zero
    var eyeNormalA = SIMD4<Float>.zero
    var eyeNormalB = SIMD4<Float>.zero
    var piece = SIMD4<Float>.zero
    var stem = SIMD4<Float>.zero
    var spine = SIMD4<Float>.zero
    var style = SIMD4<Float>.zero
    var palette0 = SIMD4<Float>.zero, palette1 = SIMD4<Float>.zero, palette2 = SIMD4<Float>.zero
    var palette3 = SIMD4<Float>.zero, palette4 = SIMD4<Float>.zero
    var flow = SIMD4<Float>.zero
    var glow = SIMD4<Float>.zero
    var glowDots = HeadGlow.Seven<SIMD4<Float>>(repeating: .zero)
    var glowColors = HeadGlow.Seven<SIMD4<Float>>(repeating: .zero)
}

/// Where the persona sits inside a canvas. Shared by the renderer (pixels) and the view (points)
/// so pointer input lines up with what's drawn.
struct PersonaLayout {
    /// The persona "block": a square of side `unit`, centred at `center`.
    let center: SIMD2<Double>
    let unit: Double
    let rig: CharacterRig

    init(size: CGSize, verticalBias: Double = 0, character: PersonaCharacter = .broski) {
        let w = Double(size.width), h = Double(size.height)
        unit = max(1, min(h * 0.68, w * 1.15))
        center = SIMD2(w / 2, h * (0.5 + verticalBias))
        rig = character.rig
    }

    /// The head origin on screen.
    var headCenter: SIMD2<Double> { center + SIMD2(0, rig.headY * unit) }

    /// A point in the canvas mapped to -1…1 look space around the head (+y up).
    func lookTarget(for point: CGPoint) -> SIMD2<Double> {
        let d = SIMD2(Double(point.x), Double(point.y)) - headCenter
        return SIMD2(d.x / (0.55 * unit), -d.y / (0.55 * unit))
    }

    func isOnHead(_ point: CGPoint) -> Bool {
        let d = SIMD2(Double(point.x), Double(point.y)) - headCenter
            + SIMD2(0, rig.hitCenterY * rig.scale * unit)
        let r = rig.hitRadius * unit
        return simd_length_squared(d / r) <= 1
    }
}

@MainActor
final class PersonaRenderer: NSObject, MTKViewDelegate {
    let engine: PersonaEngine
    var darkTarget: Double = 0
    var verticalBias: Double = 0

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let headPipeline: MTLRenderPipelineState
    private let outlinePipeline: MTLRenderPipelineState
    private let bodyPipeline: MTLRenderPipelineState
    private let bodyFrontPipeline: MTLRenderPipelineState
    private let headDepth: MTLDepthStencilState
    private let bodyDepth: MTLDepthStencilState
    private let bodyFrontDepth: MTLDepthStencilState
    private let vertexDescriptor: MDLVertexDescriptor
    private var meshes: [PersonaCharacter: MTKMesh] = [:]
    private var dark = Spring(0)
    private var lastTime = CACurrentMediaTime()

    static let sampleCount = 4

    init?(view: MTKView, engine: PersonaEngine) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeDefaultLibrary(bundle: .module)
        else { return nil }
        self.device = device
        self.queue = queue
        self.engine = engine

        // Heads load from USDZ, re-laid out as interleaved position + normal.
        let mdlDescriptor = MDLVertexDescriptor()
        mdlDescriptor.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
        mdlDescriptor.attributes[1] = MDLVertexAttribute(name: MDLVertexAttributeNormal, format: .float3, offset: 12, bufferIndex: 0)
        mdlDescriptor.layouts[0] = MDLVertexBufferLayout(stride: 24)
        guard let vertexDescriptor = MTKMetalVertexDescriptorFromModelIO(mdlDescriptor) else { return nil }
        self.vertexDescriptor = mdlDescriptor

        func pipeline(_ vertex: String, _ fragment: String, _ vd: MTLVertexDescriptor?) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.vertexDescriptor = vd
            d.rasterSampleCount = Self.sampleCount
            d.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            d.stencilAttachmentPixelFormat = view.depthStencilPixelFormat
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
              let outline = pipeline("outlineVertex", "outlineFragment", vertexDescriptor),
              let body = pipeline("bodyVertex", "bodyFragment", nil),
              let bodyFront = pipeline("bodyVertex", "bodyFrontFragment", nil)
        else { return nil }
        headPipeline = head
        outlinePipeline = outline
        bodyPipeline = body
        bodyFrontPipeline = bodyFront

        let hd = MTLDepthStencilDescriptor()
        hd.depthCompareFunction = .less
        hd.isDepthWriteEnabled = true
        // The head marks its pixels so the body's front pass only touches the head.
        let mark = MTLStencilDescriptor()
        mark.depthStencilPassOperation = .replace
        hd.frontFaceStencil = mark
        hd.backFaceStencil = mark
        headDepth = device.makeDepthStencilState(descriptor: hd)!
        let bd = MTLDepthStencilDescriptor()
        bd.depthCompareFunction = .always
        bd.isDepthWriteEnabled = false
        bodyDepth = device.makeDepthStencilState(descriptor: bd)!
        let fd = MTLDepthStencilDescriptor()
        fd.depthCompareFunction = .always
        fd.isDepthWriteEnabled = false
        let onHead = MTLStencilDescriptor()
        onHead.stencilCompareFunction = .equal
        fd.frontFaceStencil = onHead
        fd.backFaceStencil = onHead
        bodyFrontDepth = device.makeDepthStencilState(descriptor: fd)!
        super.init()
        guard mesh(for: .broski) != nil else { return nil }
    }

    /// The head mesh for a character, loaded on first use.
    private func mesh(for character: PersonaCharacter) -> MTKMesh? {
        if let mesh = meshes[character] { return mesh }
        guard let url = Bundle.module.url(forResource: character.rig.mesh, withExtension: "usdz") else { return nil }
        let asset = MDLAsset(url: url, vertexDescriptor: vertexDescriptor,
                             bufferAllocator: MTKMeshBufferAllocator(device: device))
        guard let mdlMesh = asset.childObjects(of: MDLMesh.self).first as? MDLMesh,
              let mesh = try? MTKMesh(mesh: mdlMesh, device: device)
        else { return nil }
        meshes[character] = mesh
        return mesh
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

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

        let character = mesh(for: engine.character) != nil ? engine.character : .broski
        guard let mesh = mesh(for: character) else { encoder.endEncoding(); return }
        var uniforms = makeUniforms(size: view.drawableSize, darkness: darkness, character: character)
        var camera = SIMD3<Float>(0, 0, cameraDistance)
        var profile = character.rig.profile.isEmpty ? [SIMD2<Float>.zero] : character.rig.profile

        encoder.setRenderPipelineState(bodyPipeline)
        encoder.setDepthStencilState(bodyDepth)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PersonaUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&profile, length: MemoryLayout<SIMD2<Float>>.stride * profile.count, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setDepthStencilState(headDepth)
        encoder.setStencilReferenceValue(1)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PersonaUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PersonaUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&camera, length: MemoryLayout<SIMD3<Float>>.stride, index: 1)
        for (i, buffer) in mesh.vertexBuffers.enumerated() {
            encoder.setVertexBuffer(buffer.buffer, offset: buffer.offset, index: i)
        }
        func drawHead() {
            for sub in mesh.submeshes {
                encoder.drawIndexedPrimitives(type: sub.primitiveType, indexCount: sub.indexCount,
                                              indexType: sub.indexType, indexBuffer: sub.indexBuffer.buffer,
                                              indexBufferOffset: sub.indexBuffer.offset)
            }
        }
        // Comic: the inked hull first (back faces of the inflated head), then the head inside it.
        if engine.comic {
            encoder.setRenderPipelineState(outlinePipeline)
            encoder.setCullMode(.front)
            drawHead()
        }
        encoder.setRenderPipelineState(headPipeline)
        encoder.setCullMode(.back)
        drawHead()

        // Pieces: the collar's front rim wraps over the bottom of the head.
        if !character.rig.profile.isEmpty {
            encoder.setRenderPipelineState(bodyFrontPipeline)
            encoder.setDepthStencilState(bodyFrontDepth)
            encoder.setCullMode(.none)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PersonaUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&profile, length: MemoryLayout<SIMD2<Float>>.stride * profile.count, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    private var cameraDistance: Float { Float(max(engine.tuning.perspective, 300) / 500) }

    private func makeUniforms(size: CGSize, darkness: Double, character: PersonaCharacter) -> PersonaUniforms {
        let pose = engine.pose
        let tuning = engine.tuning
        let layout = PersonaLayout(size: size, verticalBias: verticalBias, character: character)
        let rig = layout.rig
        let w = Double(size.width), h = Double(max(size.height, 1))

        // Camera: the head always projects to the same size; "perspective" only changes distortion.
        let distance = cameraDistance
        let visible = Float(h / (rig.scale * layout.unit * tuning.headSize))
        let fov = 2 * atan(visible / 2 / distance)
        let projection = perspective(fovY: fov, aspect: Float(w / h), near: 0.1, far: 50)
        let view = translation(0, 0, -distance)
        let head = layout.headCenter
        let ndc = SIMD2<Float>(Float(2 * head.x / w - 1), Float(1 - 2 * head.y / h))
        let viewProjection = translation(ndc.x, ndc.y, 0) * projection * view

        // Head pose: rotate about a pivot low in the skull so turns read as neck motion.
        let pivot = rig.pivot
        // Pieces stand on a central spine: the base is planted, the stem bends with constant
        // curvature, and the collar and head ride its tip. Looking down bows the spine forward
        // (`bend.x`, about x); looking sideways or tilting leans it over (`bend.y`, tip toward +x).
        // The head turns with the tip, then adds its own share of the gaze on top.
        let piece = !rig.neckFollowsTurn
        let stemLength = rig.stem.y - rig.stem.x
        let reach = stemLength / 2 + ((rig.profile.last?.x ?? 0) - rig.stem.y)   // tip travel per radian
        let bend = piece ? SIMD2(Float(pose.pitch) * 0.55, Float(0.25 * sin(pose.yaw) - 0.7 * pose.roll) * rig.lean) : .zero
        // The tip's frame comes first (lean in the screen plane, then the forward bow), and the head
        // turns within it: its base stays square to the top of the body however it looks around.
        // The bow tilts the head only as much as the piece nods (none for the rook, whose flat
        // crown would show its underside against the body's flat top).
        let tipFrame = rotationZ(-bend.y) * rotationX(-bend.x * rig.turn.y)
        let headTurn = rotationY(rig.restYaw + Float(pose.yaw) * rig.turn.x + Float(pose.spin))
        // The head's own turn, about its pivot (a ball's centre, a crown's seat).
        let rotation = piece
            ? headTurn * rotationX(-(Float(pose.pitch) - bend.x) * rig.turn.y) * rotationZ(Float(pose.roll) * 0.3 * rig.turn.z)
            : headTurn * rotationX(Float(-pose.pitch) * rig.turn.y) * rotationZ(Float(pose.roll) * rig.turn.z)
        // A piece's head and collar ride the top of its stem, which bends toward the gaze: sideways
        // when it looks sideways, a little shorter when it looks down, a little longer looking up.
        // The spine tip: sideways by the lean, and down as the piece bows forward (front-on, the
        // bow's move toward the camera would only swell the head against its flat body, so it's left out).
        let tip = SIMD2(bend.y * reach, Float(pose.pitch) * rig.sway.y)
        let carry = translation(tip.x, Float(pose.lift) + tip.y, Float(pose.lean))
        // A head jump lifts the head alone, off its neck.
        // The spine's lean and bow tip the head about the neck, where it meets the collar, so it stays
        // on the collar's axis (a ball spinning about its own centre would slide off a tilted collar).
        let seat = rig.neck
        let lean = piece ? translation(seat.x, seat.y, seat.z) * tipFrame * translation(-seat.x, -seat.y, -seat.z)
                         : matrix_identity_float4x4
        // Speech swells the head about where it sits (the seat for pieces, the neck pivot for Broski).
        let anchor = piece ? seat : pivot
        let swell = Float(pose.swell)
        let swellAbout = translation(anchor.x, anchor.y, anchor.z)
            * simd_float4x4(diagonal: SIMD4(swell, swell, swell, 1)) * translation(-anchor.x, -anchor.y, -anchor.z)
        let model = carry * lean * translation(0, Float(pose.hop), 0) * swellAbout
            * translation(pivot.x, pivot.y, pivot.z) * rotation * translation(-pivot.x, -pivot.y, -pivot.z)

        // Project the neck (Broski: an interior point above the jaw, so it stays tucked inside the
        // turning skull; pieces: the top of the collar) so the body follows the head.
        // A piece's head turns (and hops) on its own, so its neck follows the carry only.
        let neckModel = rig.neckFollowsTurn ? model : carry
        let neckClip = viewProjection * neckModel * SIMD4<Float>(rig.neck, 1)
        let neckPx = SIMD2<Double>(
            (Double(neckClip.x / neckClip.w) + 1) / 2 * w,
            (1 - Double(neckClip.y / neckClip.w)) / 2 * h
        )
        let neck = (neckPx - layout.center) / layout.unit

        var u = PersonaUniforms()
        u.viewProjection = viewProjection
        u.model = model
        u.eyes = SIMD4(Float(pose.blinkL), Float(pose.blinkR), Float(pose.smile), Float(pose.glow))
        u.look = SIMD4(Float(pose.glowWidth), Float(tuning.shading), Float(darkness), Float(pose.eyeScale))
        u.gaze = SIMD4(Float(pose.eye.x), Float(pose.eye.y), Float(pose.time), Float(pose.squint))
        u.body = SIMD4(Float(neck.x), Float(pose.bodyShift), Float(pose.breath), Float(neck.y))
        u.canvas = SIMD4(Float(layout.center.x), Float(layout.center.y), Float(layout.unit), Float(1 / layout.unit))
        u.shade = rig.shade
        if rig.eyes.count == 2 {
            let a = rig.eyes[0], b = rig.eyes[1]
            u.eyeA = SIMD4(a.center, a.half.x)
            u.eyeB = SIMD4(b.center, a.half.y)
            u.eyeNormalA = SIMD4(a.normal, 0)
            u.eyeNormalB = SIMD4(b.normal, 0)
        }
        let top = rig.profile.last?.x ?? 0
        u.piece = SIMD4(Float(rig.scale), Float(rig.profile.count), top, rig.rimSag)
        // The base stays planted where the resting piece stands; the stem absorbs the head's motion.
        let baseY = rig.headY + Double(top - rig.neck.y) * rig.scale
        u.stem = SIMD4(Float(baseY), rig.stem.x, rig.stem.y, Float(pose.startle))
        // Side bend (cross-sections tilt along it), whether the eyes are on the body, and the body
        // height of the head origin (to place body eyes given in head space).
        u.spine = SIMD4(bend.y, rig.eyesOnBody ? 1 : 0, top - rig.neck.y, 0)
        // Ink width: a fixed share of the block (at least ~2 px), in block and head-object units.
        let ink = max(0.0062, 2 / layout.unit)
        let lookIndex = Float(PersonaStyle.allCases.firstIndex(of: engine.style) ?? 0)
        u.style = SIMD4(lookIndex, Float(ink), Float(ink / (rig.scale * tuning.headSize)), engine.comic ? 1 : 0)
        let stops = engine.palette.stops(darkness: Float(darkness))
        (u.palette0, u.palette1, u.palette2, u.palette3, u.palette4) = (stops[0], stops[1], stops[2], stops[3], stops[4])
        // Flow phase (palette stops), amount, whether the palette is Broski's hand-tuned sunset.
        u.flow = SIMD4(Float(pose.flowPhase), Float(pose.flowAmount), engine.palette == .sunset ? 1 : 0, 0)
        if pose.glowPresence > 0.001 {
            // Classic head glow: the lights live inside the head, projected to block space so head
            // and body sample one continuous field.
            // They follow the head's position, lean, jump and swell, but not its turn or spin: lights
            // carried round a spinning head would pinch toward its middle at the sides.
            let glowModel = carry * lean * translation(0, Float(pose.hop), 0) * swellAbout
            func toBlock(_ object: SIMD3<Float>) -> SIMD2<Float> {
                let clip = viewProjection * glowModel * SIMD4(object, 1)
                let px = SIMD2(Double(clip.x / clip.w + 1) / 2 * w, (1 - Double(clip.y / clip.w)) / 2 * h)
                return SIMD2<Float>((px - layout.center) / layout.unit)
            }
            let radius = rig.glow.y
            let centre = SIMD3<Float>(0, rig.glow.x, 0)
            let headRadius = simd_length(toBlock(centre + SIMD3(radius, 0, 0)) - toBlock(centre))
            let dots = HeadGlow.dots(phase: pose.dotPhase, time: pose.time, radius: radius, stretch: rig.glow.z)
            for i in 0..<HeadGlow.count {
                u.glowDots[i] = SIMD4(lowHalf: toBlock(centre + dots[i]), highHalf: .zero)
                u.glowColors[i] = HeadGlow.colors[i]
            }
            let strength = 1.2 * (0.35 + pose.glowLevel * 0.95 * 1.45) * pose.glowPresence
            // Ivory takes on the glow's colour; charcoal emits it.
            u.glow = SIMD4(Float(strength), darkness < 0.5 ? 1 : 0, headRadius * headRadius, 0)
        }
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
