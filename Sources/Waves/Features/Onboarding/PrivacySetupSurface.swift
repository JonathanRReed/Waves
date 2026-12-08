import SwiftUI

/// The menu bar still names a style; there is only the compact one.
enum PrivacySetupSurfaceStyle: Equatable {
  case compact
}

/// Stands in for the mixer until audio is running: finish setup, wait for the
/// start, or retry a failed one. Used by the menu bar and Settings > Setup.
struct PrivacySetupSurface: View {
  @Environment(AppStore.self) private var store
  @Environment(\.wavesTheme) private var theme

  init(style _: PrivacySetupSurfaceStyle = .compact) {}

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 12) {
        WavesMark(size: 36)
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
      .accessibilityElement(children: .combine)

      if let error {
        Label(error, systemImage: "exclamationmark.triangle.fill")
          .font(.callout)
          .foregroundStyle(theme.error)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityLabel("Setup error. \(error)")
      }

      switch store.privacySetupPresentationState {
      case .savingConsent, .startingAudio:
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("\(title), in progress")
      case .awaitingPrivacy:
        startButton("Continue and Start Waves")
          .accessibilityHint("Starts Waves. macOS may ask for audio access.")
      case .startupFailed:
        startButton("Retry Start Waves")
      case .hidden:
        EmptyView()
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
  }

  private func startButton(_ title: String) -> some View {
    Button(title) {
      Task { await store.acceptPrivacySetupAndStart() }
    }
    .buttonStyle(.borderedProminent)
  }

  private var title: String {
    switch store.privacySetupPresentationState {
    case .hidden: "Waves is ready"
    case .awaitingPrivacy: "Finish setting up Waves"
    case .savingConsent, .startingAudio: "Starting Waves"
    case .startupFailed: "Waves couldn’t start"
    }
  }

  private var detail: String {
    switch store.privacySetupPresentationState {
    case .awaitingPrivacy:
      "Waves captures app audio to change its volume. Audio stays on this Mac and is never recorded or sent. macOS may ask you to allow it."
    case .savingConsent, .startingAudio:
      "Finding your apps and restoring their levels."
    case .startupFailed:
      "Your setup choice is saved. Try the start again."
    case .hidden:
      "App volume controls are available."
    }
  }

  private var error: String? {
    switch store.privacySetupPresentationState {
    case .awaitingPrivacy: store.privacySetupError
    case .startupFailed(let detail): detail
    case .hidden, .savingConsent, .startingAudio: nil
    }
  }
}
