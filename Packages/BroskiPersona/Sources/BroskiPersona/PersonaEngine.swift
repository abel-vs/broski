import Foundation
import Observation
import simd

/// The live parameters exposed in the tuning panel. Names follow the original Rive rig.
public struct PersonaTuning: Equatable, Sendable {
    public var lEyeBlink: Double = 0      // 0…1, added on top of animation
    public var rEyeBlink: Double = 0
    public var smileEyes: Double = 0
    public var glow: Double = 0.75
    public var glowWidth: Double = 0.5
    public var shading: Double = 0
    public var perspective: Double = 1500
    public var headSize: Double = 1

    public init() {}
}

/// Where Broski is looking, and why.
public enum AttentionSource: String, Sendable {
    case idle, pointer, face, joystick
}

/// Drives Broski: idle life, attention, gesture clips, smoothing. One instance per persona view.
/// Call `perform(_:)` to trigger a gesture and `attend(to:source:)` to give Broski something to
/// look at. The renderer reads `pose` every frame.
@MainActor
@Observable
public final class PersonaEngine {
    public var tuning = PersonaTuning()
    public private(set) var attention: AttentionSource = .idle
    public private(set) var isAsleep = false
    /// Reduce idle motion (respect Reduce Motion).
    public var calm = false

    @ObservationIgnored private(set) var pose = Pose()
    @ObservationIgnored private var clips: [(gesture: PersonaGesture, start: Double)] = []
    @ObservationIgnored private var time = 0.0
    @ObservationIgnored private var target: SIMD2<Double>?
    @ObservationIgnored private var targetSetAt = 0.0
    @ObservationIgnored private var nextBlink = 1.5
    @ObservationIgnored private var nextSaccade = 0.8
    @ObservationIgnored private var saccade = SIMD2<Double>.zero
    @ObservationIgnored private var springs = Springs()

    @ObservationIgnored var voiceResponse = PoseDelta()
    /// Lip-sync input for a future voice: the mouth shape for the audio being heard, nil when silent.
    @ObservationIgnored var mouthSource: (@MainActor () -> MouthShape?)?
    @ObservationIgnored public private(set) var isTalking = false

    public init() {}

    // MARK: Public control

    public func perform(_ gesture: PersonaGesture) {
        if gesture == .sleep {
            isAsleep ? wake() : sleep()
            return
        }
        if isAsleep { wake(); return }
        // Restarting a gesture that is already playing restarts it rather than stacking.
        clips.removeAll { $0.gesture == gesture }
        clips.append((gesture, time))
    }

    /// Look at a point. `point` is -1…1 on both axes relative to the head, +y up. Pass nil to let go.
    public func attend(to point: SIMD2<Double>?, source: AttentionSource) {
        if let point {
            // Something new grabbed attention: a sleeping Broski wakes up.
            if isAsleep, source != .face { wake() }
            if attention == .idle || attention == .face, source != attention, source != .face {
                clips.append((.blink, time))
            }
            target = simd_clamp(point, SIMD2(-1.2, -1.2), SIMD2(1.2, 1.2))
            targetSetAt = time
            attention = source
        } else if source == attention {
            target = nil
            attention = .idle
        }
    }

    // MARK: Frame step

    struct Pose {
        var yaw = 0.0, pitch = 0.0, roll = 0.0, lift = 0.0, lean = 0.0
        var blinkL = 0.0, blinkR = 0.0, smile = 0.0, squint = 0.0
        var eyeScale = 1.0, glow = 0.75, glowWidth = 0.5
        var mouthOpen = 0.0, mouthWide = 0.0, mouthRound = 0.0
        var shoulderL = 0.0, shoulderR = 0.0, shoulderWidth = 0.0
        var eye = SIMD2<Double>.zero
        var breath = 0.0
        var bodyShift = 0.0
        var time = 0.0
    }

