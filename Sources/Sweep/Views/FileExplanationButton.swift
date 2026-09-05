import SwiftUI

struct FileExplanationButton: View {
    @Environment(AppModel.self) private var model
    var url: URL
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: {
            Label(FileExplainer.explain(url).title, systemImage: "questionmark.circle")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showing) {
            ExplanationPopover(explanation: FileExplainer.explain(url, permanent: model.deletePermanently))
        }
    }
}
