import SwiftUI

/// A sidebar icon in Waves' accent that turns white on a filled selection, as
/// the title beside it does. The accent alone disappears into a red or blue
/// system selection.
struct SidebarIcon: View {
  @Environment(\.wavesTheme) private var theme
  @Environment(\.backgroundProminence) private var prominence
  let systemImage: String

  var body: some View {
    Image(systemName: systemImage)
      .foregroundStyle(prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(theme.accent))
      .accessibilityHidden(true)
  }
}
