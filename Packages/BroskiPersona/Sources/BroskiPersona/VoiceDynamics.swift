import Foundation

/// Converts short RMS measurements into expression weights. Levels are in dBFS.
struct VoiceDynamics {
    private var floor = -64.0
    private var recentLevel = -55.0
    private var startle = 0.0
    private var speechTime = 0.0
    private var pauseTime = 0.0
    private var nodTime = 1.0

    mutating func sample(level: Double, duration dt: Double) -> PoseDelta {
        // Track the quieter envelope slowly enough to keep a phrase above the floor.
        floor += (level - floor) * (1 - exp(-dt / (level < floor ? 0.3 : 10)))
        floor = min(-36, max(-72, floor))
        let activity = min(1, max(0, (level - floor - 7) / 12))
        let loud = activity * min(1, max(0, (level + 29) / 15))
        let soft = activity * (1 - loud)
        startle *= exp(-dt / 0.45)
        if level > -28, level - recentLevel > 13 {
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
        response.glow = 0.28 * loud
        return response
    }
}
