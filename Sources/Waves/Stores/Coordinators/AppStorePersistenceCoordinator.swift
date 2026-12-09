import Foundation
import WavesAudioCore

@MainActor
private final class DurableProfilesSaveOutcome {
  var error: Error?
  var savedCurrentSnapshot = false
  private(set) var isComplete = false
  private var resume: CheckedContinuation<Void, Never>?

  /// Returns once the write that covers this snapshot lands, not when the
  /// runner finishes the later writes queued behind it.
  func wait() async {
    guard !isComplete else { return }
    await withCheckedContinuation { resume = $0 }
  }

  func complete(error: Error? = nil) {
    guard !isComplete else { return }
    self.error = error
    isComplete = true
    resume?.resume()
    resume = nil
  }
}

struct AppStorePersistenceFailure: Equatable, Sendable {
  let store: PersistenceStoreIdentifier
  let message: String
  let errorDescription: String
  let shouldWarn: Bool
}

struct AppStorePersistenceLifecycleSnapshot: Equatable, Sendable {
  let runnerCount: Int
  let pendingSnapshotCount: Int
  let isAcceptingWork: Bool

  static let idle = AppStorePersistenceLifecycleSnapshot(
    runnerCount: 0,
    pendingSnapshotCount: 0,
    isAcceptingWork: false
  )
}

/// Owns all asynchronous persistence runners and their durable rollback state.
/// AppStore remains responsible for presenting typed failure outputs.
@MainActor
final class AppStorePersistenceCoordinator {
  typealias FailureHandler = @MainActor (AppStorePersistenceFailure) -> Void

  private let preferencesStore: any PreferencesPersisting
  private let profileStore: any ProfilesPersisting
  private let sessionStore: any SessionPersisting
  private let devicePresetsStore: any DeviceVolumePresetsPersisting
  private let now: @MainActor @Sendable () -> Date
  private let warningDebounceInterval: TimeInterval

  private let preferencesWriter: OrderedSnapshotWriter<UserPreferences>
  private let sessionWriter: OrderedSnapshotWriter<AudioSessionSnapshot>
  private let devicePresetsWriter: OrderedSnapshotWriter<DeviceVolumePresets>
  private var pendingProfiles: [Profile]?
  private var pendingProfilesGeneration: UInt64?
  private var profilesTask: Task<Void, Never>?
  private var durableProfilesOutcomes: [UInt64: DurableProfilesSaveOutcome] = [:]
  private var profilesSaveGeneration: UInt64 = 0
  private var isShuttingDown = false
  private var isFinalizing = false
  private var lastWarningDate: Date?

  private(set) var failureHistory: [String] = []
  private(set) var durablySavedPreferences: UserPreferences
  private(set) var durablySavedDevicePresets: DeviceVolumePresets
  var onFailure: FailureHandler?

  init(
    preferencesStore: any PreferencesPersisting,
    profileStore: any ProfilesPersisting,
    sessionStore: any SessionPersisting,
    devicePresetsStore: any DeviceVolumePresetsPersisting,
    initialPreferences: UserPreferences,
    initialDevicePresets: DeviceVolumePresets,
    warningDebounceInterval: TimeInterval = 5,
    now: @escaping @MainActor @Sendable () -> Date = Date.init
  ) {
    self.preferencesStore = preferencesStore
    self.profileStore = profileStore
    self.sessionStore = sessionStore
    self.devicePresetsStore = devicePresetsStore
    self.durablySavedPreferences = initialPreferences
    self.durablySavedDevicePresets = initialDevicePresets
    self.warningDebounceInterval = warningDebounceInterval
    self.now = now
    self.preferencesWriter = OrderedSnapshotWriter { try await preferencesStore.save($0) }
    self.sessionWriter = OrderedSnapshotWriter { try await sessionStore.save($0) }
    self.devicePresetsWriter = OrderedSnapshotWriter { try await devicePresetsStore.save($0) }
    // A write in flight can outlive the coordinator.
    preferencesWriter.didSave = { [weak self] in self?.durablySavedPreferences = $0 }
    preferencesWriter.didFail = { [weak self] in self?.recordFailure(store: .preferences, error: $0) }
    sessionWriter.didFail = { [weak self] in self?.recordFailure(store: .session, error: $0) }
    devicePresetsWriter.didSave = { [weak self] in self?.durablySavedDevicePresets = $0 }
    devicePresetsWriter.didFail = { [weak self] in self?.recordFailure(store: .deviceVolumePresets, error: $0) }
  }

  private var runnerTasks: [Task<Void, Never>] {
    [preferencesWriter.task, profilesTask, sessionWriter.task, devicePresetsWriter.task]
      .compactMap { $0 }
  }

  var trackedTaskCount: Int {
    runnerTasks.count
  }

  var pendingSnapshotCount: Int {
    [
      preferencesWriter.hasPending,
      pendingProfiles != nil,
      sessionWriter.hasPending,
      devicePresetsWriter.hasPending,
    ].filter { $0 }.count
  }

