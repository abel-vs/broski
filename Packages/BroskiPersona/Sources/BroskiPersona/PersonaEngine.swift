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
    /// Who is on stage: Broski or one of the Cody chess pieces.
    public var character: PersonaCharacter = .broski
    /// How it's drawn: gradient, classic or comic.
    public var style: PersonaStyle = .gradient
    /// Comic book / sticker: cel shading and a bold ink outline (black on light, white on dark),
    /// over either style.
    public var comic = false
    /// The gradient's colours.
    public var palette: PersonaPalette = .sunset
    /// Classic style only: coloured lights drift inside the head and their glow fades down the
    /// body (the Cody chess pieces' look). Brightens and moves faster while talking.
    public var headGlow = false
    /// Whether the persona is talking right now (see `PersonaVoice`).
    public private(set) var isSpeaking = false
    /// The voice's loudness right now in dBFS, nil when silent. Set by `PersonaVoice`; any other
    /// audio source can drive the speech animation the same way.
    @ObservationIgnored public var speechLevel: (() -> Double?)?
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

    public init() {}

    // MARK: Public control

    public func perform(_ gesture: PersonaGesture) {
        if gesture == .jump { jumpHead(); return }
        if gesture == .spin { spinHead(); return }
        if gesture == .glow {
            // A state toggle. The glow belongs to the classic style, so turning it on switches to it.
            if headGlow && style == .classic {
                headGlow = false
            } else {
                headGlow = true
                style = .classic
            }
            return
        }
        if gesture == .sleep {
            isAsleep ? wake() : sleep()
            return
        }
        if isAsleep { wake(); return }
        // Restarting a gesture that is already playing restarts it rather than stacking.
        clips.removeAll { $0.gesture == gesture }
        clips.append((gesture, time))
    }

    // MARK: Speech
    //
    // The voice's loudness becomes motion: an energy envelope (fast attack, slower release) swells
    // the head and brightens the glow; syllable onsets (energy jumping over its slower average)
    // kick a small nod, a sideways glance and an eye pop; a pause after a phrase gets a blink; and
    // the gradient flows faster the louder it talks, settling back when it stops.

    @ObservationIgnored private var speechEnergy = 0.0
    @ObservationIgnored private var speechAverage = 0.0
    @ObservationIgnored private var lastSyllable = -1.0
    @ObservationIgnored private var phraseLength = 0.0
    @ObservationIgnored private var quietFor = 0.0
    @ObservationIgnored private var eyePop = 0.0
    @ObservationIgnored private var glance = 0.0
    @ObservationIgnored private var flowPhase = 0.0
    @ObservationIgnored private let nodSpring = Spring()
    @ObservationIgnored private let glanceSpring = Spring()
    @ObservationIgnored private let swellSpring = Spring(1)
    @ObservationIgnored private let flowSpring = Spring()
    @ObservationIgnored private var glowPresence = 0.0
    @ObservationIgnored private var glowLevel = 0.0
    @ObservationIgnored private var dotPhase = 0.0

    private func stepSpeech(_ dt: Double) -> (speaking: Bool, nod: Double, yaw: Double, eyePop: Double,
                                             glow: Double, swell: Double, flowPhase: Double, flowAmount: Double) {
        let level = speechLevel?()
        let target = level.map { clamp(($0 + 52) / 34, 0, 1) } ?? 0
        speechEnergy += (target - speechEnergy) * (1 - exp(-dt / (target > speechEnergy ? 0.035 : 0.16)))
        speechAverage += (speechEnergy - speechAverage) * (1 - exp(-dt / 0.35))
        let speaking = level != nil && speechAverage > 0.04
        if speaking != isSpeaking { isSpeaking = speaking }
        if speaking, isAsleep { wake() }
        let motion = calm ? 0.35 : 1.0

        // Syllables.
        let rise = speechEnergy - speechAverage
        if rise > 0.09, time - lastSyllable > 0.13 {
            lastSyllable = time
            let strength = min(1, rise / 0.3)
            nodSpring.velocity -= (0.7 + 0.9 * strength) * motion
            eyePop = max(eyePop, 0.10 + 0.10 * strength)
            if Double.random(in: 0...1) < 0.35 { glance = Double.random(in: -0.06...0.06) * motion }
        }
        eyePop *= exp(-dt / 0.14)

        // Phrases: a blink in the pause after one.
        if speechEnergy > 0.08 {
            phraseLength += dt
            quietFor = 0
        } else {
            quietFor += dt
            if quietFor > 0.22, phraseLength > 0.7 {
                clips.append((.blink, time))
                phraseLength = 0
            }
            if quietFor > 0.6 { glance = 0 }
        }

        // The gradient flows while talking, faster when louder, and fades back to rest after.
        let flowAmount = flowSpring.step(speaking ? min(0.9, 0.35 + speechAverage * 1.6) : 0, dt, 3.2)
        if flowAmount > 0.002 {
            flowPhase += dt * (0.22 + 1.7 * speechEnergy) * motion
        } else {
            flowPhase = flowPhase.truncatingRemainder(dividingBy: 5)
        }

        return (speaking,
                nodSpring.step(0, dt, 13) * 0.07,
                glanceSpring.step(glance, dt, 9),
                eyePop,
                0.35 * speechEnergy,
                swellSpring.step(1 + 0.10 * speechEnergy * motion, dt, 18),
                flowPhase,
                flowAmount)
    }

    // MARK: Head jump and spin
    //
    // Ported from the Cody chess avatars (chess repo: packages/avatars/src, pawn-constants.ts and
    // pawn-scene-tick-*.ts). Their units are scene units with a 0.63 head radius; ours are the GLB's
    // (pawn head radius 0.487), hence `hopUnit`.

    private static let hopUnit = 0.487 / 0.63
    @ObservationIgnored private var jumpActive = false
    @ObservationIgnored private var jumpVelocity = 0.0
    @ObservationIgnored private var jumpOffset = 0.0
    @ObservationIgnored private var spinUntil = -Double.infinity
    @ObservationIgnored private var spinWasActive = false
    @ObservationIgnored private var spinVelocity = 0.0
    @ObservationIgnored private var spinYaw = 0.0
    @ObservationIgnored private var spinDecel: (start: Double, velocity: Double)?

    /// Whether the head is mid-hop.
    public var isHeadInAir: Bool { jumpActive }

    /// Pop the head up off the neck: a ballistic hop with two small bounces (~1 s), eyes widening
    /// in the air. Returns false (and does nothing) while the head is already in the air.
    @discardableResult
    public func jumpHead() -> Bool {
        if jumpActive { return false }
        if isAsleep { wake() }
        jumpActive = true
        jumpVelocity = 4.6 * Self.hopUnit
        return true
    }

    /// Spin the head like a top: 8 turns a second for 1.2 s, then a 0.55 s coast back to facing
    /// forward. Skipped under Reduce Motion.
    public func spinHead() {
        if calm { return }
        if isAsleep { wake() }
        spinUntil = time + 1.2
        spinWasActive = true
        spinDecel = nil
        spinVelocity = .pi * 16
    }

    /// Tapping a piece: hop, or spin if it's already in the air (as in the Cody app).
    public func boop() {
        if !jumpHead() { spinHead() }
    }

    private func stepHop(_ dt: Double) {
        guard jumpActive else { return }
        jumpVelocity -= 13 * Self.hopUnit * dt
        jumpOffset += jumpVelocity * dt
        if jumpOffset <= 0 {
            jumpOffset = 0
            if jumpVelocity < -1.4 * Self.hopUnit {
                jumpVelocity *= -0.32
            } else {
                jumpVelocity = 0
                jumpActive = false
            }
        }
    }

    /// Returns true while the spin drives the head (gaze yaw is suppressed meanwhile).
    private func stepSpin(_ dt: Double) -> Bool {
        let spinning = time < spinUntil
        if spinWasActive, !spinning {
            spinWasActive = false
            spinDecel = (time, spinVelocity)
        }
        if spinning {
            spinYaw -= spinVelocity * dt
            return true
        }
        if let decel = spinDecel {
            let p = min(max((time - decel.start) / 0.55, 0), 1)
            spinVelocity = decel.velocity * pow(1 - p, 3)
            spinYaw -= spinVelocity * dt
            if p >= 1 {
                spinDecel = nil
                spinVelocity = 0
                spinYaw = remainder(spinYaw, 2 * .pi)   // the shortest way back to facing forward
            }
            return true
        }
        if abs(spinYaw) > 0.002 {
            spinYaw += -spinYaw * (1 - exp(-14 * dt))
        } else {
            spinYaw = 0
        }
        return false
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

    // MARK: Head glow
    //
    // As in the chess app: a quiet glow while idle, full while talking, with the lights' brightness
    // following loudness at about a quarter-second lag (not syllable by syllable) and their drift
    // speeding up with it.

    private func stepHeadGlow(_ dt: Double, speaking: Bool, motion: Double) {
        let target = headGlow && style == .classic ? (speaking ? 1 : 0.8) : 0
        glowPresence += (target - glowPresence) * (1 - exp(-dt * (target > glowPresence ? 3 : 1.6)))
        glowLevel += (speechEnergy - glowLevel) * (1 - exp(-dt * 4))
        guard glowPresence > 0.001 else { return }
        dotPhase += dt * (1 + glowLevel * 2.2 + (speaking ? 0.35 : 0)) * motion
    }

    // MARK: Frame step

    struct Pose {
        var yaw = 0.0, pitch = 0.0, roll = 0.0, lift = 0.0, lean = 0.0
        var blinkL = 0.0, blinkR = 0.0, smile = 0.0, squint = 0.0
        var eyeScale = 1.0, glow = 0.75, glowWidth = 0.5
        var eye = SIMD2<Double>.zero
        var breath = 0.0
        var bodyShift = 0.0
        var time = 0.0
        /// Head jump height and spin angle (object units, radians), and the in-air eye widening.
        var hop = 0.0, spin = 0.0, startle = 1.0
        /// Speech: head swell (scale), and the gradient's flow (phase in palette stops, 0…1 amount).
        var swell = 1.0, flowPhase = 0.0, flowAmount = 0.0
        /// Classic head glow: how present it is (0 off, 0.55 idle, 1 talking), the smoothed
        /// loudness that brightens it, and the drift phase of its lights.
        var glowPresence = 0.0, glowLevel = 0.0, dotPhase = 0.0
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
        stepHop(dt)
        if stepSpin(dt) { look = .zero }   // a spinning head isn't looking anywhere

        // Clips.
        clips.removeAll { time - $0.start > $0.gesture.duration }
        let speech = stepSpeech(dt)
        var d = PoseDelta()
        if !isAsleep, !speech.speaking {   // don't react to the mic while talking (it hears itself)
            d = voiceResponse
            d.lean *= motion
            d.roll *= motion
            d.pitch *= motion
            d.lift *= motion
        }
        for clip in clips { d.add(clip.gesture.delta(at: time - clip.start)) }
        if isAsleep { d.add(PersonaGesture.sleep.delta(at: time - sleepStart)) }
        if let l = d.look { look = simd_mix(look, l, SIMD2(repeating: d.lookWeight)) }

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
        let headPitch = look.y * 20 * deg + d.pitch
        let headRoll = -look.x * 4 * deg + d.roll + sin(time * 0.5) * 1.2 * deg * motion
        let eye = simd_clamp(look * 0.9 + (target == nil ? saccade : saccade * 0.3), SIMD2(-1, -1), SIMD2(1, 1))
        let breath = sin(time * 2 * .pi / 4.2) * motion

        let s = springs
        var p = pose
        // Eyes lead, the head follows, the body trails: one target driving all three.
        p.eye = SIMD2(s.eyeX.step(eye.x, dt, 18), s.eyeY.step(eye.y, dt, 18))
        p.yaw = s.yaw.step(headYaw, dt, 6.5) + speech.yaw
        p.pitch = s.pitch.step(headPitch, dt, 6.5) + speech.nod
        p.roll = s.roll.step(headRoll, dt, 5.5)
        p.lift = s.lift.step(d.lift + breath * 0.006, dt, 7)
        p.lean = s.lean.step(d.lean, dt, 6)
        p.bodyShift = s.body.step(look.x * 0.022 + d.roll * 0.03, dt, 3)

        p.blinkL = clamp(max(d.blinkL, 0) + tuning.lEyeBlink, 0, 1)
        p.blinkR = clamp(max(d.blinkR, 0) + tuning.rEyeBlink, 0, 1)
        p.smile = s.smile.step(clamp(d.smile + tuning.smileEyes, 0, 1), dt, 12)
        p.squint = s.squint.step(clamp(d.squint, 0, 1), dt, 12)
        p.eyeScale = s.eyeScale.step(1 + d.eyeScale, dt, 16) + speech.eyePop
        p.glow = s.glow.step(clamp(tuning.glow + d.glow + speech.glow, 0, 1.6), dt, 8)
        p.glowWidth = tuning.glowWidth
        p.breath = breath
        p.time = time
        p.hop = jumpOffset
        p.spin = spinYaw
        p.startle = 1 + min(1, jumpOffset / Self.hopUnit * 2.5) * 0.35
        p.swell = speech.swell
        p.flowPhase = speech.flowPhase
        p.flowAmount = speech.flowAmount
        stepHeadGlow(dt, speaking: speech.speaking, motion: motion)
        p.glowPresence = glowPresence
        p.glowLevel = glowLevel
        p.dotPhase = dotPhase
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
}