    func step(_ rawDt: Double) {
        let dt = min(max(rawDt, 0), 1.0 / 20)
        time += dt
        let deg = Double.pi / 180
        let motion = calm ? 0.35 : 1.0

        // Attention gives up after a while without updates (pointer left, face lost).
        if attention == .pointer || attention == .face, time - targetSetAt > 2.5 {
            target = nil
            attention = .idle
        }

        // Idle wander: slow, layered sines read as "alive" without looking mechanical.
        let wanderX: Double = sin(time * 0.31) * 0.6 + sin(time * 0.73 + 1.3) * 0.4
        let wanderY: Double = sin(time * 0.23 + 0.7) * 0.5 + sin(time * 0.61) * 0.3
        let wander = SIMD2<Double>(wanderX, wanderY) * (0.22 * motion)

        var look = target ?? wander

        // Clips.
        clips.removeAll { time - $0.start > $0.gesture.duration }
        var d = PoseDelta()
        if !isAsleep {
            d = voiceResponse
            // Something you're pointing at (or your tracked face) outranks "face the speaker".
            if target != nil { d.look = nil; d.lookWeight = 0 }
            d.lean *= motion
            d.roll *= motion
            d.pitch *= motion
            d.lift *= motion
        }
        for clip in clips { d.add(clip.gesture.delta(at: time - clip.start)) }
        if isAsleep { d.add(PersonaGesture.sleep.delta(at: time - sleepStart)) }
        if let l = d.look { look = simd_mix(look, l, SIMD2(repeating: d.lookWeight)) }

        // Talking: the mouth follows the audio; intonation lifts the head, stressed syllables dip
        // it, and Broski holds your gaze unless something else has its attention.
        let speech = isAsleep ? nil : mouthSource?()
        isTalking = speech != nil
        var mouth = SIMD3(d.mouthOpen, d.mouthWide, d.mouthRound)
        var speechPitch = 0.0, speechRoll = 0.0
        if let m = speech {
            mouth = SIMD3(max(mouth.x, m.open), max(mouth.y * (1 - m.energy), m.wide), max(mouth.z * (1 - m.energy), m.round))
            speechPitch = m.pitch * 3.5 * deg * motion
            speechRoll = m.pitch * 1.5 * deg * motion
            d.glow += 0.22 * m.energy
            d.eyeScale += 0.05 * max(m.pitch, 0)
            if target == nil { look = simd_mix(look, SIMD2(0, 0.05), SIMD2(repeating: 0.6)) }
        }

        // Idle blinking and tiny eye darts.
        if !isAsleep, time >= nextBlink {
            clips.append((Double.random(in: 0...1) < 0.15 ? .doubleBlink : .blink, time))
            nextBlink = time + Double.random(in: 2.2...5.5)
        }
        if time >= nextSaccade {
            saccade = SIMD2(Double.random(in: -0.25...0.25), Double.random(in: -0.18...0.18)) * motion
            nextSaccade = time + Double.random(in: 0.6...2.4)
        }

        // Targets.
        let headYaw = look.x * 34 * deg + d.yaw
        let s = springs
        let stress = s.stress.step(speech?.stress ?? 0, dt, 16)
        let headPitch = look.y * 20 * deg + d.pitch + speechPitch - stress * 4.5 * deg * motion
        let headRoll = -look.x * 4 * deg + d.roll + speechRoll + sin(time * 0.5) * 1.2 * deg * motion
        let eye = simd_clamp(look * 0.9 + (target == nil ? saccade : saccade * 0.3), SIMD2(-1, -1), SIMD2(1, 1))
        let breath = sin(time * 2 * .pi / 4.2) * motion

        var p = pose
        // Eyes lead, the head follows, the body trails: one target driving all three.
        p.eye = SIMD2(s.eyeX.step(eye.x, dt, 18), s.eyeY.step(eye.y, dt, 18))
        p.yaw = s.yaw.step(headYaw, dt, 6.5)
        p.pitch = s.pitch.step(headPitch, dt, 6.5)
        p.roll = s.roll.step(headRoll, dt, 5.5)
        p.lift = s.lift.step(d.lift + breath * 0.006, dt, 7)
        p.lean = s.lean.step(d.lean, dt, 6)
        p.bodyShift = s.body.step(look.x * 0.022 + d.roll * 0.03, dt, 3)
        // Shoulders are heavier than the head: slower springs, so motion reads as weight. They rise
        // a touch on each in-breath, and the one the head leans towards lifts slightly.
        let breathe = max(breath, 0) * 0.07
        let leanTo = headRoll * 0.6
        p.shoulderL = s.shoulderL.step(d.shoulderL + breathe + max(leanTo, 0), dt, 7.5)
        p.shoulderR = s.shoulderR.step(d.shoulderR + breathe + max(-leanTo, 0), dt, 7.5)
        p.shoulderWidth = s.shoulderWidth.step(d.shoulderWidth, dt, 5)

        p.blinkL = clamp(max(d.blinkL, 0) + tuning.lEyeBlink, 0, 1)
        p.blinkR = clamp(max(d.blinkR, 0) + tuning.rEyeBlink, 0, 1)
        p.smile = s.smile.step(clamp(d.smile + tuning.smileEyes, 0, 1), dt, 12)
        p.squint = s.squint.step(clamp(d.squint, 0, 1), dt, 12)
        p.eyeScale = s.eyeScale.step(1 + d.eyeScale, dt, 16)
        p.glow = s.glow.step(clamp(tuning.glow + d.glow, 0, 1.6), dt, 8)
        p.glowWidth = tuning.glowWidth
        // Lips are quick: a jaw that lags even 50 ms reads as dubbed.
        p.mouthOpen = max(0, s.mouthOpen.step(mouth.x, dt, 42))
        p.mouthWide = max(0, s.mouthWide.step(mouth.y, dt, 30))
        p.mouthRound = max(0, s.mouthRound.step(mouth.z, dt, 30))
        p.breath = breath
        p.time = time
        pose = p
    }

    // MARK: Sleep

    @ObservationIgnored private var sleepStart = 0.0

    private func sleep() {
        clips.removeAll()
        isAsleep = true
        sleepStart = time
    }

    private func wake() {
        isAsleep = false
        clips.removeAll()
        clips.append((.surprised, time))
        clips.append((.doubleBlink, time + 0.1))
    }
}

private func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(max(x, lo), hi) }

// MARK: - Springs

/// A critically damped spring per animated channel, so every value eases in and is interruptible.
final class Spring {
    var value: Double
    var velocity = 0.0
    init(_ value: Double = 0) { self.value = value }

    /// Advance towards `target`. `omega` is the natural frequency (higher = snappier).
    func step(_ target: Double, _ dt: Double, _ omega: Double) -> Double {
        // Semi-implicit integration with sub-steps keeps it stable at low frame rates.
        let steps = max(1, Int(ceil(dt / (1.0 / 240))))
        let h = dt / Double(steps)
        for _ in 0..<steps {
            let accel = omega * omega * (target - value) - 2 * omega * velocity
            velocity += accel * h
            value += velocity * h
        }
        return value
    }
}

struct Springs {
    let eyeX = Spring(), eyeY = Spring()
    let yaw = Spring(), pitch = Spring(), roll = Spring()
    let lift = Spring(), lean = Spring(), body = Spring()
    let smile = Spring(), squint = Spring()
    let eyeScale = Spring(1), glow = Spring(0.75)
    let mouthOpen = Spring(), mouthWide = Spring(), mouthRound = Spring(), stress = Spring()
    let shoulderL = Spring(), shoulderR = Spring(), shoulderWidth = Spring()
}
