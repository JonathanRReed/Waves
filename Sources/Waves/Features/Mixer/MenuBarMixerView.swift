import SwiftUI

struct MenuBarMixerView: View {
  @Environment(AppStore.self) private var store

  var body: some View {
    ZStack(alignment: .topTrailing) {
      VStack(spacing: 0) {
        if store.privacySetupPresentationState == .hidden {
          VStack(spacing: 0) {
            MenuBarHeader()
            // Always mounted, resting as a hairline, so nothing moves when sound starts.
            HeaderWaveform(height: MenuBarLayout.waveformHeight)
              .padding(.bottom, 6)
            Divider()
            MenuBarAppList()
          }
          .padding(.horizontal, MenuBarLayout.horizontalPadding)
        } else {
          PrivacySetupSurface()
        }

        Divider()
          .padding(.horizontal, MenuBarLayout.horizontalPadding)
        MenuBarFooter()
          .padding(.horizontal, MenuBarLayout.horizontalPadding)
      }
      .padding(.top, 8)
      .padding(.bottom, 4)

      AppToastStack()
        .padding(.top, 8)
        .frame(maxWidth: MenuBarLayout.panelWidth)
    }
    // The panel stays mounted when closed, even with the main window on screen.
    .pausesAnimationWhileWindowHidden()
    .background(MenuBarWindowAppearance(appearance: store.preferences.appearance))
    // MenuBarExtra(.window) already owns the outer popover material. Keeping
    // this content clear avoids stacking a custom blur and dark rectangle
    // inside the system window.
    .task { store.start() }
    .onAppear { store.beginLiveLevels() }
    .onDisappear { store.endLiveLevels() }
  }
}