  var lifecycleSnapshot: AppStorePersistenceLifecycleSnapshot {
    AppStorePersistenceLifecycleSnapshot(
      runnerCount: trackedTaskCount,
      pendingSnapshotCount: pendingSnapshotCount,
      isAcceptingWork: !isShuttingDown || isFinalizing
    )
  }

  func enqueuePreferences(_ snapshot: UserPreferences) {
    guard acceptsWork else { return }
    preferencesWriter.enqueue(snapshot)
  }

  func enqueueProfiles(_ snapshot: [Profile]) {
    guard acceptsWork else { return }
    queueProfiles(snapshot)
  }

  func enqueueSession(_ snapshot: AudioSessionSnapshot) {
    guard acceptsWork else { return }
    sessionWriter.enqueue(snapshot)
  }

  func enqueueDevicePresets(_ snapshot: DeviceVolumePresets) {
    guard acceptsWork else { return }
    devicePresetsWriter.enqueue(snapshot)
  }

  func drain() async {
    while true {
      let tasks = runnerTasks
      guard !tasks.isEmpty else { return }
      for task in tasks { await task.value }
    }
  }

  func savePreferencesDurably(_ snapshot: UserPreferences) async throws {
    try await savePreferencesDurably(
      snapshot,
      mergePendingWith: nil,
      onDurable: {}
    )
  }

  func savePreferencesDurably(
    _ snapshot: UserPreferences,
    mergePendingWith mergePending: (@MainActor (inout UserPreferences) -> Void)?,
    onDurable: @escaping @MainActor () -> Void
  ) async throws {
    guard acceptsWork else { throw CancellationError() }
    try await preferencesWriter.saveDurably(snapshot, merge: mergePending, onDurable: onDurable)
  }

  /// Serializes explicit profile saves and drops stale snapshots before they
  /// reach disk. A failed current snapshot stays pending so the next profile
  /// edit can retry the current in-memory library.
  @discardableResult
  func saveProfilesDurably(_ snapshot: [Profile]) async throws -> Bool {
    guard acceptsWork else { throw CancellationError() }
    let outcome = DurableProfilesSaveOutcome()
    let generation = queueProfiles(snapshot, durableOutcome: outcome)
    defer { durableProfilesOutcomes.removeValue(forKey: generation) }
    await outcome.wait()
    if let error = outcome.error { throw error }
    return outcome.savedCurrentSnapshot
  }

  func saveDevicePresetsDurably(_ snapshot: DeviceVolumePresets) async throws {
    guard acceptsWork else { throw CancellationError() }
    try await devicePresetsWriter.saveDurably(snapshot, merge: nil, onDurable: {})
  }

  func flush() async {
    await drain()
    let flushes: [(PersistenceStoreIdentifier, () async throws -> Void)] = [
      (.preferences, preferencesStore.flush),
      (.profiles, profileStore.flush),
      (.session, sessionStore.flush),
      (.deviceVolumePresets, devicePresetsStore.flush),
    ]
    for (store, flush) in flushes {
      do {
        try await flush()
      } catch {
        recordFailure(store: store, error: error, showWarning: false)
      }
    }
  }

  @discardableResult
  func beginShutdown() -> [Task<Void, Never>] {
    isShuttingDown = true
    var tasks = [preferencesWriter.cancel(), sessionWriter.cancel(), devicePresetsWriter.cancel()]
      .compactMap { $0 }
    if let profilesTask {
      profilesTask.cancel()
      tasks.append(profilesTask)
    }
    profilesTask = nil
    for outcome in durableProfilesOutcomes.values {
      outcome.complete(error: CancellationError())
    }
    durableProfilesOutcomes.removeAll()
    return tasks
  }

  func beginFinalization() {
    isFinalizing = true
  }

  func endFinalization() {
    isFinalizing = false
  }

  func finishShutdown() {
    isShuttingDown = true
    isFinalizing = false
    preferencesWriter.discardPending()
    pendingProfiles = nil
    pendingProfilesGeneration = nil
    sessionWriter.discardPending()
    devicePresetsWriter.discardPending()
    onFailure = nil
  }

  func recordFailure(
    store: PersistenceStoreIdentifier,
    error: Error,
    showWarning: Bool = true
  ) {
    let message = "\(store.displayName): \(error.localizedDescription)"
    failureHistory.append(message)
    let currentTime = now()
    let shouldWarn =
      showWarning
      && (lastWarningDate.map {
        currentTime.timeIntervalSince($0) >= warningDebounceInterval
      } ?? true)
    if shouldWarn { lastWarningDate = currentTime }
    onFailure?(
      AppStorePersistenceFailure(
        store: store,
        message: message,
        errorDescription: error.localizedDescription,
        shouldWarn: shouldWarn
      ))
  }

  private var acceptsWork: Bool { !isShuttingDown || isFinalizing }

  private func runProfiles() async {
    defer { profilesTask = nil }
    while let snapshot = pendingProfiles, let generation = pendingProfilesGeneration {
      pendingProfiles = nil
      pendingProfilesGeneration = nil
      do {
        try await profileStore.save(snapshot)
        if let outcome = durableProfilesOutcomes[generation] {
          outcome.savedCurrentSnapshot = generation == profilesSaveGeneration
          outcome.complete()
        }
      } catch {
        if generation == profilesSaveGeneration {
          pendingProfiles = snapshot
          pendingProfilesGeneration = generation
          durableProfilesOutcomes[generation]?.complete(error: error)
          recordFailure(
            store: .profiles,
            error: error,
            showWarning: durableProfilesOutcomes[generation] == nil
          )
          return
        }
        durableProfilesOutcomes[generation]?.complete()
      }
    }
  }

