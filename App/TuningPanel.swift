import BroskiPersona
import SwiftUI

/// Live rig controls, mirroring the original Rive inspector: one joystick driving head and body,
/// plus the eye and glow inputs.
struct TuningPanel: View {
    @Bindable var engine: PersonaEngine

    var body: some View {
        Form {
            Section("Joystick") {
                Joystick { point in
                    engine.attend(to: point, source: .joystick)
                } onRelease: {
                    engine.attend(to: nil, source: .joystick)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            Section("Eyes") {
                slider("lEyeBlink", $engine.tuning.lEyeBlink)
                slider("rEyeBlink", $engine.tuning.rEyeBlink)
                slider("smileEyes", $engine.tuning.smileEyes)
            }

            Section("Glow") {
                slider("glow", $engine.tuning.glow)
                slider("glowWidth", $engine.tuning.glowWidth)
            }

            Section("Render") {
                slider("shading", $engine.tuning.shading)
                slider("perspective", $engine.tuning.perspective, in: 400...4000, scale: 1)
                slider("size", $engine.tuning.headSize, in: 0.7...1.3, scale: 100)
            }

            Section {
                Button("Reset", role: .destructive) { engine.tuning = PersonaTuning() }
                    .disabled(engine.tuning == PersonaTuning())
            }
        }
        .formStyle(.grouped)
    }

    private func slider(_ name: String, _ value: Binding<Double>, in range: ClosedRange<Double> = 0...1,
                        scale: Double = 100) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).font(.callout.monospaced())
                Spacer()
                Text("\(Int((value.wrappedValue * scale).rounded()))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Slider(value: value, in: range)
                .accessibilityLabel(name)
        }
    }
}

/// A square pad with a knob that springs back to centre on release, like the Rive joystick.
struct Joystick: View {
    var onChange: (SIMD2<Double>) -> Void
    var onRelease: () -> Void

    @State private var knob: CGPoint = .zero
    @State private var dragging = false
    private let size: CGFloat = 180

    var body: some View {
        let radius = size / 2
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.quaternary)
            Path { p in
                p.move(to: CGPoint(x: radius, y: 14)); p.addLine(to: CGPoint(x: radius, y: size - 14))
                p.move(to: CGPoint(x: 14, y: radius)); p.addLine(to: CGPoint(x: size - 14, y: radius))
            }
            .stroke(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            Circle()
                .fill(.tint)
                .frame(width: 26, height: 26)
                .shadow(color: .accentColor.opacity(0.5), radius: dragging ? 10 : 4)
                .scaleEffect(dragging ? 1.15 : 1)
                .offset(x: knob.x, y: knob.y)
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let limit = radius - 16
                    let x = min(max(value.location.x - radius, -limit), limit)
                    let y = min(max(value.location.y - radius, -limit), limit)
                    dragging = true
                    knob = CGPoint(x: x, y: y)
                    onChange(SIMD2(Double(x / limit), Double(-y / limit)))
                }
                .onEnded { _ in
                    withAnimation(.spring(duration: 0.35, bounce: 0.3)) {
                        knob = .zero
                        dragging = false
                    }
                    onRelease()
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Look joystick")
        .accessibilityHint("Drag to point Broski's head")
    }
}
