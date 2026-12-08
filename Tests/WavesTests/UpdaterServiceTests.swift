import Foundation
import Testing

@testable import Waves

@MainActor
@Test func updaterStaysStoppedWithoutAFeedAndNeverChecks() {
  let driver = FakeUpdaterDriver(canCheckForUpdates: false)
  var observedStartPolicy: Bool?
  let service = UpdaterService(hasUpdateFeed: false) { shouldStart in
    observedStartPolicy = shouldStart
    return driver
  }

  #expect(observedStartPolicy == false)
  #expect(!service.canCheckForUpdates)
  service.checkForUpdates()
  #expect(driver.checkCount == 0)
}

@MainActor
@Test func updaterExplicitCheckDispatchesOnlyToInjectedDriver() {
  let driver = FakeUpdaterDriver(canCheckForUpdates: true)
  var observedStartPolicy: Bool?
  let service = UpdaterService(hasUpdateFeed: true) { shouldStart in
    observedStartPolicy = shouldStart
    return driver
  }

  service.checkForUpdates()
  #expect(observedStartPolicy == true)
  #expect(driver.checkCount == 1)
}

@MainActor
@Test func updaterAvailabilityAndAutomaticPreferenceSynchronizeBothDirections() {
  let driver = FakeUpdaterDriver(canCheckForUpdates: false, automaticallyChecksForUpdates: false)
  let service = UpdaterService(hasUpdateFeed: true) { _ in driver }

  driver.publishCanCheck(true)
  #expect(service.canCheckForUpdates)

  service.automaticallyChecksForUpdates = true
  #expect(driver.automaticallyChecksForUpdates)
  #expect(driver.automaticWriteCount == 1)

  driver.publishAutomaticChecks(false)
  #expect(!service.automaticallyChecksForUpdates)
  #expect(driver.automaticWriteCount == 1, "driver-originated synchronization must not echo back")
}

@MainActor
private final class FakeUpdaterDriver: UpdaterDriving {
  var canCheckForUpdates: Bool
  var automaticallyChecksForUpdates: Bool {
    didSet { automaticWriteCount += 1 }
  }
  var onCanCheckForUpdatesChanged: ((Bool) -> Void)?
  var onAutomaticallyChecksForUpdatesChanged: ((Bool) -> Void)?
  var checkCount = 0
  var automaticWriteCount = 0

  init(canCheckForUpdates: Bool, automaticallyChecksForUpdates: Bool = false) {
    self.canCheckForUpdates = canCheckForUpdates
    self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
  }

  func checkForUpdates() {
    checkCount += 1
  }

  func publishCanCheck(_ value: Bool) {
    canCheckForUpdates = value
    onCanCheckForUpdatesChanged?(value)
  }

  func publishAutomaticChecks(_ value: Bool) {
    automaticallyChecksForUpdates = value
    automaticWriteCount -= 1
    onAutomaticallyChecksForUpdatesChanged?(value)
  }
}
