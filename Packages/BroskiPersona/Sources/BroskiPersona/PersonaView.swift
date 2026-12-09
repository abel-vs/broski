import MetalKit
import SwiftUI

/// Broski in portrait or full-body framing. Drop it into any SwiftUI layout on iPhone, iPad or Mac.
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
    var fullBody: Bool
    var figure: PersonaFigure
    private var figureInsets: SIMD2<Double>
    @State private var framing = PersonaFraming()

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(engine: PersonaEngine, interactive: Bool = true, verticalBias: Double = 0, fullBody: Bool = false,
                figure: PersonaFigure = .adam, fullBodyInsets: EdgeInsets = EdgeInsets()) {
        self.engine = engine
        self.interactive = interactive
        self.verticalBias = verticalBias
        self.fullBody = fullBody
        self.figure = figure
        self.figureInsets = SIMD2(fullBodyInsets.top, fullBodyInsets.bottom)
    }

    public var body: some View {
        GeometryReader { geo in
            MetalPersona(engine: engine, dark: colorScheme == .dark, verticalBias: verticalBias,
                         fullBody: fullBody, figure: figure, figureInsets: figureInsets, framing: framing,
                         reduceMotion: reduceMotion)
                .contentShape(Rectangle())
                .modifier(PersonaInteractions(engine: engine, size: geo.size, verticalBias: verticalBias,
                                              figure: figure, figureInsets: figureInsets, framing: framing,
                                              enabled: interactive))
        }
        .background(colorScheme == .dark ? Color.black : Color.white)
        .onAppear { engine.calm = reduceMotion }
        .onChange(of: reduceMotion) { _, calm in engine.calm = calm }
        .accessibilityElement()
        .accessibilityLabel("Broski")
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
    let size: CGSize
    let verticalBias: Double
    let figure: PersonaFigure
    let figureInsets: SIMD2<Double>
    let framing: PersonaFraming
    private var layout: PersonaLayout {
        PersonaLayout(size: size, verticalBias: verticalBias, framing: framing.progress, figureInsets: figureInsets,
                      morph: figure.morph)
    }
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
        if layout.isOnHead(point, headSize: engine.tuning.headSize) {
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

    let fullBody: Bool
    let figure: PersonaFigure
    let figureInsets: SIMD2<Double>
    let framing: PersonaFraming
    let reduceMotion: Bool

    final class Coordinator {
        var renderer: PersonaRenderer?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func makeView(_ context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        // Wide colour: a 10-bit surface tagged Display P3, so the shader's P3 palette is shown as
        // authored on every display (and colour-matched on non-P3 ones).
        view.colorPixelFormat = .bgr10a2Unorm
        #if os(macOS)
        view.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        #else
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        #endif
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = PersonaRenderer.sampleCount
        view.preferredFramesPerSecond = 120
        view.clearColor = dark ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
                               : MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
        #if os(iOS)
        view.isOpaque = true
        view.isUserInteractionEnabled = false   // SwiftUI handles gestures
        #endif
        framing.setFullBody(fullBody, animated: false)
        let renderer = PersonaRenderer(view: view, engine: engine, framing: framing)
        renderer?.darkTarget = dark ? 1 : 0
        renderer?.verticalBias = verticalBias
        renderer?.figureInsets = figureInsets
        renderer?.figure = figure
        renderer?.reduceMotion = reduceMotion
        renderer?.settleFigure()
        context.coordinator.renderer = renderer
        view.delegate = renderer
        return view
    }

    private func update(_ context: Context) {
        framing.setFullBody(fullBody, animated: !reduceMotion)
        context.coordinator.renderer?.darkTarget = dark ? 1 : 0
        context.coordinator.renderer?.verticalBias = verticalBias
        context.coordinator.renderer?.figureInsets = figureInsets
        context.coordinator.renderer?.figure = figure
        context.coordinator.renderer?.reduceMotion = reduceMotion
    }

    #if os(macOS)
    func makeNSView(context: Context) -> MTKView { makeView(context) }
    func updateNSView(_ view: MTKView, context: Context) { update(context) }
    #else
    func makeUIView(context: Context) -> MTKView { makeView(context) }
    func updateUIView(_ view: MTKView, context: Context) { update(context) }
    #endif
}
