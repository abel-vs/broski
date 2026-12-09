import Foundation

/// Converts short RMS measurements into expression weights. Levels are in dBFS.
struct VoiceDynamics {
    private var floor = -64.0
    private var recentLevel = -55.0
    private var startle = 0.0
    private var speechTime = 0.0
    private var pauseTime = 0.0
    private var nodTime = 1.0
    private var faceYou = 0.0

    mutating func sample(level: Double, duration dt: Double) -> PoseDelta {
        // Track the quieter envelope slowly enough to keep a phrase above the floor.
        floor += (level - floor) * (1 - exp(-dt / (level < floor ? 0.3 : 10)))
        floor = min(-36, max(-72, floor))
        // Relative to the room's noise floor, not absolute levels: device mics at arm's length
        // put normal speech around -50…-40 dBFS.
        let above = level - floor
        let activity = min(1, max(0, (above - 6) / 10))
        let loud = activity * min(1, max(0, (above - 17) / 10))
        let soft = activity * (1 - loud)
        startle *= exp(-dt / 0.45)
        if level - floor > 20, level - recentLevel > 13 {
            startle = max(startle, min(1, (level - recentLevel - 10) / 22))
        }
        recentLevel += (level - recentLevel) * (1 - exp(-dt / 0.35))

        nodTime += dt
        if activity > 0.25 {
            speechTime += dt
            pauseTime = 0
        } else {
            pauseTime += dt
            if pauseTime >= 0.22 {
                if speechTime >= 0.45 { nodTime = 0 }
                speechTime = 0
            }
        }
        let nod = sin(.pi * min(1, nodTime / 0.55))
        var response = PoseDelta()
        response.lean = 0.16 * soft - 0.23 * max(loud, startle)
        response.roll = 0.13 * soft
        response.pitch = 0.08 * loud - 0.13 * nod
        response.lift = 0.055 * startle
        response.eyeScale = 0.35 * max(loud, startle)
        response.squint = 0.24 * soft
        response.glow = 0.28 * loud + 0.2 * activity
        // While you talk, Broski turns to face you. The weight is enveloped: raw levels change every
        // buffer, and feeding them straight into the gaze makes the eyes twitch.
        let wantFace = activity > 0.15 ? min(1, activity * 1.5) * 0.7 : 0
        faceYou += (wantFace - faceYou) * (1 - exp(-dt / (wantFace > faceYou ? 0.25 : 0.7)))
        if faceYou > 0.01 {
            response.look = SIMD2(0, 0.05)
            response.lookWeight = faceYou
        }
        // A sudden loud sound makes the shoulders flinch; soft speech draws them in, listening.
        response.shoulderL = 0.45 * startle
        response.shoulderR = 0.45 * startle
        response.shoulderWidth = -0.25 * soft
        return response
    }
}
