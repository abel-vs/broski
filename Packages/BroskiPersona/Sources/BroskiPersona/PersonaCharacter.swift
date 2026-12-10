import simd

/// Who the persona is. Every character shares the same rig (springs, gestures, glowing eyes); only
/// the head mesh, the body silhouette and the eye shape change.
public enum PersonaCharacter: String, CaseIterable, Identifiable, Sendable {
    case broski
    case pawn
    case rook
    case knight
    case bishop
    case queen
    case king

    public var id: String { rawValue }

    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// The Cody chess pieces, as opposed to Broski himself.
    public var isPiece: Bool { self != .broski }

    var rig: CharacterRig {
        switch self {
        case .broski: .broski
        case .pawn: .pawn
        case .rook: .rook
        case .knight: .knight
        case .bishop: .bishop
        case .queen: .queen
        case .king: .king
        }
    }
}

/// The persona's base look. Every style works for every character.
public enum PersonaStyle: String, CaseIterable, Identifiable, Sendable {
    /// Broski's glowing gradient (blue glow in dark mode).
    case gradient
    /// A plain, lit chess piece: ivory in light mode, charcoal in dark mode, with glowing eyes
    /// (optionally the head glow). The comic outline (`PersonaEngine.comic`) works with either look.
    case classic

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .gradient: "Gradient"
        case .classic: "Classic"
        }
    }
}

/// One of a chess piece's eyes, in head object space: an upright pill on the surface facing `normal`.
struct PieceEye {
    let center: SIMD3<Float>
    let normal: SIMD3<Float>
    /// Half width, half height.
    let half: SIMD2<Float>
}

/// Geometry for one character, in two spaces: object units (the head mesh) and block units (the
/// persona block laid out by `PersonaLayout`, y down).
struct CharacterRig {
    /// USDZ resource holding the head mesh.
    let mesh: String
    /// Block units per object unit.
    let scale: Double
    /// Head origin (object 0,0,0) in block units, y down.
    let headY: Double
    /// Tap target around the head, in block units, centred `hitCenterY` object units above the origin.
    let hitRadius: SIMD2<Double>
    let hitCenterY: Double
    /// The head turns about this object-space point.
    let pivot: SIMD3<Float>
    /// Object-space point where the body joins the head; the body's top follows it on screen.
    let neck: SIMD3<Float>
    /// Whether turning the head drags the neck along (Broski). A piece's head turns in place in its
    /// collar, so only lifts and leans move the body.
    let neckFollowsTurn: Bool
    /// How far the collar's front rim dips below its top at the middle, in object units: the rim
    /// is drawn over the head as a smooth arc from silhouette edge to silhouette edge.
    let rimSag: Float
    /// The part of a piece's profile (object heights) that bends and stretches as the head moves.
    /// Below it the base stays planted; above it the collar rides along rigidly with the head.
    let stem: SIMD2<Float>
    /// Gradient centre y, gradient half height, face plane z (Broski), style (0 Broski, 1 chess piece).
    let shade: SIMD4<Float>
    /// Piece eyes, left then right. Empty for Broski, whose eyes are drawn on his face plane.
    let eyes: [PieceEye]
    /// The eyes are on the body rather than the head (the rook's face is on its tower, under the
    /// crown), so they're drawn in the 2D body pass and stay put when the head jumps or spins.
    let eyesOnBody: Bool
    /// Piece body: (height, radius) of the lathe profile in object units, from the base (y = 0)
    /// to the top, which sits at `neck`. Empty for Broski, whose body is drawn analytically.
    let profile: [SIMD2<Float>]
    /// The head's resting turn (the knight shows a three-quarter view).
    let restYaw: Float
    /// How much of the gaze's yaw, pitch and roll the head adds on top of the spine's bend: tall
    /// crowns tilt less so they stay seated in their collars.
    let turn: SIMD3<Float>
    /// `y`: how far (object units per radian of pitch) the spine tip drops as the piece looks down,
    /// exaggerating the forward bow so it reads front-on. `x` is unused: the sideways lean follows
    /// from the spine's length.
    let sway: SIMD2<Float>
    /// How far the whole spine leans into a sideways look (1 = the pawn's). Tall crowned pieces lean
    /// more and turn their heads less, so they move as one body instead of a head on a ring.
    var lean: Float = 1
    /// Classic head glow: centre height, radius (object units, head space) and vertical stretch of
    /// the drifting coloured lights.
    var glow = SIMD3<Float>(0, 0.5, 1)

