import BroskiPersona
import SwiftUI

struct ContentView: View {
    let engine: PersonaEngine
    let voice: VoiceAttention
    @State private var face: FaceAttention
    let speech: PersonaVoice
    let live: GPTLive
    @State private var showTalk = false
    @State private var line = ""
    #if os(macOS)
    @State private var showTuning = true
    #else
    @State private var showTuning = false
    #endif
    @Environment(\.colorScheme) private var colorScheme
    /// "light", "dark", or "" to follow the system.
    @AppStorage("appearance") private var appearance = ""
    /// Who is on stage, and how it's drawn. `-BroskiCharacter pawn` / `-BroskiStyle classic` on launch
    /// set them once (see `applyLaunchArguments`); they're stored under other keys because launch
    /// arguments shadow UserDefaults, which would pin the pickers to the launch value.
    @AppStorage("character") private var character = PersonaCharacter.broski.rawValue
    @AppStorage("style") private var style = PersonaStyle.gradient.rawValue
    @AppStorage("palette") private var palette = PersonaPalette.sunset.rawValue
    /// Classic style: coloured lights glowing in the head, fading down the body. `-BroskiGlow YES`.
    @AppStorage("headGlow") private var headGlow = false
    /// Comic outline over either style. `-BroskiComic YES` (or the old `-BroskiStyle comic`).
    @AppStorage("comic") private var comic = false

