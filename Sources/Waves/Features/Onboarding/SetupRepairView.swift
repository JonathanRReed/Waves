import SwiftUI
import WavesAudioCore

struct SetupRepairView: View {
  @Environment(AppStore.self) private var store
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("Setup & Repair")
          .font(.title2.weight(.semibold))
          .accessibilityAddTraits(.isHeader)

        // Until audio runs there is nothing to check, and every repair button
        // would only answer in the main window. Offer the start itself here.
        if store.privacySetupPresentationState == .hidden {
          checks
        } else {
          PrivacySetupSurface()
        }
      }
      .frame(maxWidth: 720, alignment: .leading)
      .padding(24)
      .frame(maxWidth: .infinity, alignment: .topLeading)
    }
    .onAppear { refreshIfPossible() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { refreshIfPossible() }
    }
  }

  @ViewBuilder
  private var checks: some View {
    VStack(spacing: 0) {
      Divider()
      ReadinessChecklistRow(
        title: "Audio capture",
        detail: captureAllowed
          ? "Allowed. If app volumes do nothing, check Screen & System Audio Recording."
          : SystemSettingsDestination.audioCaptureInstructions,
        status: captureAllowed ? .ready : .attention,
        actionTitle: "Open System Settings",
        action: { SystemSettingsService().open(.audioCapture) }
      )
      Divider()
      ReadinessChecklistRow(
        title: "Output device",
        detail: store.onboarding.outputDeviceVisible
          ? store.currentDeviceName
          : "Connect or select speakers or headphones.",
        status: store.onboarding.outputDeviceVisible ? .ready : .attention,
        actionTitle: "Open Sound Settings",
        action: { SystemSettingsService().open(.soundOutput) }
      )

      // Routes cannot be healthy without the two above, so a rebuild button
      // would only fail until they are fixed.
      if captureAllowed, store.onboarding.outputDeviceVisible {
        Divider()
        ReadinessChecklistRow(
          title: "App audio routes",
          detail: store.onboarding.routeHealthReady
            ? "Working."
            : "Rebuild the routes. Your saved mix stays as it is.",
          status: store.onboarding.routeHealthReady ? .ready : .attention,
          actionTitle: store.onboarding.routeHealthReady ? nil : "Recover Routes",
          isBusy: store.isRecovering,
          action: { store.recoverRoutes() }
        )
      }

      if store.onboarding.launchAtLoginRequiresApproval {
        Divider()
        ReadinessChecklistRow(
          title: "Launch at login",
          detail: "Approve Waves in System Settings, under General, then Login Items.",
          status: .attention,
          actionTitle: "Open Login Items",
          action: { store.openLoginItemsSettings() }
        )
      }
      Divider()
    }

    HStack(spacing: 10) {
      Button("Check Again") {
        store.refresh(announce: false)
      }
      .disabled(store.isRefreshing)

      if store.isRefreshing {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("Checking")
      }

      Spacer()

      Button("Take the Mixer Tour") {
        store.startGuidedMixerTour()
      }

      Button("Redo Guided Setup…") {
        store.runRequiredSetupReplay()
      }
      .help("Shows the setup screens again. Your mix and settings stay as they are.")
    }
  }

  private var captureAllowed: Bool {
    store.onboarding.captureAuthorization == .authorized
  }

  private func refreshIfPossible() {
    guard store.isAudioRunning else { return }
    store.refresh(announce: false)
  }
}