    static let broski = CharacterRig(
        mesh: "Head",
        scale: 0.42 / 1.16,
        headY: -0.19,
        hitRadius: SIMD2(0.17, 0.42 * 0.55),
        hitCenterY: 0,
        pivot: SIMD3(0, -0.42, -0.05),
        neck: SIMD3(0, -0.20, 0.02),
        neckFollowsTurn: true,
        rimSag: 0,
        stem: .zero,
        shade: SIMD4(-0.03, 0.59, 0.36, 0),
        eyes: [],
        eyesOnBody: false,
        profile: [],
        restYaw: 0,
        turn: SIMD3(1, 1, 1),
        sway: .zero,
        glow: SIMD3(-0.03, 0.59, 1)
    )

    /// A Cody chess piece (chess repo: packages/content/blender/assets/avatar/<piece>.glb), imported
    /// with `bun piece <piece>`. Object units are the GLB's, centred on its Head node, which stands
    /// `headOffset` above the base. Every piece is drawn 0.86 blocks tall, base at +0.43.
    static func piece(mesh: String, headOffset: Float, headMin: SIMD3<Float>, headMax: SIMD3<Float>,
                      eyes: [PieceEye], profile: [SIMD2<Float>], stem: SIMD2<Float>, rimSag: Float,
                      turn: SIMD3<Float>, sway: SIMD2<Float>, ballHead: Bool, restYaw: Float,
                      eyesOnBody: Bool = false, lean: Float = 1, glow: SIMD3<Float>? = nil) -> CharacterRig {
        let scale = 0.86 / Double(headOffset + headMax.y)
        let neckY = profile.last!.x - headOffset
        let center = (headMin + headMax) / 2, half = (headMax - headMin) / 2
        return CharacterRig(
            mesh: mesh,
            scale: scale,
            headY: 0.43 - Double(headOffset) * scale,
            hitRadius: SIMD2(Double(max(half.x, half.z)), Double(half.y)) * scale * 1.1,
            hitCenterY: Double(center.y),
            pivot: ballHead ? .zero : SIMD3(0, neckY, 0),   // a ball spins in place; crowns rock on the collar
            neck: SIMD3(0, neckY, 0),
            neckFollowsTurn: false,
            rimSag: rimSag,
            stem: stem,
            shade: SIMD4(center.y, half.y, 0, 1),
            eyes: eyes,
            eyesOnBody: eyesOnBody,
            profile: profile,
            restYaw: restYaw,
            turn: turn,
            sway: sway,
            lean: lean,
            glow: glow ?? SIMD3(center.y, half.y, 1)
        )
    }

    // MARK: Pieces (generated from `bun piece <name>`)