  @discardableResult
  private func queueProfiles(
    _ snapshot: [Profile],
    durableOutcome: DurableProfilesSaveOutcome? = nil
  ) -> UInt64 {
    profilesSaveGeneration &+= 1
    let generation = profilesSaveGeneration
    if let supersededGeneration = pendingProfilesGeneration {
      durableProfilesOutcomes[supersededGeneration]?.complete()
    }
    pendingProfiles = snapshot
    pendingProfilesGeneration = generation
    if let durableOutcome {
      durableProfilesOutcomes[generation] = durableOutcome
    }
    guard profilesTask == nil else { return generation }
    profilesTask = Task { @MainActor [weak self] in
      await self?.runProfiles()
    }
    return generation
  }
}

/// Writes one store's snapshots in the order they were taken, so an older
/// snapshot can never land after a newer one. A durable caller waits for the
/// write that covers its snapshot: its own, or a newer one that replaced it in
/// the queue before it reached disk.
@MainActor
private final class OrderedSnapshotWriter<Value> {
  private final class Waiter {
    let generation: UInt64
    let merge: (@MainActor (inout Value) -> Void)?
    let onDurable: @MainActor () -> Void
    var error: Error?
    var isComplete = false
    var resume: CheckedContinuation<Void, Never>?

    init(
      generation: UInt64,
      merge: (@MainActor (inout Value) -> Void)?,
      onDurable: @escaping @MainActor () -> Void
    ) {
      self.generation = generation
      self.merge = merge
      self.onDurable = onDurable
    }
  }

  private let write: @MainActor (Value) async throws -> Void
  var didSave: @MainActor (Value) -> Void = { _ in }
  var didFail: @MainActor (Error) -> Void = { _ in }
  private var pending: (value: Value, generation: UInt64)?
  private var generation: UInt64 = 0
  private var waiters: [Waiter] = []
  private(set) var task: Task<Void, Never>?

  init(write: @escaping @MainActor (Value) async throws -> Void) {
    self.write = write
  }

  var hasPending: Bool { pending != nil }

  func enqueue(_ value: Value) {
    queue(value)
    startIfNeeded()
  }

  /// `merge` is applied to every snapshot written until this one is durable,
  /// so a caller saving values it has not put in memory yet cannot be undone
  /// by a background snapshot taken from memory.
  func saveDurably(
    _ value: Value,
    merge: (@MainActor (inout Value) -> Void)?,
    onDurable: @escaping @MainActor () -> Void
  ) async throws {
    let waiter = Waiter(generation: queue(value), merge: merge, onDurable: onDurable)
    waiters.append(waiter)
    startIfNeeded()
    // Resumed by the write that covers this snapshot, not when the runner
    // finishes the later writes queued behind it.
    if !waiter.isComplete {
      await withCheckedContinuation { waiter.resume = $0 }
    }
    if let error = waiter.error { throw error }
  }

  /// Fails every waiting caller and stops tracking the runner.
  func cancel() -> Task<Void, Never>? {
    complete(through: generation, error: CancellationError())
    let cancelled = task
    task = nil
    cancelled?.cancel()
    return cancelled
  }

  func discardPending() {
    pending = nil
  }

  @discardableResult
  private func queue(_ value: Value) -> UInt64 {
    generation &+= 1
    pending = (value, generation)
    return generation
  }

  private func startIfNeeded() {
    guard task == nil, pending != nil else { return }
    task = Task { @MainActor [weak self] in
      await self?.run()
    }
  }

  private func run() async {
    defer { task = nil }
    while let next = pending {
      pending = nil
      var value = next.value
      for waiter in waiters { waiter.merge?(&value) }
      do {
        try await write(value)
        didSave(value)
        complete(through: next.generation, error: nil)
      } catch {
        // A newer snapshot is queued and includes this one; its write decides
        // what the waiting callers are told.
        if pending != nil, waiters.contains(where: { $0.generation <= next.generation }) {
          continue
        }
        if !complete(through: next.generation, error: error) {
          didFail(error)
        }
      }
    }
  }

  @discardableResult
  private func complete(through generation: UInt64, error: Error?) -> Bool {
    let finished = waiters.filter { $0.generation <= generation }
    guard !finished.isEmpty else { return false }
    waiters.removeAll { $0.generation <= generation }
    for waiter in finished {
      waiter.error = error
      waiter.isComplete = true
      defer {
        waiter.resume?.resume()
        waiter.resume = nil
      }
      guard error == nil else { continue }
      // A snapshot queued during this write was taken before `onDurable`
      // put the saved values in memory.
      if var queued = pending {
        waiter.merge?(&queued.value)
        pending = queued
      }
      waiter.onDurable()
    }
    return true
  }
}
