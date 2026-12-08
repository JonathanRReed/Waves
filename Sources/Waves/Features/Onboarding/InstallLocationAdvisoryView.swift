import AppKit
import SwiftUI

struct InstallLocationAdvisoryView: View {
  let classification: InstallLocationClassification
  let openInFinder: () -> Void
  let continueForNow: () -> Void

  var body: some View {
    ZStack {
      WavesBackground()

      VStack(spacing: 20) {
        WavesMark(size: 68)

        VStack(spacing: 8) {
          Text("Move Waves to Applications")
            .font(.title2.weight(.semibold))
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
          Text(detail)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }

        VStack(spacing: 10) {
          // The copy that is running cannot be the one that gets installed, so
          // leaving it open only invites setting up the wrong copy.
          Button("Quit and Show in Finder") {
            openInFinder()
            NSApp.terminate(nil)
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          Button("Continue Anyway", action: continueForNow)
            .buttonStyle(.link)
        }
      }
      .frame(maxWidth: 460)
      .padding(40)
    }
    .accessibilityElement(children: .contain)
  }

  private var detail: String {
    let place =
      classification == .mountedDiskImage ? "its disk image" : "a read-only location"
    return
      "Waves is running from \(place). Quit, drag Waves into Applications, then open it from there. Updates and Launch at login need the installed copy."
  }
}
