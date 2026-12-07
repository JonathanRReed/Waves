import Testing
import WavesAudioCore

@testable import Waves

@Test func primarySurfaceAccessibilityAndKeyboardContractsMatchRenderedControls() {
  for pane in SettingsPane.allCases {
    #expect(pane.accessibilityLabel == "\(pane.title) settings, \(pane.subtitle)")
  }

  let app = renderedRouteApp(
    id: "keyboard.runtime",
    name: "Keyboard Player",
    state: .managed
  )
  #expect(MixerRowAccessibility.volumeLabel(for: app) == "Volume for Keyboard Player")
  #expect(MixerRowAccessibility.equalizerLabel(for: app) == "Open equalizer for Keyboard Player")
  #expect(MixerRowAccessibility.muteLabel(for: app) == "Mute Keyboard Player")
  #expect(MixerRowAccessibility.outputDeviceMenuLabel == "Output Device")

  #expect(MixerKeyboardCommand.toggleMute.updatedMute(for: app) == true)
  #expect(MixerKeyboardCommand.increaseVolume.updatedVolume(for: app) == 0.7)
  #expect(MixerKeyboardCommand.decreaseVolume.updatedVolume(for: app) == 0.54)
  #expect(MixerKeyboardCommand.cycleBoost.updatedBoost(for: app) == 2)
  #expect(MixerKeyboardCommand.togglePin.updatedPin(for: app) == true)

  #expect(SoundControlAccessibility.equalizerLabel(title: "All Managed Audio") == "All Managed Audio equalizer")
  #expect(SoundControlAccessibility.gainLabel(bandLabel: "Low") == "Low gain")

  let profileError = ProfileSaveResult.duplicateName("Focus")
  #expect(
    ProfileValidationScope.name.accessibilityErrorLabel(for: profileError)
      == "Profile name error: A profile named “Focus” already exists."
  )

  let exhausted = renderedRouteApp(
    id: "recovery.runtime",
    name: "Recovery",
    state: .error,
    context: .geometryRecoveryExhausted
  )
  let route = RouteHealthPresentation(app: exhausted)
  #expect(route.accessibilityLabel == "Route status: Recovery failed")
  #expect(route.accessibilityValue == "Geometry retry limit reached")
  #expect(route.help.contains("retry limit"))
}

private func renderedRouteApp(
  id: String,
  name: String,
  state: RoutingState,
  context: RouteHealthContext? = nil
) -> AudioApp {
  AudioApp(
    id: id,
    logicalID: id,
    displayName: name,
    category: .media,
    desiredVolume: 0.62,
    appliedVolume: 0.62,
    routingState: state,
    compatibility: .supported,
    routeHealthContext: context
  )
}
