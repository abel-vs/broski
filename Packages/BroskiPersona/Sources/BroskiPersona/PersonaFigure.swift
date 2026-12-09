import Foundation

/// The body Broski wears. Both share the head. `scripts/make-body.py` makes Adam's mesh and
/// Eve as the same mesh reshaped (same vertices, same order), so switching morphs between them.
public enum PersonaFigure: String, CaseIterable, Identifiable, Sendable {
    case adam
    case eve

    public var id: Self { self }

    public var title: String {
        switch self {
        case .adam: "Adam"
        case .eve: "Eve"
        }
    }

    /// The USDZ in the package resources.
    var resource: String { title }

    /// Where this figure sits on the Adam (0) to Eve (1) morph.
    var morph: Double { self == .eve ? 1 : 0 }

    /// Midpoint between crown and sole, in model units below the head origin, at any point
    /// of the morph.
    static func center(morph: Double) -> Double { adam.center + (eve.center - adam.center) * morph }

    /// Crown to sole plus headroom, at any point of the morph.
    static func span(morph: Double) -> Double { adam.span + (eve.span - adam.span) * morph }

    /// Midpoint between crown and sole, in model units below the head origin.
    var center: Double {
        switch self {
        case .adam: 3.86    // crown 0.62, sole -8.34
        case .eve: 3.62     // crown 0.62, sole -7.86 (94% below the neck)
        }
    }

    /// Crown to sole plus a little headroom for turns and the perspective of the toes.
    var span: Double {
        switch self {
        case .adam: 9.2
        case .eve: 8.75
        }
    }
}