    static let pawn = piece(
        mesh: "Pawn", headOffset: 1.85005,
        headMin: SIMD3(-0.48711, -0.48711, -0.48711), headMax: SIMD3(0.48711, 0.48711, 0.48711),
        eyes: [
            PieceEye(center: SIMD3(-0.10344, 0.02821, 0.47017), normal: SIMD3(0.00000, 0.00000, 1.00000), half: SIMD2(0.03866, 0.09665)),
            PieceEye(center: SIMD3(0.10344, 0.02821, 0.47017), normal: SIMD3(0.00000, 0.00000, 1.00000), half: SIMD2(0.03866, 0.09665)),
        ],
        profile: [
            SIMD2(0.00000, 0.55800), SIMD2(0.00500, 0.58359), SIMD2(0.01500, 0.59539),
            SIMD2(0.02500, 0.59904), SIMD2(0.14000, 0.59891), SIMD2(0.15500, 0.58629),
            SIMD2(0.16000, 0.53873), SIMD2(0.16500, 0.53243), SIMD2(0.17500, 0.53145),
            SIMD2(0.18500, 0.54217), SIMD2(0.19000, 0.56532), SIMD2(0.20000, 0.58180),
            SIMD2(0.21500, 0.58869), SIMD2(0.24000, 0.58692), SIMD2(0.26500, 0.57799),
            SIMD2(0.38500, 0.50610), SIMD2(0.44000, 0.48365), SIMD2(0.50500, 0.47084),
            SIMD2(0.55000, 0.48020), SIMD2(0.56000, 0.47727), SIMD2(0.74000, 0.35849),
            SIMD2(0.81500, 0.31811), SIMD2(0.89500, 0.28210), SIMD2(1.02500, 0.23906),
            SIMD2(1.15000, 0.21583), SIMD2(1.25000, 0.21001), SIMD2(1.31000, 0.21393),
            SIMD2(1.34000, 0.22604), SIMD2(1.35500, 0.24773), SIMD2(1.37500, 0.31888),
            SIMD2(1.39000, 0.35031), SIMD2(1.42500, 0.39349), SIMD2(1.45500, 0.41654),
            SIMD2(1.47000, 0.42091), SIMD2(1.49500, 0.41588), SIMD2(1.52500, 0.40040),
            SIMD2(1.55000, 0.37831),
        ],
        stem: SIMD2(0.56, 1.34), rimSag: 0.035,
        turn: SIMD3(1, 1, 1), sway: SIMD2(0.09, 0.1),
        ballHead: true, restYaw: 0
    )

    static let rook = piece(
        mesh: "Rook", headOffset: 2.31680,
        headMin: SIMD3(-0.61856, 0.00077, -0.61856), headMax: SIMD3(0.61856, 0.47745, 0.61856),
        eyes: [
            PieceEye(center: SIMD3(-0.15650, -0.43299, 0.40349), normal: SIMD3(-0.36162, 0.00000, 0.93233), half: SIMD2(0.03900, 0.09665)),
            PieceEye(center: SIMD3(0.15650, -0.43299, 0.40349), normal: SIMD3(0.36162, 0.00000, 0.93233), half: SIMD2(0.03900, 0.09665)),
        ],
        profile: [
            SIMD2(0.00000, 0.69750), SIMD2(0.00500, 0.72729), SIMD2(0.01000, 0.73609),
            SIMD2(0.03000, 0.74865), SIMD2(0.17500, 0.74864), SIMD2(0.18500, 0.74370),
            SIMD2(0.19500, 0.73064), SIMD2(0.20000, 0.67342), SIMD2(0.20500, 0.66637),
            SIMD2(0.21500, 0.66378), SIMD2(0.22500, 0.66750), SIMD2(0.23000, 0.67490),
            SIMD2(0.24000, 0.71319), SIMD2(0.25000, 0.72726), SIMD2(0.26500, 0.73546),
            SIMD2(0.29500, 0.73508), SIMD2(0.33000, 0.72323), SIMD2(0.48000, 0.63314),
            SIMD2(0.55000, 0.60457), SIMD2(0.63500, 0.58839), SIMD2(0.69000, 0.60002),
            SIMD2(0.71000, 0.59054), SIMD2(0.81000, 0.55990), SIMD2(0.90500, 0.53430),
            SIMD2(1.10000, 0.49316), SIMD2(1.29500, 0.46619), SIMD2(1.50000, 0.44996),
            SIMD2(2.01000, 0.42775), SIMD2(2.09000, 0.42806), SIMD2(2.16000, 0.43479),
            SIMD2(2.17500, 0.44745), SIMD2(2.19500, 0.49623), SIMD2(2.21500, 0.50917),
            SIMD2(2.24500, 0.51000), SIMD2(2.27000, 0.54684), SIMD2(2.29500, 0.56250),
            SIMD2(2.31500, 0.56250),
        ],
        stem: SIMD2(0.71, 1.70), rimSag: 0.02,
        turn: SIMD3(1, 0, 0), sway: SIMD2(0.09, 0.1),   // the crown only turns; any nod would open the seam
        ballHead: false, restYaw: 0, eyesOnBody: true,  // the face is on the tower; the crown (`bun piece rook cap`) is the head
        glow: SIMD3(-0.2, 0.68, 1.45)                   // from the crown's top down past the eyes on the tower
    )

