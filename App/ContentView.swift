import BroskiPersona
import SwiftUI

struct ContentView: View {
    let engine: PersonaEngine
    let voice: VoiceAttention
    @State private var face: FaceAttention
    #if os(macOS)
    @State private var showTuning = true
    #else
    @State private var showTuning = false
    #endif
    @Environment(\.colorScheme) private var colorScheme
    /// "light", "dark", or "" to follow the system.
    @AppStorage("appearance") private var appearance = ""

    init(engine: PersonaEngine, voice: VoiceAttention) {
        self.voice = voice
        self.engine = engine
        _face = State(initialValue: FaceAttention(engine: engine))
    }

    var body: some View {
        #if os(macOS)
        // Mac: actions in the sidebar, Broski centre stage, head controls in the inspector.
        NavigationSplitView {
            GestureSidebar(engine: engine)
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            // Toolbar on the detail column so its principal items centre over Broski.
            stage
                .toolbar { toolbar }
        }
        // On the split view (not the detail) so the inspector is a full-height trailing column.
        .inspector(isPresented: $showTuning) {
            TuningPanel(engine: engine)
                .scrollContentBackground(.hidden)
                .background {
                    Color(nsColor: .windowBackgroundColor)
                        .overlay { Color.primary.opacity(0.075) }
                        .overlay(alignment: .leading) { Divider() }
                        .ignoresSafeArea(.container, edges: .top)
                }
                .inspectorColumnWidth(min: 260, ideal: 300, max: 360)
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .navigationTitle("")
        .preferredColorScheme(preferredScheme)
        .task { await playLaunchGesture() }
        #else
        NavigationStack {
            stage
                .safeAreaInset(edge: .bottom) {
                    GestureBar(engine: engine)
                }
                .toolbar { toolbar }
                .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                .navigationBarTitleDisplayMode(.inline)
                .inspector(isPresented: $showTuning) {
                    TuningPanel(engine: engine)
                        .inspectorColumnWidth(min: 260, ideal: 300, max: 360)
                        .presentationDetents([.medium, .large])
                        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                }
        }
        .preferredColorScheme(preferredScheme)
        .task { await playLaunchGesture() }
        #endif
    }

    private var stage: some View {
        PersonaView(engine: engine, verticalBias: 0.01)
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                StatusPill(engine: engine, face: face, voice: voice)
                    .padding(.top, 8)
            }
    }

    /// Debug hook: `-BroskiGesture smile` on launch plays a gesture after a beat (handy for previews
    /// and screenshots).
    private func playLaunchGesture() async {
        guard let name = UserDefaults.standard.string(forKey: "BroskiGesture"),
              let gesture = PersonaGesture(rawValue: name) else { return }
        try? await Task.sleep(for: .seconds(1.5))
        engine.perform(gesture)
    }

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        #if os(macOS)
        // Appearance and eye contact sit in the middle of the toolbar.
        ToolbarItemGroup(placement: .principal) {
            appearanceButton
            eyeContactButton
            listeningButton
        }
        ToolbarItem(placement: .primaryAction) { tuneButton }
        #else
        ToolbarItem(placement: .topBarLeading) { appearanceButton }
        ToolbarItemGroup(placement: .primaryAction) {
            eyeContactButton
            listeningButton
            tuneButton
        }
        #endif
    }

    private var appearanceButton: some View {
        Button {
            appearance = colorScheme == .dark ? "light" : "dark"
        } label: {
            Label(colorScheme == .dark ? "Light mode" : "Dark mode",
                  systemImage: colorScheme == .dark ? "sun.max" : "moon")
                .contentTransition(.symbolEffect(.replace))
        }
        .help("Switch between light and dark")
    }

    private var eyeContactButton: some View {
        Button {
            face.toggle()
        } label: {
            Label(face.isOn ? "Stop eye contact" : "Eye contact",
                  systemImage: face.isOn ? "eye.fill" : "eye")
                .foregroundStyle(face.isOn ? Color.accentColor : Color.primary)
        }
        .accessibilityValue(face.isOn ? "On" : "Off")
        .help("Let Broski find you with the camera and look at you")
    }

    private var listeningButton: some View {
        Button { voice.toggle() } label: {
            Label(voice.isOn ? "Stop listening" : "Listen to my voice", systemImage: "ear")
                .foregroundStyle(voice.isOn ? Color.accentColor : Color.primary)
        }
        .accessibilityValue(voice.isOn ? "On" : "Off")
        .help(voice.isOn ? "Stop listening" : "React to the volume and rhythm of your voice")
    }

    private var tuneButton: some View {
        Button {
            showTuning.toggle()
        } label: {
            #if os(macOS)
            Label(showTuning ? "Hide controls" : "Show controls", systemImage: "sidebar.trailing")
            #else
            Label("Controls", systemImage: "slider.horizontal.3")
            #endif
        }
        .help("Show or hide head controls")
    }
}

/// Small, transient status: what Broski is paying attention to.
private struct StatusPill: View {
    let engine: PersonaEngine
    let face: FaceAttention
    let voice: VoiceAttention

    var body: some View {
        if let text {
            Label(text.0, systemImage: text.1)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }

    private var text: (String, String)? {
        switch voice.status {
        case .denied: return ("Microphone access is off in Settings", "mic.slash")
        case .unavailable: return ("Microphone unavailable", "mic.slash")
        case .starting: return ("Starting microphone…", "ear")
        case .listening, .off: break
        }
        switch face.status {
        case .denied: return ("Camera access is off in Settings", "video.slash")
        case .unavailable: return ("No camera available", "video.slash")
        case .starting: return ("Looking for you…", "eye")
        case .watching: return ("Can't see you yet", "eye")
        case .sawYou: return ("Eye contact", "eye.fill")
        case .off: break
        }
        if engine.isAsleep { return ("Sleeping — tap to wake", "moon.zzz") }
        return voice.status == .listening ? ("Listening", "ear") : nil
    }
}
