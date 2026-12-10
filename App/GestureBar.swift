import BroskiPersona
import SwiftUI

/// A scrolling row of every gesture Broski supports.
struct GestureBar: View {
    let engine: PersonaEngine

    var body: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(PersonaGesture.allCases) { gesture in
                        Button {
                            engine.perform(gesture)
                        } label: {
                            Label(label(for: gesture), systemImage: gesture.systemImage)
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(.glass)
                        #if os(macOS)
                        .help("\(gesture.title) (\(String(gesture.shortcut.character).uppercased()))")
                        #endif
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private func label(for gesture: PersonaGesture) -> String {
        gesture.label(for: engine)
    }
}

extension PersonaGesture {
    /// State gestures show what pressing them will do.
    @MainActor func label(for engine: PersonaEngine) -> String {
        switch self {
        case .sleep where engine.isAsleep: "Wake"
        case .glow where engine.headGlow && engine.style == .classic: "Glow off"
        default: title
        }
    }
}
