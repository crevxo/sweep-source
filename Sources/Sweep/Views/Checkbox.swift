import SwiftUI

enum CheckState { case on, off, mixed }

struct Checkbox: View {
    @Environment(AppModel.self) private var model
    let state: CheckState
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                // Ticked boxes keep a solid colour under the glass, so a list scans at a glance.
                shape
                    .fill(model.section.accent.opacity(state == .off ? 0 : 0.75))
                    .overlay {
                        GlassPlate(shape: shape, accent: state == .off ? .white.opacity(0.15) : model.section.accent,
                                   scale: 0.1, glows: false)
                            .opacity(state == .off ? 0.6 : 1)
                    }
                    .frame(width: 18, height: 18)

                if state == .on {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .black))
                        .foregroundStyle(.white)
                } else if state == .mixed {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(.white)
                        .frame(width: 9, height: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: state)
    }
}

/// A labelled toggle drawn with the same checkbox as the lists.
struct GlassCheckboxToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            Checkbox(state: configuration.isOn ? .on : .off) { configuration.isOn.toggle() }
            configuration.label
                .contentShape(Rectangle())
                .onTapGesture { configuration.isOn.toggle() }
        }
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