    static let knight = piece(
        mesh: "Knight", headOffset: 1.01348,
        headMin: SIMD3(-0.97781, -0.29670, -0.58875), headMax: SIMD3(0.78226, 2.17748, 0.58875),
        eyes: [
            PieceEye(center: SIMD3(-0.29896, 1.39516, -0.48831), normal: SIMD3(0.00000, 0.00000, -1.00000), half: SIMD2(0.03866, 0.09665)),
            PieceEye(center: SIMD3(-0.29896, 1.39516, 0.48831), normal: SIMD3(-0.00000, 0.00000, 1.00000), half: SIMD2(0.03866, 0.09665)),
        ],
        profile: [
            SIMD2(0.00000, 0.69750), SIMD2(0.00500, 0.72729), SIMD2(0.01000, 0.73609),
            SIMD2(0.03000, 0.74865), SIMD2(0.17500, 0.74864), SIMD2(0.18500, 0.74370),
            SIMD2(0.19500, 0.73064), SIMD2(0.20000, 0.67342), SIMD2(0.20500, 0.66637),
            SIMD2(0.21500, 0.66378), SIMD2(0.22500, 0.66750), SIMD2(0.23000, 0.67490),
            SIMD2(0.24000, 0.71319), SIMD2(0.25000, 0.72726), SIMD2(0.26500, 0.73546),
            SIMD2(0.29500, 0.73508), SIMD2(0.33000, 0.72323), SIMD2(0.48000, 0.63314),
            SIMD2(0.55000, 0.60457), SIMD2(0.63500, 0.58839), SIMD2(0.69000, 0.60002),
            SIMD2(0.71500, 0.58915),
        ],
        stem: SIMD2(0.48, 0.7), rimSag: 0.0,
        turn: SIMD3(0.6, 0.4, 0.4), sway: SIMD2(0.03, 0.04),
        ballHead: false, restYaw: 0.3
    )

    static let bishop = piece(
        mesh: "Bishop", headOffset: 2.23962,
        headMin: SIMD3(-0.43239, -0.01315, -0.43239), headMax: SIMD3(0.43239, 1.18420, 0.43239),
        eyes: [
            PieceEye(center: SIMD3(-0.15854, 0.22325, 0.39634), normal: SIMD3(-0.37139, 0.00000, 0.92848), half: SIMD2(0.03906, 0.09665)),
            PieceEye(center: SIMD3(0.15854, 0.22325, 0.39634), normal: SIMD3(0.37139, 0.00000, 0.92848), half: SIMD2(0.03906, 0.09665)),
        ],
        profile: [
            SIMD2(0.00000, 0.69750), SIMD2(0.00500, 0.72729), SIMD2(0.01000, 0.73609),
            SIMD2(0.03000, 0.74865), SIMD2(0.17500, 0.74864), SIMD2(0.18500, 0.74370),
            SIMD2(0.19500, 0.73064), SIMD2(0.20000, 0.67342), SIMD2(0.20500, 0.66637),
            SIMD2(0.21500, 0.66378), SIMD2(0.22500, 0.66750), SIMD2(0.23000, 0.67490),
            SIMD2(0.24000, 0.71319), SIMD2(0.25000, 0.72726), SIMD2(0.26500, 0.73546),
            SIMD2(0.29500, 0.73508), SIMD2(0.33000, 0.72323), SIMD2(0.48000, 0.63314),
            SIMD2(0.54500, 0.60640), SIMD2(0.63000, 0.58861), SIMD2(0.65500, 0.59065),
            SIMD2(0.68500, 0.60046), SIMD2(0.69500, 0.59887), SIMD2(0.85500, 0.50681),
            SIMD2(0.97500, 0.46215), SIMD2(1.10500, 0.42955), SIMD2(1.21000, 0.41029),
            SIMD2(1.58500, 0.36954), SIMD2(1.72000, 0.36153), SIMD2(1.93500, 0.36435),
            SIMD2(1.95500, 0.46224), SIMD2(1.97000, 0.49923), SIMD2(1.99000, 0.51603),
            SIMD2(2.01000, 0.52528), SIMD2(2.04500, 0.52780), SIMD2(2.07500, 0.51414),
            SIMD2(2.09500, 0.49257), SIMD2(2.12500, 0.40912), SIMD2(2.14000, 0.40260),
            SIMD2(2.16500, 0.42870), SIMD2(2.19000, 0.43483), SIMD2(2.21000, 0.43286),
            SIMD2(2.22500, 0.42203), SIMD2(2.24000, 0.40424), SIMD2(2.24500, 0.37341),
        ],
        stem: SIMD2(0.7, 1.94), rimSag: 0.03,
        turn: SIMD3(0.7, 0.35, 0), sway: SIMD2(0.09, 0.1),
        ballHead: false, restYaw: 0,
        lean: 1.6,                 // the spine carries the look; the crown rides it, square to the collar
        glow: SIMD3(0.36, 0.62, 1.35)   // the colours flow down to the collar
    )

