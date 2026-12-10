import simd

/// The colours of the gradient style (and the comic style's fills): five stops from the chin (or
/// collar) up to the crown, with a light-mode and a dark-mode set. While the persona speaks, the
/// same stops flow through the whole figure.
public enum PersonaPalette: String, CaseIterable, Identifiable, Sendable {
    /// Broski's original: yellow chin to lavender crown; a blue glow in dark mode.
    case sunset
    case ocean
    case aurora
    case candy
    case citrus
    case ember
    case prism

    public var id: String { rawValue }

    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var light: [SIMD3<Float>] {
        switch self {
        case .sunset: [SIMD3(1.00, 0.86, 0.25), SIMD3(1.00, 0.58, 0.22), SIMD3(0.97, 0.38, 0.43), SIMD3(0.86, 0.40, 0.60), SIMD3(0.63, 0.53, 0.87)]
        case .ocean: [SIMD3(0.55, 0.98, 0.86), SIMD3(0.25, 0.85, 0.90), SIMD3(0.20, 0.60, 0.95), SIMD3(0.30, 0.38, 0.90), SIMD3(0.40, 0.26, 0.76)]
        case .aurora: [SIMD3(0.72, 1.00, 0.55), SIMD3(0.30, 0.90, 0.65), SIMD3(0.20, 0.74, 0.86), SIMD3(0.55, 0.46, 0.96), SIMD3(0.86, 0.42, 0.86)]
        case .candy: [SIMD3(1.00, 0.82, 0.90), SIMD3(1.00, 0.56, 0.76), SIMD3(0.86, 0.50, 0.96), SIMD3(0.60, 0.60, 1.00), SIMD3(0.52, 0.84, 1.00)]
        case .citrus: [SIMD3(1.00, 0.95, 0.42), SIMD3(0.78, 0.95, 0.32), SIMD3(0.42, 0.86, 0.42), SIMD3(0.22, 0.72, 0.56), SIMD3(0.16, 0.52, 0.62)]
        case .ember: [SIMD3(1.00, 0.90, 0.56), SIMD3(1.00, 0.62, 0.22), SIMD3(0.96, 0.32, 0.18), SIMD3(0.74, 0.18, 0.28), SIMD3(0.44, 0.14, 0.34)]
        case .prism: [SIMD3(1.00, 0.86, 0.30), SIMD3(1.00, 0.46, 0.46), SIMD3(0.76, 0.46, 1.00), SIMD3(0.36, 0.66, 1.00), SIMD3(0.36, 0.95, 0.72)]
        }
    }

    var dark: [SIMD3<Float>] {
        switch self {
        case .sunset: [SIMD3(0.86, 0.93, 1.00), SIMD3(0.36, 0.58, 1.00), SIMD3(0.16, 0.38, 1.00), SIMD3(0.10, 0.24, 0.92), SIMD3(0.06, 0.16, 0.72)]
        case .ocean: [SIMD3(0.82, 1.00, 0.96), SIMD3(0.30, 0.90, 0.90), SIMD3(0.10, 0.56, 0.86), SIMD3(0.08, 0.30, 0.72), SIMD3(0.08, 0.16, 0.48)]
        case .aurora: [SIMD3(0.86, 1.00, 0.80), SIMD3(0.34, 0.95, 0.64), SIMD3(0.14, 0.66, 0.76), SIMD3(0.40, 0.30, 0.86), SIMD3(0.46, 0.16, 0.62)]
        case .candy: [SIMD3(1.00, 0.90, 0.96), SIMD3(1.00, 0.46, 0.76), SIMD3(0.72, 0.30, 0.92), SIMD3(0.40, 0.30, 0.86), SIMD3(0.20, 0.34, 0.76)]
        case .citrus: [SIMD3(1.00, 1.00, 0.76), SIMD3(0.80, 0.96, 0.30), SIMD3(0.30, 0.76, 0.36), SIMD3(0.10, 0.50, 0.40), SIMD3(0.06, 0.30, 0.36)]
        case .ember: [SIMD3(1.00, 0.94, 0.76), SIMD3(1.00, 0.56, 0.16), SIMD3(0.86, 0.24, 0.10), SIMD3(0.56, 0.10, 0.16), SIMD3(0.30, 0.06, 0.20)]
        case .prism: [SIMD3(1.00, 0.94, 0.70), SIMD3(1.00, 0.40, 0.50), SIMD3(0.64, 0.34, 1.00), SIMD3(0.20, 0.50, 1.00), SIMD3(0.16, 0.80, 0.62)]
        }
    }

    /// The stops for a darkness between 0 (light) and 1 (dark).
    func stops(darkness: Float) -> [SIMD4<Float>] {
        zip(light, dark).map { SIMD4(simd_mix($0, $1, SIMD3(repeating: darkness)), 1) }
    }
}
