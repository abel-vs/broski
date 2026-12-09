import BroskiPersona
import SwiftUI

#if os(iOS)
enum MobilePanel: Identifiable {
    case actions, controls
    var id: Self { self }
}

/// Mobile chrome, bottom edge: two small round buttons. The left one presents the actions sheet
/// (a short, two-row grid that scrolls sideways); the right one presents the rig controls sheet.
struct MobileChrome: View {
    let engine: PersonaEngine
    @Binding var panel: MobilePanel?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    var onInteract: () -> Void

    private var actionsPopover: Binding<Bool> {
        Binding {
            horizontalSizeClass == .regular && panel == .actions
        } set: { open in
            if !open && horizontalSizeClass == .regular && panel == .actions { panel = nil }
        }
    }

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    cornerButton(open: panel == .actions, icon: "sparkles", label: "Actions") {
                        panel = panel == .actions ? nil : .actions
                    }
                    // iPhone: the short bottom sheet. iPad: a popover just above the button
                    // (iPad sheets float mid-screen, over Broski's face).
                    .popover(isPresented: actionsPopover, arrowEdge: .bottom) {
                        ActionSheet(engine: engine, onInteract: onInteract)
                    }
                    Spacer()
                    cornerButton(open: panel == .controls, icon: "slider.horizontal.3", label: "Controls") {
                        panel = panel == .controls ? nil : .controls
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private func cornerButton(open: Bool, icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            onInteract()
            action()
        } label: {
            Label(open ? "Close" : label, systemImage: open ? "xmark" : icon)
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .frame(width: 30, height: 30)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
    }
}

/// Mobile chrome, top centre: appearance, eye contact and listening in one short glass capsule.
struct TopControls<Content: View>: View {
    var onInteract: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 4) {
            content
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.body.weight(.medium))
                .frame(width: 44, height: 40)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { onInteract() })
        }
        .padding(.horizontal, 6)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
    }
}

/// The actions sheet: the shortest sheet that fits a two-row grid of every action, scrolling
/// horizontally.
struct ActionSheet: View {
    let engine: PersonaEngine
    var onInteract: () -> Void

    static let cell = CGSize(width: 76, height: 66)
    static let spacing: CGFloat = 8
    /// Grabber + top inset + two rows + spacing + bottom inset.
    static var height: CGFloat { 22 + 2 * cell.height + spacing + 16 }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHGrid(rows: Array(repeating: GridItem(.fixed(Self.cell.height), spacing: Self.spacing), count: 2),
                      spacing: Self.spacing) {
                ForEach(PersonaGesture.allCases) { gesture in
                    Button {
                        onInteract()
                        engine.perform(gesture)
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: gesture.systemImage)
                                .font(.title3)
                                .frame(height: 24)
                            Text(gesture == .sleep && engine.isAsleep ? "Wake" : gesture.title)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(width: Self.cell.width, height: Self.cell.height)
                        .background(.fill.tertiary, in: .rect(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 22)
        .padding(.bottom, 16)
        .frame(idealWidth: 7 * (Self.cell.width + Self.spacing) + 32,
               minHeight: Self.height, maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(Self.height)])
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled)
    }
}
#endif
