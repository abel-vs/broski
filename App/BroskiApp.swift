import BroskiPersona
import SwiftUI

@main
struct BroskiApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var engine: PersonaEngine
    @State private var voice: VoiceAttention
    @State private var speech: PersonaVoice
    @State private var live: GPTLive

    init() {
        let engine = PersonaEngine()
        _engine = State(initialValue: engine)
        _voice = State(initialValue: VoiceAttention(engine: engine))
        let speech = PersonaVoice(engine: engine)
        _speech = State(initialValue: speech)
        _live = State(initialValue: GPTLive(voice: speech, engine: engine))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(engine: engine, voice: voice, speech: speech, live: live)
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { voice.stop(); speech.stop(); live.stop() }
        }
        #if os(macOS)
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified)
        .commands { GestureCommands(engine: engine) }
        #endif
    }
}

#if os(macOS)
/// Every gesture in the menu bar, with a single-key shortcut.
struct GestureCommands: Commands {
    let engine: PersonaEngine

    var body: some Commands {
        CommandMenu("Broski") {
            ForEach(PersonaGesture.allCases) { gesture in
                Button(gesture.title) { engine.perform(gesture) }
                    .keyboardShortcut(gesture.shortcut, modifiers: [])
            }
        }
    }
}
#endif

extension PersonaGesture {
    var shortcut: KeyEquivalent {
        switch self {
        case .blink: "b"
        case .doubleBlink: "d"
        case .winkLeft: "q"
        case .winkRight: "w"
        case .smile: "s"
        case .tilt: "t"
        case .nod: "n"
        case .shake: "h"
        case .lookAround: "l"
        case .surprised: "o"
        case .squint: "x"
        case .think: "k"
        case .listen: "e"
        case .sleep: "z"
        case .jump: "j"
        case .spin: "p"
        case .glow: "g"
        }
    }
}
