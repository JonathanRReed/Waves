import AppKit
import SwiftUI

/// The menu bar extra's window ignores `preferredColorScheme`, so choosing Light
/// on a dark Mac put the light theme's dark text on a dark popover. Setting the
/// window's own appearance moves its material and its content together.
struct MenuBarWindowAppearance: NSViewRepresentable {
  let appearance: WavesAppearance

  func makeNSView(context: Context) -> AppearanceView {
    AppearanceView()
  }

  func updateNSView(_ view: AppearanceView, context: Context) {
    view.windowAppearance =
      switch appearance {
      case .system: nil
      case .light: NSAppearance(named: .aqua)
      case .dark: NSAppearance(named: .darkAqua)
      }
  }

  final class AppearanceView: NSView {
    var windowAppearance: NSAppearance? {
      didSet { window?.appearance = windowAppearance }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.appearance = windowAppearance
    }
  }
}
