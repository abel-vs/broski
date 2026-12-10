import Foundation

/// Turns the Decisions API's running verdicts on a GPT Live conversation into persona gestures.
///
/// GPT Live forwards each transcript delta (what the persona says, and what it hears you say) to the
/// Decisions API with one multiple-choice question: which reaction fits the words just spoken. The
/// answers come back on the live socket as `decision.event`s, one per delta, possibly merged or out
/// of order. Most should be "none"; this keeps the confident ones that are still fresh and spaces
/// them out so the persona emotes like a person, not a slot machine.
struct ReactionDirector {
    /// One trigger for the persona's own words, one for the user's.
    static var triggers: [[String: Any]] {
        [
            trigger(on: "session.output_transcript.delta", choices: speakingChoices, instructions: """
                You direct the facial expression and head movement of a cartoon chess-piece character \
                while it speaks. Judge ONLY the newest few words it just said, in the light of the \
                conversation. Answer "none" most of the time: pick a reaction only when those words \
                clearly call for it right now, the way an expressive person would emote at that \
                exact moment. Laughter or a joke is "smile"; pondering or "hmm" is "think".
                """),
            trigger(on: "session.input_transcript.delta", choices: listeningChoices, instructions: """
                You direct the facial expression of a cartoon chess-piece character while it listens \
                to the user. Judge ONLY the newest words the user just said. Answer "none" most of \
                the time: react only when those words clearly call for it right now.
                """),
        ]
    }

    private static let speakingChoices: [(String, String)] = [
        ("none", "No change; keep talking naturally. The usual answer."),
        ("smile", "Happy, amused, laughing, joking, warm or proud."),
        ("surprised", "Amazed, wow, unexpected or astonishing news."),
        ("think", "Pondering, unsure, weighing options, 'hmm', 'let me think'."),
        ("nod", "Agreeing, confirming, 'yes', 'exactly', 'right'."),
        ("shake", "Disagreeing, denying, 'no', 'nope', 'not really'."),
        ("lookAround", "Looking for something, curious about the surroundings, 'where is it'."),
        ("jump", "Bursting with excitement or celebrating: 'yes!', 'let's go!', a win."),
        ("spin", "Giddy delight or showing off, a big flourish. Rare."),
        ("sleep", "Saying goodnight, going to bed, too tired to go on. Very rare."),
    ]

    private static let listeningChoices: [(String, String)] = [
        ("none", "No change; keep listening. The usual answer."),
        ("listen", "The user is explaining something important or personal: lean in."),
        ("smile", "The user jokes, laughs, compliments or shares good news."),
        ("surprised", "The user says something astonishing or unexpected."),
        ("think", "The user asks a hard question or a puzzle."),
        ("nod", "The user makes a point worth agreeing with."),
    ]

    private static func trigger(on event: String, choices: [(String, String)], instructions: String) -> [String: Any] {
        [
            "type": "decisions",
            "event_type": event,
            "decisions": ["questions": [[
                "type": "choice",
                "name": "reaction",
                "instructions": instructions,
                "choices": choices.map { ["value": $0.0, "description": $0.1] },
            ]]],
        ]
    }

    /// When each transcript delta arrived, by event id, so late verdicts can be dropped.
    private var sources: [String: Date] = [:]
    private var lastAny = Date.distantPast
    private var lastBy: [PersonaGesture: Date] = [:]

    mutating func noteSource(_ id: String?) {
        guard let id else { return }
        sources[id] = Date()
        if sources.count > 400 {
            let cutoff = Date().addingTimeInterval(-10)
            sources = sources.filter { $0.value > cutoff }
        }
    }

    /// The gesture to play for a `decision.event`, if any.
    mutating func reaction(for event: [String: Any]) -> PersonaGesture? {
        guard let inner = event["event"] as? [String: Any], inner["type"] as? String == "decision.completed",
              let decision = inner["decision"] as? [String: Any],
              let answers = decision["answers"] as? [[String: Any]],
              let answer = answers.first(where: { $0["name"] as? String == "reaction" }),
              let choice = answer["choice"] as? String, choice != "none",
              let gesture = PersonaGesture(rawValue: choice)
        else { return nil }

        // Confident enough? It's already the top pick; these floors drop the coin flips. (Big moves
        // spread their probability across similar words, so a lower share still means a clear pick.)
        let probability = (answer["probabilities"] as? [[String: Any]])?
            .first { $0["value"] as? String == choice }?["probability"] as? Double ?? 0
        let needed: Double = switch gesture {
        case .sleep: 0.45
        case .jump, .spin: 0.2
        default: 0.35
        }
        guard probability >= needed else { return nil }

        // Fresh? The words it reacts to should still be in the air.
        let now = Date()
        if let source = event["source_event_id"] as? String, let at = sources[source],
           now.timeIntervalSince(at) > 2.0 { return nil }

        // Spaced out: a beat between any two reactions, longer before repeating one, and the big
        // moves rarely.
        let repeatGap: TimeInterval = switch gesture {
        case .jump, .spin: 8
        case .sleep: 30
        default: 3.5
        }
        guard now.timeIntervalSince(lastAny) > 1.4,
              now.timeIntervalSince(lastBy[gesture] ?? .distantPast) > repeatGap
        else { return nil }
        lastAny = now
        lastBy[gesture] = now
        return gesture
    }
}
