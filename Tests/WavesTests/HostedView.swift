import AppKit
import SwiftUI
import Testing

/// A view in an offscreen window, for what only a hosted SwiftUI tree can show:
/// its size and what an assistive client reads from it.
@MainActor
struct HostedView {
  let window: NSWindow
  private let host: NSHostingView<AnyView>

  init(_ view: some View, width: CGFloat, height: CGFloat = 600) {
    _ = NSApplication.shared
    host = NSHostingView(rootView: AnyView(view.frame(width: width)))
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
  }

  /// SwiftUI builds the accessibility tree only for an assistive client.
  static func setAssistiveClient(_ isActive: Bool) {
    NSApplication.shared.perform(
      Selector(("accessibilitySetValue:forAttribute:")), with: isActive as NSNumber,
      with: "AXEnhancedUserInterface" as NSString)
  }

  /// Lets SwiftUI apply pending changes.
  func settle() {
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    host.layoutSubtreeIfNeeded()
  }

  func height() -> CGFloat {
    settle()
    return host.fittingSize.height
  }

  /// What an assistive client reads as the name of each control.
  func controlNames() -> [String] {
    controls().map(\.name)
  }

  func controls() -> [(name: String, element: NSObject)] {
    var found: [(String, NSObject)] = []
    func read(_ element: NSObject, _ name: String) -> Any? {
      let selector = Selector((name))
      return element.responds(to: selector)
        ? element.perform(selector)?.takeUnretainedValue() : nil
    }
    func visit(_ element: Any) {
      guard let element = element as? NSObject else { return }
      let role = read(element, "accessibilityRole") as? String
      if ["AXButton", "AXMenuButton", "AXPopUpButton", "AXSlider"].contains(role) {
        let title = read(element, "accessibilityTitle")
        let text = (title as? NSAttributedString)?.string ?? title as? String
        let label = read(element, "accessibilityLabel") as? String
        found.append(([label, text].compactMap(\.self).first { !$0.isEmpty } ?? "", element))
      }
      // A scroll bar's parts are the system's.
      if role == "AXScrollBar" { return }
      (read(element, "accessibilityChildren") as? [Any])?.forEach(visit)
    }
    visit(host)
    return found
  }

  /// Runs an accessibility action on the control with this name.
  func perform(_ action: String, on name: String) throws {
    let control = try #require(controls().first { $0.name == name }, "no control \(name)")
    _ = control.element.perform(Selector((action)))
    settle()
  }

  func close() {
    window.contentView = nil
    window.close()
  }
}
