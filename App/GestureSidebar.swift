#if os(macOS)
import BroskiPersona
import SwiftUI

/// Mac sidebar: every prebuilt action, grouped, with its keyboard shortcut.
struct GestureSidebar: View {
    let engine: PersonaEngine

    private let groups: [(String, [PersonaGesture])] = [
        ("Eyes", [.blink, .doubleBlink, .winkLeft, .winkRight, .squint]),
        ("Expressions", [.smile, .surprised, .think, .listen]),
        ("Head", [.tilt, .nod, .shake, .lookAround]),
        ("Body", [.shrug]),
        ("State", [.sleep]),
    ]

    var body: some View {
        List {
            ForEach(groups, id: \.0) { title, gestures in
                Section(title) {
                    ForEach(gestures) { gesture in
                        Button {
                            engine.perform(gesture)
                        } label: {
                            HStack {
                                Label(gesture == .sleep && engine.isAsleep ? "Wake" : gesture.title,
                                      systemImage: gesture.systemImage)
                                Spacer()
                                Text(String(gesture.shortcut.character).uppercased())
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("\(gesture.title) (\(String(gesture.shortcut.character).uppercased()))")
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}
#endif
