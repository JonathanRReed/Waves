import Foundation
import Testing
import WavesAudioCore

@testable import Waves

// The control surface is the foundation the Stream Deck plugin sits on, and the
// hardware lives on another machine. So the protocol is deliberately pure — no
// sockets, no Core Audio — and everything that can go wrong on the wire is
// provable here, without a device.

// MARK: - Framing

@Test func codecSplitsOnNewlinesAndToleratesPartialWrites() throws {
  var codec = ControlCodec()

  // A socket hands you arbitrary chunks, not lines. Half a line yields nothing.
  #expect(try codec.append(Data(#"{"cmd":"hel"#.utf8)).isEmpty)

  let lines = try codec.append(Data("lo\"}\n{\"cmd\":\"list-apps\"}\n".utf8))
  #expect(lines.count == 2)
  #expect(ControlCodec.decode(lines[0])?.cmd == .hello)
  #expect(ControlCodec.decode(lines[1])?.cmd == .listApps)
}

@Test func codecToleratesCRLFAndBlankLines() throws {
  var codec = ControlCodec()
  let lines = try codec.append(Data("{\"cmd\":\"hello\"}\r\n\n\n{\"cmd\":\"subscribe\"}\n".utf8))
  // Blank keepalive lines are skipped rather than treated as malformed.
  #expect(lines.count == 2)
  #expect(ControlCodec.decode(lines[0])?.cmd == .hello)
  #expect(ControlCodec.decode(lines[1])?.cmd == .subscribe)
}

@Test func codecEnforcesTheLimitPerFrameInsteadOfPerRead() throws {
  var codec = ControlCodec()
  let validPrefix = Data(repeating: 0x41, count: ControlProtocol.maximumLineBytes - 1)
  #expect(try codec.append(validPrefix).isEmpty)

  // A kernel read may complete the current near-limit frame and include the
  // next frame. The aggregate read buffer is larger than one frame, but neither
  // individual frame is oversized.
  let lines = try codec.append(Data("\n{}\n".utf8))
  #expect(lines == [validPrefix, Data("{}".utf8)])
}

@Test func codecRejectsOversizedCompletedFramesAndUnterminatedTails() {
  var completed = ControlCodec()
  let oversizedFrame =
    Data(repeating: 0x41, count: ControlProtocol.maximumLineBytes + 1) + Data("\n{}\n".utf8)
  #expect(throws: ControlCodecError.lineTooLong) {
    _ = try completed.append(oversizedFrame)
  }

  var unterminated = ControlCodec()
  let oversizedTail = Data(repeating: 0x41, count: ControlProtocol.maximumLineBytes + 1)
  #expect(throws: ControlCodecError.lineTooLong) {
    _ = try unterminated.append(oversizedTail)
  }
}

@Test func controlRequestDecodePreservesFiniteFloatInputs() throws {
  let request = try JSONDecoder().decode(
    ControlRequest.self, from: Data(#"{"cmd":"adjust-volume","volume":0.25,"delta":-0.5}"#.utf8))
  #expect(request.volume == 0.25)
  #expect(request.delta == -0.5)
}

@Test func boundedRequestIDScanPreservesCorrelationWithoutDecoding() {
  #expect(ControlCodec.requestIDPrefix(Data(#"{"id":42,"cmd":"hello"}"#.utf8)) == 42)
  #expect(ControlCodec.requestIDPrefix(Data(#"{"cmd":"hello","id":-7}"#.utf8)) == -7)
  #expect(ControlCodec.requestIDPrefix(Data(#"{"app":"id","id":42}"#.utf8)) == 42)
  #expect(ControlCodec.requestIDPrefix(Data(#"{"id":"42","cmd":"hello"}"#.utf8)) == nil)
  #expect(ControlCodec.requestIDPrefix(Data(#"{"cmd":"hello"}"#.utf8)) == nil)
}

@Test func requestIDScanHasABoundedWorkLimit() {
  let padding = String(repeating: " ", count: ControlCodec.maximumRequestIDScanBytes)
  let line = Data("{\"client\":\"\(padding)\",\"id\":99,\"cmd\":\"hello\"}".utf8)
  #expect(ControlCodec.requestIDPrefix(line) == nil)
}

@Test func protocolV1GoldenNamesAndRepresentativeResponsesStayStable() throws {
  #expect(ControlProtocol.version == 1)
  #expect(
    ControlCommand.allCases.map(\.rawValue) == [
      "hello", "list-apps", "get-icon", "set-volume", "adjust-volume", "set-mute", "toggle-mute",
      "subscribe", "unsubscribe", "apply-profile", "refresh", "set-boost",
    ])
  #expect(ControlEvent.allCases.map(\.rawValue) == ["app-changed", "apps-changed"])
  #expect(
    [
      ControlError.unsupportedProtocol, .malformedRequest, .missingParameter, .unknownApp, .appExcluded,
      .audioNotRunning, .rateLimited, .notPermitted, .unknownCommand, .invalidParameter, .unknownProfile,
      .routeUnavailable, .notApplied,
    ].map(\.rawValue) == [
      "unsupported-protocol", "malformed-request", "missing-parameter", "unknown-app", "app-excluded",
      "audio-not-running", "rate-limited", "not-permitted", "unknown-command", "invalid-parameter",
      "unknown-profile", "route-unavailable", "not-applied",
    ])

  let hello = try #require(
    ControlCodec.encode(
      ControlResponse(
        id: 7, ok: true, protocolVersion: 1, appVersion: "1.5.0", build: "13")))
  let failure = try #require(ControlCodec.encode(.failure(id: 8, .notPermitted)))
  #expect(String(decoding: hello, as: UTF8.self).contains(#""protocol":1"#))
  #expect(String(decoding: failure, as: UTF8.self).contains(#""error":"not-permitted"#))
}

