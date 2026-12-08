import SwiftUI

enum ReadinessStatus: Equatable, Sendable {
  case ready
  case attention

  var symbolName: String {
    switch self {
    case .ready: "checkmark.circle.fill"
    case .attention: "exclamationmark.triangle.fill"
    }
  }

  var statusWord: String {
    switch self {
    case .ready: "Ready"
    case .attention: "Needs attention"
    }
  }
}

/// One check: what it is, how it stands, and the button that fixes it.
struct ReadinessChecklistRow: View {
  @Environment(\.wavesTheme) private var theme

  let title: String
  let detail: String
  let status: ReadinessStatus
  var actionTitle: String?
  var isBusy = false
  var action: (() -> Void)?

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Image(systemName: status.symbolName)
          .foregroundStyle(status == .ready ? theme.success : theme.warning)
          .frame(width: 20)
        VStack(alignment: .leading, spacing: 3) {
          Text(title)
            .font(.headline)
          Text(detail)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(status.statusWord): \(title). \(detail)")

      if isBusy {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("\(title), in progress")
      }
      if let actionTitle, let action {
        Button(actionTitle, action: action)
          .buttonStyle(.bordered)
          .controlSize(.small)
          .disabled(isBusy)
          .accessibilityLabel("\(actionTitle), \(title)")
      }
    }
    .padding(.vertical, 12)
    .accessibilityElement(children: .contain)
  }
}
