import BroskiPersona
import SwiftUI

struct ContentView: View {
    let engine: PersonaEngine
    let voice: VoiceAttention
    @State private var face: FaceAttention
    #if os(macOS)
    @State private var showTuning = true
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var mobilePanel: MobilePanel?
    @State private var chromeVisible = false
    @State private var hideTask: Task<Void, Never>?
    #endif
    @Environment(\.colorScheme) private var colorScheme
    /// "light", "dark", or "" to follow the system.
    @AppStorage("appearance") private var appearance = ""
    @AppStorage("showsFullBody") private var showsFullBody = false
    @AppStorage("figure") private var figure = PersonaFigure.adam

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
        .autoHidingTitleBar()
        .navigationTitle("")
        .preferredColorScheme(preferredScheme)
        .task { await playLaunchGesture() }
        #else
        // Touch the stage to reveal the viewing controls and the two drawer buttons.
        stage(verticalBias: -0.07, showsStatus: false)
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in revealChrome() })
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if chromeVisible {
                        TopControls(onInteract: revealChrome) {
                            appearanceButton
                            figureButton
                            framingButton
                            eyeContactButton
                            listeningButton
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if chromeVisible {
                        StatusPill(engine: engine, face: face, voice: voice)
                    }
                }
                .padding(.top, 4)
            }
            .overlay(alignment: .bottom) {
                if chromeVisible {
                    MobileChrome(engine: engine, panel: $mobilePanel,
                                 onInteract: revealChrome)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .sheet(item: sheetPanel, onDismiss: revealChrome) { panel in
                switch panel {
                case .controls:
                    TuningPanel(engine: engine)
                        .presentationDetents([.height(300)])
                        .presentationDragIndicator(.visible)
                        .presentationBackgroundInteraction(.enabled)
                case .actions:
                    ActionSheet(engine: engine, onInteract: revealChrome)
                }
            }
            .onChange(of: mobilePanel) { _, panel in
                if panel == nil { revealChrome() }
            }
            .preferredColorScheme(preferredScheme)
            .task { await playLaunchGesture() }
        #endif
    }

    private var stage: some View { stage(verticalBias: 0.01, showsStatus: true) }

    private func stage(verticalBias: Double, showsStatus: Bool) -> some View {
        GeometryReader { geometry in
            #if os(iOS)
            // Measure before extending the Metal surface under the system bars. Reserve the
            // two control rows even when they fade so revealing chrome never moves the figure.
            let insets = EdgeInsets(top: geometry.safeAreaInsets.top + 60, leading: 0,
                                    bottom: geometry.safeAreaInsets.bottom + 60, trailing: 0)
            #else
            let insets = EdgeInsets()
            #endif
            PersonaView(engine: engine, verticalBias: verticalBias, fullBody: showsFullBody,
                        figure: figure, fullBodyInsets: insets)
                .ignoresSafeArea()
                .overlay(alignment: .top) {
                    if showsStatus {
                        StatusPill(engine: engine, face: face, voice: voice)
                            .padding(.top, 8)
                    }
                }
        }
    }

    #if os(iOS)
    private var sheetPanel: Binding<MobilePanel?> {
        Binding {
            horizontalSizeClass == .regular && mobilePanel == .actions ? nil : mobilePanel
        } set: { value in
            if value != nil || horizontalSizeClass != .regular || mobilePanel != .actions {
                mobilePanel = value
            }
        }
    }

    /// Show the mobile controls and (re)start the idle timer that hides them.
    private func revealChrome() {
        if !chromeVisible {
            withAnimation(.spring(duration: 0.35, bounce: 0.15)) { chromeVisible = true }
        }
        hideTask?.cancel()
        hideTask = Task {
            // Longer while a drawer is open: you're browsing it.
            try? await Task.sleep(for: .seconds(4))
            // Sheets stay until you dismiss them; the corner buttons fade once they're closed.
            guard !Task.isCancelled, mobilePanel == nil else { return }
            withAnimation(.easeOut(duration: 0.3)) { chromeVisible = false }
        }
    }
    #endif

    /// Debug hook: `-BroskiGesture smile` on launch plays a gesture after a beat (handy for previews
    /// and screenshots).
    private func playLaunchGesture() async {
        #if DEBUG
        // Debug hook: `-BroskiAttend 1` turns on eye contact and listening at launch.
        #if os(iOS)
        if UserDefaults.standard.bool(forKey: "BroskiChrome") { revealChrome() }   // screenshots
        if UserDefaults.standard.bool(forKey: "BroskiActions") { mobilePanel = .actions; revealChrome() }
        if UserDefaults.standard.bool(forKey: "BroskiControls") { mobilePanel = .controls; revealChrome() }
        #endif
        if UserDefaults.standard.bool(forKey: "BroskiMorphDemo") {   // record the morph
            try? await Task.sleep(for: .seconds(1.5))
            figure = figure == .adam ? .eve : .adam
        }
        if UserDefaults.standard.bool(forKey: "BroskiAttend") {
            face.start()
            if !voice.isOn { voice.toggle() }
        }
        #endif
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

    #if os(macOS)
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .principal) {
            appearanceButton
            figureButton
            framingButton
            eyeContactButton
            listeningButton
        }
        ToolbarItem(placement: .primaryAction) { tuneButton }
    }
    #endif

    private var framingButton: some View {
        let label = showsFullBody ? "Show head" : "Show full body"
        return Button {
            showsFullBody.toggle()
        } label: {
            Label(label, systemImage: showsFullBody ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                .contentTransition(.symbolEffect(.replace))
        }
        .accessibilityValue(showsFullBody ? "Full body" : "Head")
        .help(label)
    }

    /// Adam or Eve: both wear the same head.
    private var figureButton: some View {
        let next: PersonaFigure = figure == .adam ? .eve : .adam
        return Button {
            figure = next
        } label: {
            Label(figure.title, systemImage: figure == .adam ? "figure.stand" : "figure.stand.dress")
                .contentTransition(.symbolEffect(.replace))
        }
        .accessibilityLabel("Figure")
        .accessibilityValue(figure.title)
        .help("Switch to \(next.title)")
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

    #if os(macOS)
    private var tuneButton: some View {
        Button {
            showTuning.toggle()
        } label: {
            Label(showTuning ? "Hide controls" : "Show controls", systemImage: "sidebar.trailing")
        }
        .help("Show or hide head controls")
    }
    #endif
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
