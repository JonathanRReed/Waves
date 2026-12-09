import SwiftUI
import WavesAudioCore

struct DiagnosticsSettingsView: View {
  @Environment(AppStore.self) private var store

  var body: some View {
    SettingsForm {
      SettingsSection(title: "Checks") {
        if let diagnostics = store.diagnostics {
          ForEach(diagnostics.checks) { check in
            DiagnosticsCheckRow(check: check)
              .settingsRow()
          }
        } else {
          SettingsRow(title: "Not checked yet", note: store.session.backendStatus.lastError) {
            Button("Run Checks") { store.refreshDiagnostics() }
              .disabled(!store.isAudioRunning)
          }
        }
      }

      SettingsSection(title: "Repair", note: ProblemReport.explanation) {
        HStack(spacing: 8) {
          Button("Recover Routes") { store.recoverRoutes() }
            .disabled(!store.isAudioRunning || store.isRecovering)
            .help("Try this if volume or mute stops working for an app.")
          Button("Copy Diagnostics") { store.copyDiagnosticsToPasteboard() }
            .disabled(store.diagnostics == nil)
          // Not gated on loaded checks: reporting matters most when they fail.
          Button("Report a Problem\u{2026}") { store.reportProblem() }
        }
        .settingsRow()
      }

      if !store.recoveredStoreFiles.isEmpty {
        SettingsSection(title: "Recovered files") {
          ForEach(store.recoveredStoreFiles, id: \.store) { recovery in
            valueRow(recovery.store.displayName.capitalized, recovery.backupURL.map { "Original kept as \($0.lastPathComponent)" } ?? "Original could not be kept")
          }
        }
      }

      SettingsSection(title: "Audio") {
        valueRow("Output device", store.currentDeviceName)
        if let kind = store.session.currentDevice?.kind {
          valueRow("Device type", kind.displayName)
        }
        valueRow("Running apps", store.sourceInventorySummary)
      }
    }
    .onAppear {
      // Panes are rebuilt on every visit, so probe only when there is nothing to
      // show yet.
      if store.isAudioRunning, store.diagnostics == nil {
        store.refreshDiagnostics()
      }
    }
  }

  private func valueRow(_ title: String, _ value: String) -> some View {
    SettingsRow(title: title) {
      Text(value)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.trailing)
        .textSelection(.enabled)
    }
    .accessibilityElement(children: .combine)
  }
}

private struct DiagnosticsCheckRow: View {
  let check: DiagnosticsCheck

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      // A different shape per status, so it does not rest on colour alone.
      Image(systemName: check.status.symbolName)
        .foregroundStyle(check.status.color)
        .frame(width: 18)

      VStack(alignment: .leading, spacing: 2) {
        Text(check.title)
        SettingsNote(check.detail)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(check.status.statusWord): \(check.title). \(check.detail)")
  }
}
