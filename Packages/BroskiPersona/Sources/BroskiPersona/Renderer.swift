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

    init(size: CGSize, verticalBias: Double = 0) {
        let w = Double(size.width), h = Double(size.height)
        unit = max(1, min(h * 0.68, w * 1.15))
        center = SIMD2(w / 2, h * (0.5 + verticalBias))
    }

    var headCenter: SIMD2<Double> { center + SIMD2(0, Self.headY * unit) }

    /// A point in the canvas mapped to -1…1 look space around the head (+y up).
    func lookTarget(for point: CGPoint) -> SIMD2<Double> {
        let d = SIMD2(Double(point.x), Double(point.y)) - headCenter
        return SIMD2(d.x / (0.55 * unit), -d.y / (0.55 * unit))
    }

    func isOnHead(_ point: CGPoint) -> Bool {
        let d = SIMD2(Double(point.x), Double(point.y)) - headCenter
        let r = SIMD2(0.17, Self.headHeight * 0.55) * unit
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
    private let bodyPipeline: MTLRenderPipelineState
    private let headDepth: MTLDepthStencilState
    private let bodyDepth: MTLDepthStencilState
    private let mesh: MTKMesh
    private var dark = Spring(0)
    private var lastTime = CACurrentMediaTime()

    static let sampleCount = 4

    init?(view: MTKView, engine: PersonaEngine) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeDefaultLibrary(bundle: .module),
              let url = Bundle.module.url(forResource: "Head", withExtension: "usdz")
        else { return nil }
        self.device = device
        self.queue = queue
        self.engine = engine

        // Load the head from USDZ, re-laid out as interleaved position + normal.
        let mdlDescriptor = MDLVertexDescriptor()
        mdlDescriptor.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
        mdlDescriptor.attributes[1] = MDLVertexAttribute(name: MDLVertexAttributeNormal, format: .float3, offset: 12, bufferIndex: 0)
        mdlDescriptor.layouts[0] = MDLVertexBufferLayout(stride: 24)
        let asset = MDLAsset(url: url, vertexDescriptor: mdlDescriptor, bufferAllocator: MTKMeshBufferAllocator(device: device))
        guard let mdlMesh = asset.childObjects(of: MDLMesh.self).first as? MDLMesh,
              let mesh = try? MTKMesh(mesh: mdlMesh, device: device),
              let vertexDescriptor = MTKMetalVertexDescriptorFromModelIO(mdlDescriptor)
        else { return nil }
        self.mesh = mesh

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
              let body = pipeline("bodyVertex", "bodyFragment", nil)
        else { return nil }
        headPipeline = head
        bodyPipeline = body

        let hd = MTLDepthStencilDescriptor()
        hd.depthCompareFunction = .less
        hd.isDepthWriteEnabled = true
        headDepth = device.makeDepthStencilState(descriptor: hd)!
        let bd = MTLDepthStencilDescriptor()
        bd.depthCompareFunction = .always
        bd.isDepthWriteEnabled = false
        bodyDepth = device.makeDepthStencilState(descriptor: bd)!
        super.init()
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

        var uniforms = makeUniforms(size: view.drawableSize, darkness: darkness)
        var camera = SIMD3<Float>(0, 0, cameraDistance)

        encoder.setRenderPipelineState(bodyPipeline)
        encoder.setDepthStencilState(bodyDepth)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PersonaUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setRenderPipelineState(headPipeline)
        encoder.setDepthStencilState(headDepth)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.back)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PersonaUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PersonaUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&camera, length: MemoryLayout<SIMD3<Float>>.stride, index: 1)
        for (i, buffer) in mesh.vertexBuffers.enumerated() {
            encoder.setVertexBuffer(buffer.buffer, offset: buffer.offset, index: i)
        }
        for sub in mesh.submeshes {
            encoder.drawIndexedPrimitives(type: sub.primitiveType, indexCount: sub.indexCount,
                                          indexType: sub.indexType, indexBuffer: sub.indexBuffer.buffer,
                                          indexBufferOffset: sub.indexBuffer.offset)
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    private var cameraDistance: Float { Float(max(engine.tuning.perspective, 300) / 500) }

    private func makeUniforms(size: CGSize, darkness: Double) -> PersonaUniforms {
        let pose = engine.pose
        let tuning = engine.tuning
        let layout = PersonaLayout(size: size, verticalBias: verticalBias)
        let w = Double(size.width), h = Double(max(size.height, 1))

        // Camera: the head always projects to the same size; "perspective" only changes distortion.
        let distance = cameraDistance
        let headPx = PersonaLayout.headHeight * layout.unit * tuning.headSize
        let visible = Float(1.16 * h / headPx)
        let fov = 2 * atan(visible / 2 / distance)
        let projection = perspective(fovY: fov, aspect: Float(w / h), near: 0.1, far: 50)
        let view = translation(0, 0, -distance)
        let head = layout.headCenter
        let ndc = SIMD2<Float>(Float(2 * head.x / w - 1), Float(1 - 2 * head.y / h))
        let viewProjection = translation(ndc.x, ndc.y, 0) * projection * view

        // Head pose: rotate about a pivot low in the skull so turns read as neck motion.
        let pivot = SIMD3<Float>(0, -0.42, -0.05)
        let rotation = rotationY(Float(pose.yaw)) * rotationX(Float(-pose.pitch)) * rotationZ(Float(pose.roll))
        let model = translation(0, Float(pose.lift), Float(pose.lean))
            * translation(pivot.x, pivot.y, pivot.z) * rotation * translation(-pivot.x, -pivot.y, -pivot.z)

        // Project an interior point above the jaw so the neck stays tucked inside the turning skull.
        let neckClip = viewProjection * model * SIMD4<Float>(0, -0.20, 0.02, 1)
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
