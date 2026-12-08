import SwiftUI

/// Shown only while something stops Waves from mixing, or while it is still
/// finding out.
struct OnboardingReadinessView: View {
  @Environment(\.wavesTheme) private var theme

  let issues: [RequiredReadinessIssue]
  let isChecking: Bool
  let checkedAndStillBlocked: Bool
  let onRepair: (GuidedSetupRepairAction) -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        if issues.isEmpty {
          ProgressView("Checking your Mac")
            .controlSize(.small)
            .frame(maxWidth: .infinity)
        } else {
          Text(issues.count == 1 ? "One thing to fix" : "A few things to fix")
            .font(.title2.weight(.semibold))
            .accessibilityAddTraits(.isHeader)

          VStack(spacing: 0) {
            ForEach(issues) { issue in
              Divider()
              ReadinessChecklistRow(
                title: issue.title,
                detail: issue.detail,
                status: .attention,
                actionTitle: actionTitle(issue.repairAction),
                action: { onRepair(issue.repairAction) }
              )
            }
            Divider()
          }

          // The startup row has its own retry.
          if issues.contains(where: { $0.repairAction != .recheck }) {
            HStack(spacing: 10) {
              Button("Check Again") { onRepair(.recheck) }
                .disabled(isChecking)
              if isChecking {
                ProgressView()
                  .controlSize(.small)
                  .accessibilityLabel("Checking")
              } else if checkedAndStillBlocked {
                Text("Still not fixed.")
                  .font(.callout)
                  .foregroundStyle(.secondary)
              }
            }
          }
        }
      }
      .frame(maxWidth: 560, alignment: .leading)
      .padding(40)
      .frame(maxWidth: .infinity)
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private func actionTitle(_ action: GuidedSetupRepairAction) -> String {
    switch action {
    case .recheck: "Try Again"
    case .openCaptureSettings: "Open System Settings"
    case .openSoundSettings: "Open Sound Settings"
    case .recoverRoutes: "Recover Routes"
    }
  }
}
