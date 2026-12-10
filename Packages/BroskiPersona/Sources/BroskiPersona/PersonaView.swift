import MetalKit
import SwiftUI

/// Broski: a 3D head on a 2D body. Drop it into any SwiftUI layout on iPhone, iPad or Mac.
///
/// ```swift
/// @State var broski = PersonaEngine()
/// PersonaView(engine: broski)
/// Button("Wink") { broski.perform(.winkRight) }
/// ```
///
/// The view follows the system appearance (white canvas in light mode, black in dark mode).
/// With `interactive` on, Broski watches your pointer or finger, and reacts to taps:
/// tap the head for a playful reaction, tap elsewhere to make it look there, double-tap to wink.
public struct PersonaView: View {
    let engine: PersonaEngine
    var interactive: Bool
    var verticalBias: Double

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(engine: PersonaEngine, interactive: Bool = true, verticalBias: Double = 0) {
        self.engine = engine
        self.interactive = interactive
        self.verticalBias = verticalBias
    }

    public var body: some View {
        GeometryReader { geo in
            let layout = PersonaLayout(size: geo.size, verticalBias: verticalBias, character: engine.character)
            MetalPersona(engine: engine, dark: colorScheme == .dark, verticalBias: verticalBias)
                .contentShape(Rectangle())
                .modifier(PersonaInteractions(engine: engine, layout: layout, enabled: interactive))
        }
        .background(colorScheme == .dark ? Color.black : Color.white)
        .onAppear { engine.calm = reduceMotion }
        .onChange(of: reduceMotion) { _, calm in engine.calm = calm }
        .accessibilityElement()
        .accessibilityLabel(engine.character.title)
        .accessibilityValue(engine.isAsleep ? "Asleep" : "Awake")
        .accessibilityAddTraits(.isImage)
        .accessibilityActions {
            ForEach(PersonaGesture.allCases) { g in
                Button(g.title) { engine.perform(g) }
            }
        }
    }
}

private struct PersonaInteractions: ViewModifier {
    let engine: PersonaEngine
    let layout: PersonaLayout
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let point): engine.attend(to: layout.lookTarget(for: point), source: .pointer)
                    case .ended: engine.attend(to: nil, source: .pointer)
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .local)
                        .onChanged { engine.attend(to: layout.lookTarget(for: $0.location), source: .pointer) }
                        .onEnded { _ in engine.attend(to: nil, source: .pointer) }
                )
                .gesture(
                    SpatialTapGesture(count: 2, coordinateSpace: .local)
                        .onEnded { tap in
                            engine.perform(tap.location.x < layout.headCenter.x ? .winkLeft : .winkRight)
                        }
                        .exclusively(before: SpatialTapGesture(count: 1, coordinateSpace: .local)
                            .onEnded { tap in react(to: tap.location) })
                )
                .onLongPressGesture(minimumDuration: 0.6) { engine.perform(.listen) }
        } else {
            content
        }
    }

    private func react(to point: CGPoint) {
        if layout.isOnHead(point), engine.character.isPiece {
            // Like the Cody app: tap to hop the head, tap again mid-air to spin it.
            engine.boop()
        } else if layout.isOnHead(point) {
            // Boop: pick a playful reaction.
            engine.perform([.smile, .squint, .tilt, .surprised].randomElement()!)
        } else {
            engine.attend(to: layout.lookTarget(for: point), source: .pointer)
            engine.perform(.blink)
        }
    }
}

// MARK: - MTKView bridge

#if os(macOS)
private typealias Representable = NSViewRepresentable
#else
private typealias Representable = UIViewRepresentable
#endif

private struct MetalPersona: Representable {
    let engine: PersonaEngine
    let dark: Bool
    let verticalBias: Double

    final class Coordinator {
        var renderer: PersonaRenderer?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func makeView(_ context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float_stencil8
        view.sampleCount = PersonaRenderer.sampleCount
        view.preferredFramesPerSecond = 120
        view.clearColor = dark ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
                               : MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
        #if os(iOS)
        view.isOpaque = true
        view.isUserInteractionEnabled = false   // SwiftUI handles gestures
        #endif
        let renderer = PersonaRenderer(view: view, engine: engine)
        renderer?.darkTarget = dark ? 1 : 0
        renderer?.verticalBias = verticalBias
        context.coordinator.renderer = renderer
        view.delegate = renderer
        return view
    }

    private func update(_ context: Context) {
        context.coordinator.renderer?.darkTarget = dark ? 1 : 0
        context.coordinator.renderer?.verticalBias = verticalBias
    }

    #if os(macOS)
    func makeNSView(context: Context) -> MTKView { makeView(context) }
    func updateNSView(_ view: MTKView, context: Context) { update(context) }
    #else
    func makeUIView(context: Context) -> MTKView { makeView(context) }
    func updateUIView(_ view: MTKView, context: Context) { update(context) }
    #endif
}
