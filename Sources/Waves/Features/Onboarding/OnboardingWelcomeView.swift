import SwiftUI

/// The first screen: what Waves does, what it asks macOS for, and one button.
struct OnboardingWelcomeView: View {
  @Environment(\.wavesTheme) private var theme

  let isWaiting: Bool
  let startupError: String?
  let onContinue: () -> Void

  var body: some View {
    ScrollView {
      VStack(spacing: 24) {
        VStack(spacing: 10) {
          WavesMark(size: 72)
          Text("Welcome to Waves")
            .font(.largeTitle.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
          Text("Set the volume of each app on its own. To do that, Waves needs to capture app audio.")
            .font(.title3)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }

        VStack(alignment: .leading, spacing: 12) {
          fact(
            "Audio stays on this Mac",
            detail: "Waves changes it in memory. It never records or sends it.",
            symbol: "lock"
          )
          Divider()
          fact(
            "macOS may ask next",
            detail: "Choose Allow, so Waves can change each app’s sound.",
            symbol: "hand.raised"
          )
          Divider()
          fact(
            "No Accessibility access",
            detail: "Keyboard shortcuts work without it.",
            symbol: "keyboard"
          )
        }

        if let startupError {
          Label(startupError, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(theme.error)
            .fixedSize(horizontal: false, vertical: true)
        }

        if isWaiting {
          ProgressView("Starting Waves")
            .controlSize(.small)
        } else {
          Button("Continue", action: onContinue)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .accessibilityHint("Starts Waves. macOS may ask for audio access.")
        }
      }
      .frame(maxWidth: 460)
      .padding(40)
      .frame(maxWidth: .infinity)
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private func fact(_ title: String, detail: String, symbol: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Image(systemName: symbol)
        .foregroundStyle(theme.accent)
        .frame(width: 24)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.headline)
        Text(detail)
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .combine)
  }
}
