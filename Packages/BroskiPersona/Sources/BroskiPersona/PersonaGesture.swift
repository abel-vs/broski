import Foundation

/// Everything Broski can do on cue. Each case is a short, self-contained clip layered on top of
/// whatever Broski is already doing (looking at you, idling, following the joystick).
public enum PersonaGesture: String, CaseIterable, Identifiable, Sendable {
    case blink
    case doubleBlink
    case winkLeft
    case winkRight
    case smile
    case tilt
    case nod
    case shake
    case lookAround
    case surprised
    case squint
    case think
    case listen
    case sleep
    case shrug

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .blink: "Blink"
        case .doubleBlink: "Double blink"
        case .winkLeft: "Wink left"
        case .winkRight: "Wink right"
        case .smile: "Smile"
        case .tilt: "Tilt"
        case .nod: "Nod"
        case .shake: "Shake"
        case .lookAround: "Look around"
        case .surprised: "Surprised"
        case .squint: "Squint"
        case .think: "Think"
        case .listen: "Listen"
        case .sleep: "Sleep"
        case .shrug: "Shrug"
        }
    }

    public var systemImage: String {
        switch self {
        case .blink: "eye"
        case .doubleBlink: "eyes"
        case .winkLeft: "eye.half.closed"
        case .winkRight: "eye.half.closed.fill"
        case .smile: "face.smiling"
        case .tilt: "rotate.left"
        case .nod: "arrow.up.and.down"
        case .shake: "arrow.left.and.right"
        case .lookAround: "binoculars"
        case .surprised: "exclamationmark"
        case .squint: "eye.trianglebadge.exclamationmark"
        case .think: "ellipsis.bubble"
        case .listen: "ear"
        case .sleep: "moon.zzz"
        case .shrug: "person.fill.questionmark"
        }
    }

    /// Clip length in seconds. `sleep` holds until something wakes Broski.
    var duration: Double {
        switch self {
        case .blink: 0.22
        case .doubleBlink: 0.55
        case .winkLeft, .winkRight: 0.75
        case .smile: 1.8
        case .tilt: 1.7
        case .nod: 1.2
        case .shake: 1.3
        case .lookAround: 3.0
        case .surprised: 1.4
        case .squint: 1.6
        case .think: 2.6
        case .listen: 3.0
        case .sleep: .infinity
        case .shrug: 1.6
        }
    }
}

/// What a clip adds to the pose at one instant. Angles in radians.
struct PoseDelta {
    var yaw = 0.0, pitch = 0.0, roll = 0.0
    var lift = 0.0          // head moves up (+) / down (-), in head units
    var lean = 0.0          // towards the viewer
    var blinkL = 0.0, blinkR = 0.0
    var smile = 0.0, squint = 0.0
    var eyeScale = 0.0
    var glow = 0.0
    var mouthOpen = 0.0, mouthWide = 0.0, mouthRound = 0.0
    var shoulderL = 0.0, shoulderR = 0.0   // -1 slump … 1 shrug (screen left / right)
    var shoulderWidth = 0.0                // -1 hunched … 1 open
    var look: SIMD2<Double>? = nil   // overrides where the eyes and head point, -1…1
    var lookWeight = 0.0

    mutating func add(_ o: PoseDelta) {
        yaw += o.yaw; pitch += o.pitch; roll += o.roll; lift += o.lift; lean += o.lean
        blinkL = max(blinkL, o.blinkL); blinkR = max(blinkR, o.blinkR)
        smile = max(smile, o.smile); squint = max(squint, o.squint)
        eyeScale += o.eyeScale; glow += o.glow
        mouthOpen = max(mouthOpen, o.mouthOpen); mouthWide = max(mouthWide, o.mouthWide)
        mouthRound = max(mouthRound, o.mouthRound)
        shoulderL += o.shoulderL; shoulderR += o.shoulderR; shoulderWidth += o.shoulderWidth
        if let l = o.look, o.lookWeight >= lookWeight { look = l; lookWeight = o.lookWeight }
    }
}

// MARK: - Curves

/// 0 → 1 → 0 over `t` in 0…1, with a hold of `hold` (fraction of the clip) at the top.
func envelope(_ t: Double, attack: Double = 0.2, release: Double = 0.25) -> Double {
    guard t > 0, t < 1 else { return 0 }
    if t < attack { return easeInOut(t / attack) }
    if t > 1 - release { return easeInOut((1 - t) / release) }
    return 1
}

func easeInOut(_ x: Double) -> Double {
    let t = min(max(x, 0), 1)
    return t * t * (3 - 2 * t)
}

/// A quick lid close-and-open centred at `at` (seconds), lasting `length`.
func blinkPulse(_ time: Double, at: Double, length: Double = 0.2) -> Double {
    let x = (time - at) / length
    guard x > 0, x < 1 else { return 0 }
    // Lids close fast and open a little slower.
    return x < 0.4 ? easeInOut(x / 0.4) : easeInOut((1 - x) / 0.6)
}

