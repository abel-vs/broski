import Foundation
import simd

/// The Cody chess pieces' "frosted glass" glow, for the classic style: seven coloured lights drift
/// inside the head, each owning a region, and every surface (head and body) samples the same
/// field, so the colours swirl in the head and fade out down the body.
enum HeadGlow {
    static let count = 7

    /// A fixed-size uniform array (Metal `float4[7]`).
    struct Seven<T> {
        var a, b, c, d, e, f, g: T
        init(repeating v: T) { (a, b, c, d, e, f, g) = (v, v, v, v, v, v, v) }
        subscript(i: Int) -> T {
            get { [a, b, c, d, e, f, g][i] }
            set {
                switch i {
                case 0: a = newValue
                case 1: b = newValue
                case 2: c = newValue
                case 3: d = newValue
                case 4: e = newValue
                case 5: f = newValue
                default: g = newValue
                }
            }
        }
    }

    private struct Light {
        let color: UInt32, strength: Float
        let home: SIMD3<Float>
        let speed: Float, phase: Float, wobble: Float
    }

    // From the chess app (`GLOW_SPECS`): violet, magenta, emerald, orange, sky, red, sky.
    private static let lights: [Light] = [
        Light(color: 0x8B5CF6, strength: 1.0, home: [0.2, 0.75, 0.35], speed: 0.5, phase: 0.3, wobble: 1.1),
        Light(color: 0xC026D3, strength: 0.7, home: [-0.55, 0.45, 0.4], speed: -0.38, phase: 2.1, wobble: 0.8),
        Light(color: 0x34D399, strength: 0.85, home: [-0.6, -0.55, 0.45], speed: 0.42, phase: 4.2, wobble: 1.4),
        Light(color: 0xF97316, strength: 0.65, home: [0.7, -0.25, 0.4], speed: -0.55, phase: 5.3, wobble: 0.9),
        Light(color: 0x38BDF8, strength: 0.7, home: [0.05, -0.1, 0.7], speed: 0.62, phase: 1.4, wobble: 1.2),
        Light(color: 0xEF4444, strength: 0.6, home: [0.75, 0.15, -0.2], speed: 0.35, phase: 3.4, wobble: 1.0),
        Light(color: 0x38BDF8, strength: 0.7, home: [0, 0.1, -0.75], speed: -0.44, phase: 2.8, wobble: 1.1),
    ]

    /// Linear-light colours, pre-scaled by strength.
    static let colors: [SIMD4<Float>] = lights.map { light in
        let srgb = SIMD3<Float>(Float((light.color >> 16) & 0xFF), Float((light.color >> 8) & 0xFF),
                                Float(light.color & 0xFF)) / 255
        let linear = SIMD3<Float>(srgb.x, srgb.y, srgb.z).map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return SIMD4(linear * light.strength, 1)
    }

    /// The lights' positions in head object space, around the head's centre (`radius` is the head's).
    static func dots(phase: Double, time: Double, radius: Float, stretch: Float = 1) -> [SIMD3<Float>] {
        let scale = radius * 0.95, wander = radius * 0.25
        return lights.map { light in
            let theta = light.phase + Float(phase) * light.speed
            let bob = sin(Float(time) * light.wobble * 0.7 + light.phase)
            let p = light.home * scale + SIMD3(cos(theta) * wander, bob * wander, sin(theta) * wander)
            return SIMD3(p.x, p.y * stretch, p.z)
        }
    }
}

private extension SIMD3 where Scalar == Float {
    func map(_ f: (Float) -> Float) -> SIMD3<Float> { SIMD3(f(x), f(y), f(z)) }
}
