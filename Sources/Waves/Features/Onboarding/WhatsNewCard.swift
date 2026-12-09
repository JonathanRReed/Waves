import SwiftUI

struct WhatsNewCard: View {
  @Environment(\.wavesTheme) private var theme

  let onTakeTour: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .top, spacing: 12) {
        WavesMark(size: 38)
        VStack(alignment: .leading, spacing: 3) {
          Text("What’s New in Waves")
            .font(.title3.weight(.semibold))
          Text("A quieter mixer that shows who is making the sound.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 8)
        Button {
          onDismiss()
        } label: {
          Image(systemName: "xmark")
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Dismiss What’s New")
      }

      VStack(alignment: .leading, spacing: 8) {
        whatsNewLine("Sliders in each app's color, with its level inside", symbol: "slider.horizontal.3")
        whatsNewLine("Option-click a speaker to hear only that app", symbol: "headphones")
        whatsNewLine("Back to undo a volume drag", symbol: "arrow.uturn.backward")
        whatsNewLine("Much lighter on CPU and memory when closed", symbol: "bolt.fill")
      }

      HStack {
        Button("Not Now", action: onDismiss)
          .buttonStyle(.bordered)
        Spacer()
        Button("Take the 60-Second Tour", action: onTakeTour)
          .buttonStyle(.borderedProminent)
      }
    }
    .padding(18)
    .frame(width: 390)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .strokeBorder(theme.accent.opacity(0.22))
    }
    .shadow(color: .black.opacity(0.15), radius: 22, y: 9)
  }

  private func whatsNewLine(_ title: String, symbol: String) -> some View {
    Label(title, systemImage: symbol)
      .font(.callout)
      .symbolRenderingMode(.hierarchical)
  }
}
