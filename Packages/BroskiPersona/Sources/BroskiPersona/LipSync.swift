import Accelerate
import Foundation

// Voice-agnostic lip sync. Broski has no voice right now; when one is added (on-device model,
// cloud TTS, …), analyse the PCM you play with `LipSyncAnalyzer` and feed the shape for the sample
// being heard to `PersonaEngine.mouthSource`. The renderer already draws and animates the mouth.

/// The mouth at one instant, derived from the audio actually being played.
public struct MouthShape: Sendable, Equatable {
    /// Jaw opening, 0 (closed) … 1 (wide "ah").
    public var open = 0.0
    /// Lip spread, 0 … 1 ("ee").
    public var wide = 0.0
    /// Lip rounding, 0 … 1 ("oo", "w").
    public var round = 0.0
    /// Loudness, 0 … 1 (normalised to the utterance).
    public var energy = 0.0
    /// Intonation: voice pitch relative to the speaker's running average, -1 (low) … 1 (high).
    public var pitch = 0.0
    /// Rising energy right now: a stressed syllable.
    public var stress = 0.0
}

extension MouthShape {
    func mixed(with o: MouthShape, _ t: Double) -> MouthShape {
        func m(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        return MouthShape(open: m(open, o.open), wide: m(wide, o.wide), round: m(round, o.round),
                          energy: m(energy, o.energy), pitch: m(pitch, o.pitch), stress: m(stress, o.stress))
    }
}

// MARK: - Analysis

/// Streams PCM into 100 Hz mouth frames.
///
/// Per frame: RMS loudness; an FFT split into four bands (F1 200–900 Hz, low F2 900–1800 Hz,
/// high F2/F3 1.8–3.5 kHz, frication 4–8 kHz); and F0 by normalised autocorrelation. Vowels with a
/// high F1 open the jaw ("ah"); energy concentrated high in F2 spreads the lips ("ee"); energy
/// piled low with little above 1.8 kHz rounds them ("oo"); unvoiced hiss nearly closes the mouth
/// ("s", "f", "sh"); dips in energy close it (m, b, p).
final class LipSyncAnalyzer {
    let sampleRate: Double
    let hop: Int
    let window: Int
    private let log2n: vDSP_Length
    private let fft: FFTSetup
    private let hann: [Float]
    private var pending: [Float] = []
    private var peak: Float = 0.02
    private var meanLogF0: Double?
    private var lastEnergy = 0.0
    private var f1Stats = RunningStats(mean: 550, sd: 110)
    private var toneStats = RunningStats(mean: 1500, sd: 350)

    var hopSeconds: Double { Double(hop) / sampleRate }
    var windowSeconds: Double { Double(window) / sampleRate }

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        hop = max(1, Int(sampleRate * 0.01))
        // ~32 ms: two periods of a 70 Hz voice, rounded up to a power of two for the FFT.
        let n = 1 << Int(ceil(log2(sampleRate * 0.032)))
        window = n
        log2n = vDSP_Length(log2(Double(n)))
        fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    func process(_ samples: [Float]) -> [MouthShape] {
        pending.append(contentsOf: samples)
        var out: [MouthShape] = []
        var start = 0
        while start + window <= pending.count {
            out.append(analyze(Array(pending[start ..< start + window])))
            start += hop
        }
        pending.removeFirst(start)
        return out
    }

