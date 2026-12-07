import SwiftUI

struct AutomaticRecoveryButton: View {
    let model: PilotModel

    var body: some View {
        Button("重试确认系统自动", systemImage: "arrow.clockwise", action: retry)
        .buttonStyle(ClearGlassButtonStyle())
        .font(.system(size: 12, weight: .semibold))
        .focusable(!model.busy)
        .disabled(model.busy)
        .onKeyPress(keys: [.space, .return]) { _ in
            retry()
            return .handled
        }
    }

    private func retry() {
        Task { await model.retryAutomaticRecovery() }
    }
}
