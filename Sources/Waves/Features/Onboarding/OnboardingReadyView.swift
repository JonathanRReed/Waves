import SwiftUI

struct OnboardingReadyView: View {
  @Environment(\.wavesTheme) private var theme

  let warnings: [RequiredReadinessIssue]
  let isCompleting: Bool
  let completionError: String?
  let onStartMixing: () -> Void
  let onTakeTour: () -> Void
  let onRepair: (GuidedSetupRepairAction) -> Void

  var body: some View {
    ScrollView {
      VStack(spacing: 24) {
        VStack(spacing: 10) {
          Image(systemName: "checkmark.circle")
            .font(.system(size: 48))
            .foregroundStyle(theme.success)
            .accessibilityHidden(true)
          Text("Waves is ready")
            .font(.largeTitle.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
          Text("Set app volumes here or from the Waves icon in the menu bar.")
            .font(.title3)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }

        ForEach(warnings) { warning in
          ReadinessChecklistRow(
            title: warning.title,
            detail: warning.detail,
            status: .attention,
            actionTitle: "Recover Routes",
            action: { onRepair(warning.repairAction) }
          )
        }

        if let completionError {
          Label(completionError, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(theme.warning)
            .fixedSize(horizontal: false, vertical: true)
        }

        VStack(spacing: 10) {
          Button(action: onStartMixing) {
            Text("Start Mixing")
              .frame(minWidth: 190)
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .keyboardShortcut(.defaultAction)
          .disabled(isCompleting)

          Button("Take the 60-Second Tour", action: onTakeTour)
            .buttonStyle(.link)
            .disabled(isCompleting)
        }
      }
      .frame(maxWidth: 460)
      .padding(40)
      .frame(maxWidth: .infinity)
    }
    .scrollBounceBehavior(.basedOnSize)
  }
}