    static let queen = piece(
        mesh: "Queen", headOffset: 2.56814,
        headMin: SIMD3(-0.58156, 0.00000, -0.58156), headMax: SIMD3(0.58156, 1.14028, 0.58156),
        eyes: [
            PieceEye(center: SIMD3(-0.17049, 0.28634, 0.42622), normal: SIMD3(-0.37139, 0.00000, 0.92848), half: SIMD2(0.03974, 0.09665)),
            PieceEye(center: SIMD3(0.17049, 0.28634, 0.42622), normal: SIMD3(0.37139, 0.00000, 0.92848), half: SIMD2(0.03974, 0.09665)),
        ],
        profile: [
            SIMD2(0.00000, 0.69750), SIMD2(0.00500, 0.72729), SIMD2(0.01000, 0.73609),
            SIMD2(0.03000, 0.74865), SIMD2(0.17500, 0.74864), SIMD2(0.18500, 0.74370),
            SIMD2(0.19500, 0.73064), SIMD2(0.20000, 0.67342), SIMD2(0.20500, 0.66637),
            SIMD2(0.21500, 0.66378), SIMD2(0.22500, 0.66750), SIMD2(0.23000, 0.67490),
            SIMD2(0.24000, 0.71319), SIMD2(0.25000, 0.72726), SIMD2(0.26500, 0.73546),
            SIMD2(0.29500, 0.73508), SIMD2(0.33000, 0.72323), SIMD2(0.48000, 0.63314),
            SIMD2(0.55000, 0.60457), SIMD2(0.63500, 0.58839), SIMD2(0.68500, 0.60046),
            SIMD2(0.69500, 0.59887), SIMD2(0.87500, 0.51372), SIMD2(0.96500, 0.48229),
            SIMD2(1.06500, 0.45373), SIMD2(1.22500, 0.41780), SIMD2(1.34500, 0.39786),
            SIMD2(1.52500, 0.37615), SIMD2(1.72500, 0.36128), SIMD2(1.98000, 0.35425),
            SIMD2(2.22500, 0.36345), SIMD2(2.23500, 0.44350), SIMD2(2.25000, 0.48591),
            SIMD2(2.26500, 0.51416), SIMD2(2.28000, 0.53199), SIMD2(2.30500, 0.54862),
            SIMD2(2.33000, 0.55674), SIMD2(2.35000, 0.55672), SIMD2(2.38000, 0.54654),
            SIMD2(2.40500, 0.52571), SIMD2(2.41500, 0.50203), SIMD2(2.43000, 0.43901),
            SIMD2(2.44500, 0.42166), SIMD2(2.45000, 0.42145), SIMD2(2.45500, 0.42785),
            SIMD2(2.46500, 0.45355), SIMD2(2.47500, 0.46727), SIMD2(2.50000, 0.47488),
            SIMD2(2.52500, 0.47298), SIMD2(2.54500, 0.46154), SIMD2(2.56500, 0.43772),
            SIMD2(2.58500, 0.37498),
        ],
        stem: SIMD2(0.7, 2.22), rimSag: 0.03,
        turn: SIMD3(0.7, 0.35, 0), sway: SIMD2(0.09, 0.1),
        ballHead: false, restYaw: 0,
        lean: 1.6,                 // the spine carries the look; the crown rides it, square to the collar
        glow: SIMD3(0.3, 0.66, 1.3)   // the colours flow down to the collar
    )

