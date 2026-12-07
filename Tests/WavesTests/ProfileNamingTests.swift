import Testing
import WavesAudioCore

@testable import Waves

@Test func importedNamesUseEditorCaseInsensitiveSemanticsForUnicode() {
  let german = [Profile(name: "straße", entries: [])]
  #expect(AppStore.uniqueImportedProfileName("STRASSE", among: german) == "STRASSE (Imported)")

  let composed = [Profile(name: "Café", entries: [])]
  #expect(AppStore.uniqueImportedProfileName("CAFÉ", among: composed) == "CAFÉ (Imported)")
}

@Test func importedNamesIncrementRepeatedImportedSuffixes() {
  let profiles = [
    Profile(name: "Meeting", entries: []),
    Profile(name: "Meeting (Imported)", entries: []),
    Profile(name: "Meeting (Imported 2)", entries: []),
  ]

  #expect(AppStore.uniqueImportedProfileName("meeting", among: profiles) == "meeting (Imported 3)")
}