    private func analyze(_ frame: [Float]) -> MouthShape {
        let rms = vDSP.rootMeanSquare(frame)
        peak = max(peak * 0.9993, rms)
        let gate = peak * 0.08
        let energy = rms <= gate ? 0 : Double(min(1, (rms - gate) / (peak - gate)))

        // Spectrum of the pre-emphasised frame: flattening the natural -6 dB/octave tilt makes the
        // upper formants comparable with F1.
        var emphasized = [Float](repeating: 0, count: window)
        emphasized[0] = frame[0]
        for i in 1..<window { emphasized[i] = frame[i] - 0.95 * frame[i - 1] }
        let windowed = vDSP.multiply(emphasized, hann)
        let half = window / 2
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var mags = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                ip[0] = 0   // packed Nyquist
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }
        let binHz = sampleRate / Double(window)
        func range(_ lo: Double, _ hi: Double) -> ClosedRange<Int> {
            max(1, Int(lo / binHz)) ... max(1, min(half - 1, Int(hi / binHz)))
        }
        func power(_ lo: Double, _ hi: Double) -> Double { Double(vDSP.sum(mags[range(lo, hi)])) + 1e-12 }
        func centroid(_ lo: Double, _ hi: Double) -> Double {
            var num = 0.0, den = 1e-12
            for k in range(lo, hi) { num += Double(k) * binHz * Double(mags[k]); den += Double(mags[k]) }
            return num / den
        }
        let f1 = centroid(250, 1000)            // ~F1: jaw height
        let tone = centroid(300, 4000)          // ~F2 balance: front ("ee") vs back/rounded ("oo")
        let hiss = power(4000, min(8000, sampleRate / 2 - 1)) / power(300, min(8000, sampleRate / 2 - 1))

        // Pitch.
        let f0 = pitch(frame)
        let voiced = f0 > 0
        var intonation = 0.0
        if voiced {
            let l = log2(f0)
            meanLogF0 = meanLogF0.map { $0 + (l - $0) * 0.03 } ?? l
            intonation = clamp((l - meanLogF0!) * 12 / 5, -1, 1)   // ±5 semitones → ±1
        }

        // Compare with this speaker's own averages (z-scores), learnt on clearly voiced frames.
        if voiced, energy > 0.2 {
            f1Stats.add(f1)
            toneStats.add(tone)
        }
        let zF1 = f1Stats.z(f1), zTone = toneStats.z(tone)

        // Mouth.
        let e = pow(energy, 0.8)
        var open = e * clamp(0.55 + 0.32 * zF1, 0.18, 1.0)
        var wide = clamp(0.45 * zTone - 0.05, 0, 1) * sqrt(e)
        var round = voiced ? clamp(-0.55 * zTone - 0.05, 0, 1) * sqrt(e) : 0
        if !voiced, hiss > 0.45 {
            // Fricatives (s, sh, f): teeth nearly together, lips a little apart and spread.
            open = min(open, 0.12 * e + 0.04)
            wide = max(wide, 0.5 * e)
            round = 0
        }
        if round > 0.2 { open *= 1 - 0.4 * round }   // rounded lips narrow the opening
        let stress = clamp((energy - lastEnergy) * 6, 0, 1)
        lastEnergy += (energy - lastEnergy) * 0.25
        return MouthShape(open: clamp(open, 0, 1), wide: wide, round: round,
                          energy: energy, pitch: intonation, stress: stress)
    }

    /// F0 in Hz by normalised autocorrelation over 70–400 Hz, or 0 when unvoiced.
    private func pitch(_ x: [Float]) -> Double {
        let minLag = Int(sampleRate / 400), maxLag = min(Int(sampleRate / 70), x.count / 2)
        guard maxLag > minLag else { return 0 }
        let n = x.count - maxLag
        var best: Float = 0, bestLag = 0
        x.withUnsafeBufferPointer { p in
            let base = p.baseAddress!
            var e0: Float = 0
            vDSP_svesq(base, 1, &e0, vDSP_Length(n))
            guard e0 > 1e-6 else { return }
            for lag in minLag...maxLag {
                var dot: Float = 0, e1: Float = 0
                vDSP_dotpr(base, 1, base + lag, 1, &dot, vDSP_Length(n))
                vDSP_svesq(base + lag, 1, &e1, vDSP_Length(n))
                let r = dot / sqrt(e0 * e1 + 1e-9)
                if r > best { best = r; bestLag = lag }
            }
        }
        return best > 0.55 && bestLag > 0 ? sampleRate / Double(bestLag) : 0
    }
}

/// Exponential running mean and standard deviation.
struct RunningStats {
    var mean: Double
    var variance: Double
    init(mean: Double, sd: Double) { self.mean = mean; variance = sd * sd }
    mutating func add(_ x: Double, rate: Double = 0.02) {
        let d = x - mean
        mean += rate * d
        variance = (1 - rate) * (variance + rate * d * d)
    }
    func z(_ x: Double) -> Double { (x - mean) / max(sqrt(variance), 1) }
}

private func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(max(x, lo), hi) }