@Test func writePumpRetainsEveryByteAcrossPartialWriteAndWouldBlock() {
  var pump = ControlWritePump()
  let acceptedFirst = pump.enqueue(Data("abcdef".utf8))
  let acceptedSecond = pump.enqueue(Data("gh".utf8))
  #expect(acceptedFirst)
  #expect(acceptedSecond)

  var attempts = 0
  var observed = Data()
  let first = pump.drain { frame, offset in
    attempts += 1
    guard attempts == 1 else { return .wouldBlock }
    observed.append(frame.dropFirst(offset).prefix(2))
    return .written(2)
  }
  #expect(first == .blocked)
  #expect(pump.queuedByteCount == 6)

  let second = pump.drain { frame, offset in
    observed.append(frame.dropFirst(offset))
    return .written(frame.count - offset)
  }
  #expect(second == .empty)
  #expect(observed == Data("abcdefgh".utf8))
  #expect(pump.queuedByteCount == 0)
}

@Test func writePumpClosesInsteadOfExceedingTheTwoMiBQueueLimit() {
  var pump = ControlWritePump()
  let acceptedAtLimit = pump.enqueue(Data(repeating: 1, count: ControlProtocol.maximumQueuedOutputBytes))
  let acceptedPastLimit = pump.enqueue(Data([2]))
  #expect(acceptedAtLimit)
  #expect(!acceptedPastLimit)
}

// MARK: - Rate limiting

@Test func rateLimiterCannotBankUnlimitedTokensWhileIdle() {
  var limiter = ControlRateLimiter(now: 0)
  // An hour of silence must not buy an hour's worth of burst.
  var granted = 0
  while limiter.allow(now: 3_600) { granted += 1 }
  #expect(granted == ControlRateLimiter.burst)
}

