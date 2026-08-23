import SwiftUI

enum CheckState { case on, off, mixed }

struct Checkbox: View {
    @Environment(AppModel.self) private var model
    let state: CheckState
    var action: () -> Void

    private var fill: Color {
        state == .off ? Color.white.opacity(0.10) : model.section.accent
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(fill)
                    .frame(width: 18, height: 18)

                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(.white.opacity(state == .off ? 0.28 : 0.5), lineWidth: 1)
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
