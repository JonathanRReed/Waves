import SwiftUI

struct OnboardingView: View {
  @Environment(AppStore.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase

  @State private var coordinator: GuidedSetupCoordinator
  @State private var isChecking = false
  @State private var checkedAndStillBlocked = false
  @State private var isCompleting = false
  @State private var completionError: String?

  private let onStartTour: () -> Void
  private let onCancel: (() -> Void)?

  init(
    initialPhase: GuidedSetupPhase = .welcome,
    onStartTour: @escaping () -> Void = {},
    onCancel: (() -> Void)? = nil
  ) {
    _coordinator = State(
      initialValue: GuidedSetupCoordinator(initialPhase: initialPhase)
    )
    self.onStartTour = onStartTour
    self.onCancel = onCancel
  }

  var body: some View {
    ZStack {
      WavesBackground()

      Group {
        switch coordinator.phase {
        case .welcome, .waitingForMacOS:
          OnboardingWelcomeView(
            isWaiting: coordinator.phase == .waitingForMacOS,
            startupError: store.privacySetupError,
            onContinue: performPrimaryAction
          )
        case .readiness:
          OnboardingReadinessView(
            issues: coordinator.issues.filter { $0.severity == .blocking },
            isChecking: isChecking,
            checkedAndStillBlocked: checkedAndStillBlocked,
            onRepair: performRepair
          )
        case .ready:
          OnboardingReadyView(
            warnings: coordinator.warnings,
            isCompleting: isCompleting,
            completionError: completionError,
            onStartMixing: { complete(startTour: false) },
            onTakeTour: { complete(startTour: true) },
            onRepair: performRepair
          )
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      if let onCancel {
        Button("Close Guided Setup", action: onCancel)
          .buttonStyle(.bordered)
          .keyboardShortcut(.cancelAction)
          .padding(20)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
      }
    }
    .onAppear {
      coordinator.update(facts: facts)
    }
    .onChange(of: facts) { _, facts in
      coordinator.update(facts: facts)
    }
    .onChange(of: scenePhase) { _, phase in
      guard phase == .active else { return }
      if store.isAudioRunning {
        store.refreshDiagnostics()
      }
      coordinator.update(facts: facts)
    }
    .onDisappear {
      coordinator.cancel()
    }
  }

  private var facts: GuidedSetupFacts {
    var facts = store.guidedSetupFacts
    facts.startupFailure = store.privacySetupError
    return facts
  }

  private var actions: GuidedSetupActions {
    GuidedSetupActions(
      acceptPrivacyAndStart: {
        await store.acceptPrivacySetupAndStart()
      },
      currentFacts: { facts },
      refreshDiagnostics: {
        // Awaited so Check Again can show that it is working.
        guard store.isAudioRunning else { return }
        _ = await store.startRefresh(announce: false, reevaluateAutomation: false)?.value
      }
    )
  }

  private func performPrimaryAction() {
    Task { @MainActor in
      await coordinator.performPrimaryAction(using: actions)
    }
  }

  private func performRepair(_ action: GuidedSetupRepairAction) {
    switch action {
    case .recheck:
      guard !isChecking else { return }
      isChecking = true
      Task { @MainActor in
        await coordinator.performRepair(action, using: actions)
        isChecking = false
        checkedAndStillBlocked = coordinator.issues.contains { $0.severity == .blocking }
        if checkedAndStillBlocked {
          store.postAccessibilityAnnouncement("Still not fixed.")
        }
      }
    case .openCaptureSettings:
      SystemSettingsService().open(.audioCapture)
    case .openSoundSettings:
      SystemSettingsService().open(.soundOutput)
    case .recoverRoutes:
      store.recoverRoutes()
    }
  }

  private func complete(startTour: Bool) {
    guard !isCompleting else { return }
    isCompleting = true
    completionError = nil
    Task { @MainActor in
      let completed = await store.completeRequiredSetup(
        version: OnboardingExperience.currentVersion
      )
      isCompleting = false
      guard completed else {
        completionError =
          "Waves is ready, but setup could not be saved. Check that your user Library is writable, then try again."
        return
      }
      if startTour { onStartTour() }
      dismiss()
    }
  }
}