    static let king = piece(
        mesh: "King", headOffset: 2.59907,
        headMin: SIMD3(-0.56738, -0.01731, -0.56738), headMax: SIMD3(0.56738, 1.60093, 0.56738),
        eyes: [
            PieceEye(center: SIMD3(-0.16483, 0.28096, 0.43375), normal: SIMD3(-0.35522, 0.00000, 0.93478), half: SIMD2(0.03971, 0.09665)),
            PieceEye(center: SIMD3(0.16483, 0.28096, 0.43375), normal: SIMD3(0.35522, 0.00000, 0.93478), half: SIMD2(0.03971, 0.09665)),
        ],
        profile: [
            SIMD2(0.00000, 0.69750), SIMD2(0.00500, 0.72729), SIMD2(0.01000, 0.73609),
            SIMD2(0.03000, 0.74865), SIMD2(0.17500, 0.74864), SIMD2(0.18500, 0.74370),
            SIMD2(0.19500, 0.73064), SIMD2(0.20000, 0.67342), SIMD2(0.20500, 0.66637),
            SIMD2(0.21500, 0.66378), SIMD2(0.22500, 0.66750), SIMD2(0.23000, 0.67490),
            SIMD2(0.24000, 0.71319), SIMD2(0.25000, 0.72726), SIMD2(0.26500, 0.73546),
            SIMD2(0.29500, 0.73508), SIMD2(0.33000, 0.72323), SIMD2(0.48000, 0.63314),
            SIMD2(0.55000, 0.60457), SIMD2(0.63500, 0.58839), SIMD2(0.68500, 0.60046),
            SIMD2(0.69500, 0.59887), SIMD2(0.80500, 0.54281), SIMD2(0.87500, 0.51283),
            SIMD2(1.03000, 0.46648), SIMD2(1.22500, 0.42156), SIMD2(1.37000, 0.39521),
            SIMD2(1.52500, 0.37441), SIMD2(1.77000, 0.35382), SIMD2(2.05000, 0.34024),
            SIMD2(2.24000, 0.34518), SIMD2(2.26000, 0.43682), SIMD2(2.29000, 0.50300),
            SIMD2(2.30500, 0.52204), SIMD2(2.32500, 0.53633), SIMD2(2.34500, 0.54422),
            SIMD2(2.36500, 0.54602), SIMD2(2.40000, 0.53388), SIMD2(2.42500, 0.51400),
            SIMD2(2.43500, 0.49680), SIMD2(2.45000, 0.44163), SIMD2(2.46500, 0.42477),
            SIMD2(2.47500, 0.42880), SIMD2(2.49500, 0.45536), SIMD2(2.51500, 0.46343),
            SIMD2(2.55000, 0.46395), SIMD2(2.58000, 0.45253), SIMD2(2.59000, 0.44023),
            SIMD2(2.60000, 0.40673), SIMD2(2.61000, 0.32609),
        ],
        stem: SIMD2(0.7, 2.24), rimSag: 0.03,
        turn: SIMD3(0.7, 0.35, 0), sway: SIMD2(0.09, 0.1),
        ballHead: false, restYaw: 0,
        lean: 1.6,                 // the spine carries the look; the crown rides it, square to the collar
        glow: SIMD3(0.42, 0.66, 1.45)   // the colours flow down to the collar
    )

}
