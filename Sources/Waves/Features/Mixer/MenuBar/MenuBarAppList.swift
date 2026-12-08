import AppKit
import SwiftUI

struct MenuBarAppList: View {
  @Environment(AppStore.self) private var store
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    let snapshot = store.menuBarAppList

    VStack(spacing: 0) {
      ScrollView {
        VStack(spacing: 0) {
          if snapshot.items.isEmpty, !store.isLoading {
            allQuietState
          }
          ForEach(Array(snapshot.items.enumerated()), id: \.element.id) { index, item in
            // A hairline where pinned, playing and quiet apps meet.
            if index > 0, snapshot.items[index - 1].group != item.group {
              Divider()
            }
            MenuBarAppRow(app: item.app)
          }
        }
      }
      .frame(maxHeight: MenuBarLayout.maximumListHeight)
      .fixedSize(horizontal: false, vertical: true)
      .scrollBounceBehavior(.basedOnSize)

      // Outside the scroll view, so it stays in sight when the rows overflow.
      if snapshot.hiddenCount > 0 {
        overflowButton(snapshot)
      }
    }
  }

  private func overflowButton(_ snapshot: MenuBarAppListSnapshot) -> some View {
    Button {
      if let focus = snapshot.overflowFocus {
        store.focusSource(focus)
      }
      openWindow(id: AppSceneID.mainWindow)
      NSApp.activate(ignoringOtherApps: true)
    } label: {
      Text("\(snapshot.hiddenCount) more in Waves")
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, MenuBarLayout.textInset)
        .padding(.bottom, 6)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .wavesLinkPointer()
    .accessibilityHint("Opens the main Waves window to show the remaining apps.")
  }

  private var allQuietState: some View {
    VStack(spacing: 6) {
      Text("All quiet")
        .font(.system(size: 13, weight: .semibold))
      Text("Play audio in an app and it will appear here.")
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
      Button("Refresh") { store.refresh() }
        .controlSize(.small)
        .accessibilityLabel("Refresh app list")
        .padding(.top, 2)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 20)
  }
}