@Test func inboundAdmissionDoesNotRefillTwiceWhenTheClockStepsBackAndReturns() {
  var admission = ControlInboundAdmission(
    frameBurst: 2,
    frameRefillPerSecond: 1,
    byteBurst: 1_000_000,
    byteRefillPerSecond: 1_000_000,
    maximumAbuseStrikes: 100,
    now: 100
  )
  let frame = Data(#"{"cmd":"hello"}"#.utf8)
  var admitted: [Bool] = []
  for now: TimeInterval in [100, 100, 100, 40, 100, 101, 101] {
    if case .request = admission.classify(frame, now: now) {
      admitted.append(true)
    } else {
      admitted.append(false)
    }
  }
  // The fifth reading returns to 100 after a step back to 40: no real time
  // passed, so nothing may have been refilled.
  #expect(admitted == [true, true, false, false, false, true, false])
}

@Test(arguments: [Double.nan, Double.infinity, -Double.infinity])
func inboundAdmissionFrameBudgetRejectsNonFiniteTimeInputsAndRecovers(nonFiniteNow: Double) {
  var admission = ControlInboundAdmission(now: 0)
  let frame = Data(#"{"cmd":"hello"}"#.utf8)

  // 1. Drain frame budget at t = 0
  for _ in 0..<ControlRateLimiter.burst {
    let decision = admission.classify(frame, now: 0)
    guard case .request = decision else {
      Issue.record("Expected request admission during burst, got \(decision)")
      return
    }
  }

  // Further request at t = 0 is rate limited
  let exhaustedDecision = admission.classify(frame, now: 0)
  guard case .failure(_, let error, _) = exhaustedDecision else {
    Issue.record("Expected rateLimited error at t=0, got \(exhaustedDecision)")
    return
  }
  #expect(error == .rateLimited)

  // 2. Supply non-finite timestamp
  let nonFiniteDecision = admission.classify(frame, now: nonFiniteNow)
  guard case .failure(_, let nonFiniteError, _) = nonFiniteDecision else {
    Issue.record("Expected rateLimited failure for non-finite timestamp, got \(nonFiniteDecision)")
    return
  }
  #expect(nonFiniteError == .rateLimited)

  // 3. Advance to t = 1.0 and verify exact refill count
  var refilledFrames = 0
  for _ in 0..<(Int(ControlRateLimiter.refillPerSecond) + 10) {
    let decision = admission.classify(frame, now: 1.0)
    if case .request = decision {
      refilledFrames += 1
    } else if case .failure(_, let err, _) = decision {
      #expect(err == .rateLimited)
      break
    } else {
      Issue.record("Unexpected decision: \(decision)")
      break
    }
  }
  #expect(refilledFrames == Int(ControlRateLimiter.refillPerSecond))

  // 4. Also test admission initialized with non-finite timestamp (drain & exact refill)
  var badInitAdmission = ControlInboundAdmission(now: nonFiniteNow)
  for _ in 0..<ControlRateLimiter.burst {
    let decision = badInitAdmission.classify(frame, now: 0)
    guard case .request = decision else {
      Issue.record("Expected request admission for bad init during burst, got \(decision)")
      return
    }
  }
  let badInitExhausted = badInitAdmission.classify(frame, now: 0)
  guard case .failure(_, let badInitError, _) = badInitExhausted else {
    Issue.record("Expected rateLimited error for bad init at t=0, got \(badInitExhausted)")
    return
  }
  #expect(badInitError == .rateLimited)

  let badInitNonFinite = badInitAdmission.classify(frame, now: nonFiniteNow)
  guard case .failure(_, let badInitNFError, _) = badInitNonFinite else {
    Issue.record("Expected rateLimited error for bad init non-finite now, got \(badInitNonFinite)")
    return
  }
  #expect(badInitNFError == .rateLimited)

  var badInitRefilledFrames = 0
  for _ in 0..<(Int(ControlRateLimiter.refillPerSecond) + 10) {
    let decision = badInitAdmission.classify(frame, now: 1.0)
    if case .request = decision {
      badInitRefilledFrames += 1
    } else if case .failure(_, let err, _) = decision {
      #expect(err == .rateLimited)
      break
    } else {
      Issue.record("Unexpected decision: \(decision)")
      break
    }
  }
  #expect(badInitRefilledFrames == Int(ControlRateLimiter.refillPerSecond))
}

@Test(arguments: [Double.nan, Double.infinity, -Double.infinity])
func inboundAdmissionByteBudgetRejectsNonFiniteTimeInputsAndRecovers(nonFiniteNow: Double) {
  // Use a small, deterministic custom byte budget below the 64 KB line limit
  let byteBurst = 1000
  let byteRefill = 500.0
  let basePayload = "{\"cmd\":\"hello\",\"client\":\"\"}"
  let baseCount = Data(basePayload.utf8).count
  let hundredBytePayload = "{\"cmd\":\"hello\",\"client\":\"" + String(repeating: "a", count: 100 - baseCount) + "\"}"
  let hundredByteFrame = Data(hundredBytePayload.utf8)
  #expect(hundredByteFrame.count == 100)

  // 1. Normal initialization test
  var admission = ControlInboundAdmission(
    frameBurst: 100,
    frameRefillPerSecond: 100.0,
    byteBurst: byteBurst,
    byteRefillPerSecond: byteRefill,
    maximumAbuseStrikes: 100,
    now: 0
  )

  // Drain byte bucket at t = 0: 1000 byte capacity / 100 bytes per frame = 10 frames
  for _ in 0..<10 {
    let decision = admission.classify(hundredByteFrame, now: 0)
    guard case .request = decision else {
      Issue.record("Expected byte burst request admission, got \(decision)")
      return
    }
  }

  // 11th frame exceeds byte budget at t = 0
  let byteExhausted = admission.classify(hundredByteFrame, now: 0)
  guard case .failure(_, let byteError, _) = byteExhausted else {
    Issue.record("Expected rateLimited error when byte budget exhausted, got \(byteExhausted)")
    return
  }
  #expect(byteError == .rateLimited)

  // Non-finite timestamp rejected
  let nonFiniteDecision = admission.classify(hundredByteFrame, now: nonFiniteNow)
  guard case .failure(_, let nonFiniteError, _) = nonFiniteDecision else {
    Issue.record("Expected rateLimited error for non-finite timestamp, got \(nonFiniteDecision)")
    return
  }
  #expect(nonFiniteError == .rateLimited)

  // Advance to t = 1.0: 500 bytes refilled / 100 bytes per frame = exactly 5 frames admitted
  var refilledByteFrames = 0
  for _ in 0..<10 {
    let decision = admission.classify(hundredByteFrame, now: 1.0)
    if case .request = decision {
      refilledByteFrames += 1
    } else if case .failure(_, let err, _) = decision {
      #expect(err == .rateLimited)
      break
    } else {
      Issue.record("Unexpected decision: \(decision)")
      break
    }
  }
  #expect(refilledByteFrames == 5)

  // 2. Bad initialization test
  var badInitAdmission = ControlInboundAdmission(
    frameBurst: 100,
    frameRefillPerSecond: 100.0,
    byteBurst: byteBurst,
    byteRefillPerSecond: byteRefill,
    maximumAbuseStrikes: 100,
    now: nonFiniteNow
  )

  for _ in 0..<10 {
    let decision = badInitAdmission.classify(hundredByteFrame, now: 0)
    guard case .request = decision else {
      Issue.record("Expected byte burst request admission for bad init, got \(decision)")
      return
    }
  }

  let badInitByteExhausted = badInitAdmission.classify(hundredByteFrame, now: 0)
  guard case .failure(_, let badInitByteErr, _) = badInitByteExhausted else {
    Issue.record("Expected rateLimited error for bad init byte budget exhausted, got \(badInitByteExhausted)")
    return
  }
  #expect(badInitByteErr == .rateLimited)

  let badInitNonFinite = badInitAdmission.classify(hundredByteFrame, now: nonFiniteNow)
  guard case .failure(_, let badInitNFErr, _) = badInitNonFinite else {
    Issue.record("Expected rateLimited error for bad init non-finite timestamp, got \(badInitNonFinite)")
    return
  }
  #expect(badInitNFErr == .rateLimited)

  var badInitRefilledByteFrames = 0
  for _ in 0..<10 {
    let decision = badInitAdmission.classify(hundredByteFrame, now: 1.0)
    if case .request = decision {
      badInitRefilledByteFrames += 1
    } else if case .failure(_, let err, _) = decision {
      #expect(err == .rateLimited)
      break
    } else {
      Issue.record("Unexpected decision: \(decision)")
      break
    }
  }
  #expect(badInitRefilledByteFrames == 5)
}

// MARK: - State pushes

@MainActor
@Test func aMuteMadeInsideWavesReachesSubscribers() async {
  // The whole point: a Stream Deck key must show the truth even when the change
  // was made with the mouse, by a profile, or by a shortcut.
  let store = await makeControlStoreFixture()
  var pushes: [ControlResponse] = []
  store.controlBroadcast = { pushes.append($0) }

  // First call establishes the baseline (as a roster change).
  store.broadcastControlStateIfChanged()
  pushes.removeAll()

  let app = try! #require(store.controlApp(forID: "com.example.render"))
  store.setMuted(true, for: app)
  store.broadcastControlStateIfChanged()

  let changed = pushes.compactMap(\.changed)
  #expect(changed.count == 1, "expected exactly one app-changed push, got \(pushes.count)")
  #expect(changed.first?.id == "com.example.render")
  #expect(changed.first?.muted == true)
}

@MainActor
@Test func anUnchangedRosterPushesNothing() async {
  let store = await makeControlStoreFixture()
  var pushes: [ControlResponse] = []
  store.controlBroadcast = { pushes.append($0) }

  store.broadcastControlStateIfChanged()
  pushes.removeAll()

  // Nothing moved, so a client must not be woken. This runs on every poll tick.
  store.broadcastControlStateIfChanged()
  store.broadcastControlStateIfChanged()
  #expect(pushes.isEmpty, "a steady scene must be silent, got \(pushes.count) pushes")
}

@MainActor
@Test func aNewSubscriberStartsFromAFreshBaseline() async {
  let store = await makeControlStoreFixture()
  var pushes: [ControlResponse] = []
  store.controlBroadcast = { pushes.append($0) }
  store.broadcastControlStateIfChanged()

  // The client disconnects...
  store.controlBroadcast = nil
  store.broadcastControlStateIfChanged()

  // ...and a new one attaches. It must be told the roster, not diffed against
  // state it never saw.
  pushes.removeAll()
  store.controlBroadcast = { pushes.append($0) }
  store.broadcastControlStateIfChanged()
  #expect(pushes.contains { $0.event == .appsChanged })
}