    init(engine: PersonaEngine, voice: VoiceAttention, speech: PersonaVoice, live: GPTLive) {
        self.speech = speech
        self.live = live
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
            .onAppear {
                applyLaunchArguments()
                engine.character = PersonaCharacter(rawValue: character) ?? .broski
            }
            .onChange(of: character) { _, name in engine.character = PersonaCharacter(rawValue: name) ?? .broski }
            .onAppear {
                // Comic used to be a style of its own: it's now a toggle over the gradient look.
                if style == "comic" { style = PersonaStyle.gradient.rawValue; comic = true }
                engine.style = PersonaStyle(rawValue: style) ?? .gradient
                engine.comic = comic
            }
            .onChange(of: comic) { _, on in engine.comic = on }
            .onChange(of: style) { _, name in engine.style = PersonaStyle(rawValue: name) ?? .gradient }
            .onAppear { engine.palette = PersonaPalette(rawValue: palette) ?? .sunset }
            .onChange(of: palette) { _, name in engine.palette = PersonaPalette(rawValue: name) ?? .sunset }
            .onAppear { engine.headGlow = headGlow }
            .onChange(of: headGlow) { _, on in engine.headGlow = on }
            // The Head glow state (gesture, shortcut G) changes the engine directly: keep the menu in step.
            .onChange(of: engine.headGlow) { _, on in if headGlow != on { headGlow = on } }
            .onChange(of: engine.style) { _, s in if style != s.rawValue { style = s.rawValue } }
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                StatusPill(engine: engine, face: face, voice: voice, live: live)
                    .padding(.top, 8)
            }
            .overlay(alignment: .bottom) {
                LiveCaption(live: live)
                    .padding(.bottom, 24)
            }
    }

    private func applyLaunchArguments() {
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        if let name = arguments["BroskiCharacter"] as? String, PersonaCharacter(rawValue: name) != nil { character = name }
        if let name = arguments["BroskiStyle"] as? String {
            if name == "comic" { style = PersonaStyle.gradient.rawValue; comic = true }
            else if PersonaStyle(rawValue: name) != nil { style = name }
        }
        if let on = arguments["BroskiComic"] as? String { comic = ["YES", "1", "true"].contains(on) }
        if let name = arguments["BroskiPalette"] as? String, PersonaPalette(rawValue: name) != nil { palette = name }
        if let glow = arguments["BroskiGlow"] as? String { headGlow = ["YES", "1", "true"].contains(glow) }
    }

    /// Debug hooks: `-BroskiGesture smile` on launch plays a gesture after a beat (handy for previews
    /// and screenshots).
    private func playLaunchGesture() async {
        // `-BroskiLive YES` starts a GPT Live call after a beat.
        // `-BroskiMuted YES` starts it with the microphone muted (sends silence; handy for testing).
        if UserDefaults.standard.bool(forKey: "BroskiLive") {
            try? await Task.sleep(for: .seconds(1.0))
            if UserDefaults.standard.bool(forKey: "BroskiMuted") { live.isMuted = true }
            live.start()
        }
        // `-BroskiSay "Hello there"` speaks a line after a beat.
        if let text = UserDefaults.standard.string(forKey: "BroskiSay") {
            try? await Task.sleep(for: .seconds(1.2))
            speech.say(text)
        }
        // `-BroskiLook 0,-1` holds the gaze on a point (-1…1, +y up), like the joystick.
        if let look = UserDefaults.standard.string(forKey: "BroskiLook") {
            let xy = look.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if xy.count == 2 { engine.attend(to: SIMD2(xy[0], xy[1]), source: .joystick) }
        }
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
            characterMenu
            appearanceButton
            eyeContactButton
            listeningButton
            talkButton
            liveButton
        }
        ToolbarItem(placement: .primaryAction) { tuneButton }
        #else
        ToolbarItemGroup(placement: .topBarLeading) {
            appearanceButton
            characterMenu
        }
        ToolbarItemGroup(placement: .primaryAction) {
            liveButton
            talkButton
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

    private var characterMenu: some View {
        Menu {
            Picker("Character", selection: $character) {
                ForEach(PersonaCharacter.allCases) { c in
                    Text(c.title).tag(c.rawValue)
                }
            }
            Picker("Style", selection: $style) {
                ForEach(PersonaStyle.allCases) { s in
                    Text(s.title).tag(s.rawValue)
                }
            }
            Toggle("Comic outline", isOn: $comic)
            if style == PersonaStyle.classic.rawValue {
                Toggle("Head glow", isOn: $headGlow)
            } else {
                Picker("Gradient", selection: $palette) {
                    ForEach(PersonaPalette.allCases) { p in
                        Text(p.title).tag(p.rawValue)
                    }
                }
            }
        } label: {
            Label("Character and style", systemImage: "person.crop.circle")
        }
        .help("Choose who is on stage and how they're drawn")
    }

    private var liveButton: some View {
        Button {
            if live.isOn {
                live.stop()
            } else {
                // The call listens itself (with echo cancellation); a second mic engine for the ear
                // fights it for the audio hardware.
                if voice.isOn { voice.stop() }
                live.start()
            }
        } label: {
            Label(live.isOn ? "End live call" : "Live call",
                  systemImage: live.isOn ? "phone.down.fill" : "phone.fill")
                .foregroundStyle(live.isOn ? Color.red : Color.primary)
        }
        .help(live.isOn ? "End the GPT Live call" : "Talk with it live (GPT Live)")
    }

    private var talkButton: some View {
        Button {
            showTalk.toggle()
        } label: {
            Label("Talk", systemImage: engine.isSpeaking ? "waveform" : "text.bubble")
                .symbolEffect(.variableColor.iterative, isActive: engine.isSpeaking)
                .foregroundStyle(engine.isSpeaking ? Color.accentColor : Color.primary)
        }
        .help("Make it talk")
        .popover(isPresented: $showTalk) { talkPanel }
    }

    private static let sampleLines = [
        "Hey! Ready for a game? I've been practicing my openings all week.",
        "Ooh, nice move. I did not see that coming. Let me think about this one.",
        "Check! Just kidding. Or am I? You should probably look again.",
    ]

    private var talkPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Say something").font(.headline)
            TextField("Type a line…", text: $line, axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(.roundedBorder)
                .onSubmit(speakLine)
            HStack {
                Button("Speak", action: speakLine)
                    .buttonStyle(.borderedProminent)
                    .disabled(line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Stop") { speech.stop() }
                    .disabled(!engine.isSpeaking)
            }
            Divider()
            ForEach(Self.sampleLines, id: \.self) { sample in
                Button {
                    speech.say(sample)
                } label: {
                    Text(sample).frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding()
        .frame(minWidth: 300, idealWidth: 340)
        .presentationCompactAdaptation(.popover)
    }

    private func speakLine() {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if live.status == .live {
            // On a live call, a typed line is something you said: it answers out loud.
            live.cue("The user typed: \"\(text)\". Reply out loud, briefly.")
            line = ""
        } else {
            speech.say(text)
        }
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
    let live: GPTLive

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
        switch live.status {
        case .connecting: return ("Connecting to GPT Live…", "phone.arrow.up.right")
        case .failed(let message): return (message, "exclamationmark.triangle")
        case .live where live.micUnavailable: return ("Live, but no microphone access", "mic.slash")
        case .live: return (live.isMuted ? "Live (muted)" : "Live: talk to me", "waveform")
        case .off: break
        }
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

/// The persona's words during a live call, as a caption.
private struct LiveCaption: View {
    let live: GPTLive

    var body: some View {
        if live.status == .live, !live.transcript.isEmpty {
            Text(live.transcript)
                .font(.callout)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                .padding(.horizontal, 24)
                .frame(maxWidth: 520)
                .transition(.opacity)
                .animation(.easeOut(duration: 0.2), value: live.transcript)
        }
    }
}