extension PersonaGesture {
    /// The clip's contribution `time` seconds after it started.
    func delta(at time: Double) -> PoseDelta {
        var d = PoseDelta()
        let t = time / duration
        let deg = Double.pi / 180
        switch self {
        case .blink:
            let b = blinkPulse(time, at: 0, length: duration)
            d.blinkL = b; d.blinkR = b

        case .doubleBlink:
            let b = max(blinkPulse(time, at: 0, length: 0.2), blinkPulse(time, at: 0.28, length: 0.22))
            d.blinkL = b; d.blinkR = b

        case .winkLeft, .winkRight:
            let e = envelope(t, attack: 0.18, release: 0.35)
            if self == .winkLeft { d.blinkL = e; d.shoulderL = 0.18 * e } else { d.blinkR = e; d.shoulderR = 0.18 * e }
            d.roll = (self == .winkLeft ? 1 : -1) * 7 * deg * e
            d.smile = 0.25 * e
            d.lift = 0.01 * e

        case .smile:
            let e = envelope(t, attack: 0.15, release: 0.25)
            d.smile = e
            d.mouthWide = 0.55 * e
            let giggle = 0.16 * abs(sin(time * 7.5)) * e   // a little shoulder bounce
            d.shoulderL = giggle; d.shoulderR = giggle
            d.pitch = 5 * deg * e
            d.roll = 4 * deg * sin(time * 3.0) * e
            d.lift = 0.015 * e
            d.glow = 0.15 * e

        case .tilt:
            let e = envelope(t, attack: 0.25, release: 0.3)
            d.roll = 17 * deg * e
            d.shoulderL = 0.6 * e    // the shoulder rises to meet the tilted head
            d.shoulderR = -0.15 * e
            d.yaw = -6 * deg * e
            d.pitch = 3 * deg * e
            d.eyeScale = 0.06 * e

        case .nod:
            let e = envelope(t, attack: 0.1, release: 0.25)
            d.pitch = -11 * deg * sin(time * 2 * .pi * 2.0) * e
            d.blinkL = 0.15 * e; d.blinkR = 0.15 * e

        case .shake:
            let e = envelope(t, attack: 0.1, release: 0.3)
            d.yaw = 16 * deg * sin(time * 2 * .pi * 2.2) * e
            d.shoulderL = 0.08 * sin(time * 2 * .pi * 2.2 + .pi) * e
            d.shoulderR = -d.shoulderL
            d.squint = 0.3 * e

        case .lookAround:
            // Left, hold, right, hold, back to you.
            let x: Double
            switch time {
            case ..<0.4: x = -easeInOut(time / 0.4)
            case ..<1.2: x = -1
            case ..<1.7: x = -1 + 2 * easeInOut((time - 1.2) / 0.5)
            case ..<2.5: x = 1
            default: x = 1 - easeInOut((time - 2.5) / 0.5)
            }
            d.look = SIMD2(x * 0.85, 0.05)
            d.lookWeight = envelope(t, attack: 0.05, release: 0.12)
            d.blinkL = blinkPulse(time, at: 1.25, length: 0.2)
            d.blinkR = d.blinkL

        case .surprised:
            let e = envelope(t, attack: 0.06, release: 0.45)
            d.eyeScale = 0.32 * e
            d.mouthOpen = 0.45 * e
            d.mouthRound = 0.8 * e
            d.shoulderL = 0.55 * e; d.shoulderR = 0.55 * e   // flinch
            d.shoulderWidth = -0.25 * e
            d.pitch = 8 * deg * e
            d.lift = 0.035 * e
            d.lean = -0.06 * e
            d.glow = 0.6 * e

        case .squint:
            let e = envelope(t, attack: 0.2, release: 0.3)
            d.squint = 0.85 * e
            d.mouthWide = 0.25 * e
            d.shoulderL = 0.22 * e; d.shoulderR = 0.22 * e
            d.shoulderWidth = -0.3 * e
            d.pitch = -4 * deg * e
            d.yaw = 7 * deg * e
            d.lean = 0.05 * e

        case .think:
            let e = envelope(t, attack: 0.18, release: 0.2)
            d.look = SIMD2(0.55, 0.65)
            d.lookWeight = e
            d.roll = -6 * deg * e
            d.squint = 0.3 * e
            d.mouthRound = 0.35 * e
            d.mouthOpen = 0.06 * e
            d.shoulderR = 0.2 * e
            d.glow = (0.25 + 0.25 * sin(time * 6)) * e

        case .listen:
            let e = envelope(t, attack: 0.15, release: 0.2)
            d.shoulderWidth = -0.35 * e   // shoulders come forward, leaning in
            d.shoulderL = 0.08 * e; d.shoulderR = 0.08 * e
            d.lean = 0.08 * e
            d.roll = 8 * deg * e
            d.eyeScale = 0.05 * e
            d.glow = (0.2 + 0.35 * (0.5 + 0.5 * sin(time * 5))) * e

        case .shrug:
            // "I dunno": shoulders up to the ears, head sinks and cocks, eyes widen, flat mouth.
            let e = envelope(t, attack: 0.16, release: 0.32)
            let settle = 1 + 0.08 * sin(time * 9) * e
            d.shoulderL = 0.95 * e * settle
            d.shoulderR = 0.95 * e * settle
            d.shoulderWidth = 0.15 * e
            d.lift = -0.03 * e
            d.roll = 7 * deg * e
            d.pitch = 3 * deg * e
            d.eyeScale = 0.12 * e
            d.mouthWide = 0.4 * e

        case .sleep:
            let e = easeInOut(time / 1.2)
            d.shoulderL = -0.6 * e; d.shoulderR = -0.6 * e   // slump
            d.shoulderWidth = -0.3 * e
            d.blinkL = e; d.blinkR = e
            d.pitch = -14 * deg * e + 2 * deg * sin(time * 1.1) * e
            d.roll = 6 * deg * e
            d.lift = -0.02 * e
            d.glow = -0.55 * e
        }
        return d
    }
}
