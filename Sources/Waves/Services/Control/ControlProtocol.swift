import Foundation

/// The wire format spoken over Waves's control socket.
///
/// Newline-delimited JSON, one object per line, UTF-8. Requests carry a
/// client-chosen `id` and responses echo it, so a client can have several in
/// flight. Unsolicited state pushes carry `event` and no `id`.
///
/// Everything here is pure: no sockets, no `AppStore`, no Core Audio. That is
/// deliberate — it makes the entire protocol testable without opening a file
/// descriptor, which matters because the first real client (a Stream Deck
/// plugin) lives on hardware that cannot be tested from here.
enum ControlProtocol {
  /// Bumped only for a breaking change. `hello` refuses a client asking for a
  /// version this build does not speak, so a mismatch is a clear error rather
  /// than a mystery, and an old plugin against a new app fails loudly.
  static let version = 1

  /// A line longer than this is refused and the connection closed. Commands are
  /// tiny; anything approaching this is either a bug or an attempt to exhaust
  /// memory. Icon *responses* can be larger — this bounds input only.
  static let maximumLineBytes = 64 * 1024

  /// A slow control surface cannot retain unbounded replies. This includes the
  /// unwritten tail of a partially written frame.
  static let maximumQueuedOutputBytes = 2 * 1024 * 1024
}

// MARK: - Requests

/// A command name. Closed set, so an unknown command is rejected by decoding
/// rather than reaching any handler.
///
/// Protocol 1 only grows: new cases are appended, never renamed. `hello`
/// advertises the whole set so a client can tell what this build accepts.
enum ControlCommand: String, Codable, CaseIterable, Sendable {
  case hello
  case listApps = "list-apps"
  case getIcon = "get-icon"
  case setVolume = "set-volume"
  case adjustVolume = "adjust-volume"
  case setMute = "set-mute"
  case toggleMute = "toggle-mute"
  case subscribe
  case unsubscribe
  // Added in Waves 1.8.0.
  case applyProfile = "apply-profile"
  case refresh
  case setBoost = "set-boost"
  case listProfiles = "list-profiles"
}

struct ControlRequest: Codable, Equatable, Sendable {
  static let maximumClientNameLength = 256
  static let maximumAppIDLength = 256

  var id: Int?
  var cmd: ControlCommand
  /// Logical app identifier — the same stable key Waves persists everywhere
  /// else, so a Stream Deck binding survives the app quitting and relaunching.
  var app: String?
  /// Absolute volume, 0…1, for `set-volume`.
  var volume: Float?
  /// Relative change for `adjust-volume`. A dial emits a stream of rotate
  /// events; sending a delta means the client never has to read-then-write,
  /// which would race itself on a fast twist and overshoot.
  var delta: Float?
  var muted: Bool?
  var confirm: Bool?
  /// Boost multiplier for `set-boost`. Validated by the handler, never clamped.
  var boost: Float?
  /// Profile name for `apply-profile`, matched like `waves://apply-profile`.
  var profile: String?
  /// Client name, for logging. Free text, bounded on decode.
  var client: String?
  var protocolVersion: Int?

  enum CodingKeys: String, CodingKey {
    case id, cmd, app, volume, delta, muted, confirm, boost, profile, client
    case protocolVersion = "protocol"
  }

  init(
    id: Int? = nil,
    cmd: ControlCommand,
    app: String? = nil,
    volume: Float? = nil,
    delta: Float? = nil,
    muted: Bool? = nil,
    confirm: Bool? = nil,
    boost: Float? = nil,
    profile: String? = nil,
    client: String? = nil,
    protocolVersion: Int? = nil
  ) {
    self.id = id
    self.cmd = cmd
    self.app = app
    // Guard against non-finite floating point values (NaN, Infinity)
    self.volume = volume.flatMap { $0.isFinite ? $0 : nil }
    self.delta = delta.flatMap { $0.isFinite ? $0 : nil }
    self.muted = muted
    self.confirm = confirm
    self.boost = boost
    self.profile = profile
    self.client = client.map { String($0.prefix(Self.maximumClientNameLength)) }
    self.protocolVersion = protocolVersion
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decodeIfPresent(Int.self, forKey: .id)
    let rawCommand = try container.decode(String.self, forKey: .cmd)
    guard let command = ControlCommand(rawValue: rawCommand) else {
      throw ControlRequestDecodingError.unknownCommand
    }
    cmd = command
    let rawApp = try container.decodeIfPresent(String.self, forKey: .app)
    guard rawApp.map({ $0.count <= Self.maximumAppIDLength }) ?? true else {
      throw DecodingError.dataCorruptedError(
        forKey: .app,
        in: container,
        debugDescription: "app identifier exceeds 256 characters"
      )
    }
    app = rawApp
    // Guard against non-finite floating point values (NaN, Infinity) on decode
    let rawVolume = try container.decodeIfPresent(Float.self, forKey: .volume)
    volume = rawVolume.flatMap { $0.isFinite ? $0 : nil }
    let rawDelta = try container.decodeIfPresent(Float.self, forKey: .delta)
    delta = rawDelta.flatMap { $0.isFinite ? $0 : nil }
    muted = try container.decodeIfPresent(Bool.self, forKey: .muted)
    confirm = try container.decodeIfPresent(Bool.self, forKey: .confirm)
    boost = try container.decodeIfPresent(Float.self, forKey: .boost)
    profile = try container.decodeIfPresent(String.self, forKey: .profile)
    let rawClient = try container.decodeIfPresent(String.self, forKey: .client)
    client = rawClient.map { String($0.prefix(Self.maximumClientNameLength)) }
    protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion)
  }
}

/// A well-formed request naming a command this build does not know. Kept
/// apart from malformed input so a newer client gets `unknown-command`, which it
/// can show, and is not penalised as though it were abusive.
enum ControlRequestDecodingError: Error, Equatable {
  case unknownCommand
}

// MARK: - Responses

/// A machine-readable failure. Clients branch on these; the human-readable
/// `message` is for logs and for surfacing in a plugin's UI.
enum ControlError: String, Codable, Equatable, Sendable {
  case unsupportedProtocol = "unsupported-protocol"
  case malformedRequest = "malformed-request"
  case missingParameter = "missing-parameter"
  case unknownApp = "unknown-app"
  case appExcluded = "app-excluded"
  case audioNotRunning = "audio-not-running"
  case rateLimited = "rate-limited"
  case notPermitted = "not-permitted"
  // Added in Waves 1.8.0.
  case unknownCommand = "unknown-command"
  case invalidParameter = "invalid-parameter"
  case unknownProfile = "unknown-profile"
  case routeUnavailable = "route-unavailable"
  case notApplied = "not-applied"

  var message: String {
    switch self {
    case .unsupportedProtocol:
      "This version of Waves does not speak that protocol version."
    case .malformedRequest:
      "The request could not be understood."
    case .missingParameter:
      "The request is missing a required parameter."
    case .unknownApp:
      "Waves does not know an app with that identifier."
    case .appExcluded:
      "That app is excluded from Waves."
    case .audioNotRunning:
      "Waves is not managing audio yet. Finish setup in Waves."
    case .rateLimited:
      "Too many commands. Slow down."
    case .notPermitted:
      "External control is turned off. Turn it on in Waves \u{25B8} Settings \u{25B8} Shortcuts & Automation."
    case .unknownCommand:
      "This version of Waves does not know that command. Update Waves to use it."
    case .invalidParameter:
      "A value in the request is outside the range Waves accepts."
    case .unknownProfile:
      "Waves does not have a profile with that name."
    case .routeUnavailable:
      "Waves can't change that for this app right now. Wave Link or route recovery controls its audio."
    case .notApplied:
      "Waves could not apply the change. Waves shows the details."
    }
  }
}

/// What one `apply-profile` did, counted over the profile's apps that carry
/// levels.
struct ControlProfileResult: Codable, Equatable, Sendable {
  var name: String
  /// Set now, or already at those levels.
  var applied: Int
  /// Not running; levels saved and applied when the app next opens.
  var savedForLater: Int
  /// Excluded from Waves, so deliberately left alone.
  var skipped: Int
  /// Could not be set, or a newer change replaced it first.
  var failed: Int
  /// Levels set, but the profile's EQ or output for the app was not: the
  /// output device is not connected, or another router controls the app.
  var partial = 0
}

/// One app, as the control surface describes it.
struct ControlApp: Codable, Equatable, Sendable {
  var id: String
  var name: String
  var running: Bool
  var muted: Bool
  var volume: Float
  /// Producing audio right now (no linger), so a key can show "playing".
  var live: Bool
  /// Waves owns this app's route, so volume and mute will actually take effect.
  var managed: Bool
}

struct ControlResponse: Codable, Equatable, Sendable {
  var id: Int?
  var ok: Bool
  var error: ControlError?
  var message: String?
  var event: ControlEvent?

  var protocolVersion: Int?
  var app: String?
  var appVersion: String?
  var build: String?
  var apps: [ControlApp]?
  /// The app this response is about, for a single-app change push.
  var changed: ControlApp?
  var volume: Float?
  var muted: Bool?
  var boost: Float?
  var profile: ControlProfileResult?
  var profiles: [String]?
  /// Every command this build accepts, in `hello`. Absent from builds before
  /// 1.8.0, which accept only the original nine.
  var commands: [String]?
  var confirmVolumeAndMute: Bool?
  /// Base64 PNG. Separate from `list-apps` because icons are the heaviest field
  /// and a client needs them once per app, not on every list.
  var icon: String?

  enum CodingKeys: String, CodingKey {
    case id, ok, error, message, event, app, apps, changed, volume, muted, icon
    case boost, profile, profiles, commands, confirmVolumeAndMute
    case protocolVersion = "protocol"
    case appVersion = "appVersion"
    case build
  }

  static func success(id: Int?) -> ControlResponse {
    ControlResponse(id: id, ok: true)
  }

  static func failure(id: Int?, _ error: ControlError) -> ControlResponse {
    ControlResponse(id: id, ok: false, error: error, message: error.message)
  }
}

/// Unsolicited pushes, sent only to subscribed connections.
enum ControlEvent: String, Codable, CaseIterable, Equatable, Sendable {
  /// One app's state moved — mute, volume, or whether it is live.
  case appChanged = "app-changed"
  /// The roster itself changed: an app launched, quit, or was excluded. The
  /// client should re-list rather than being sent the whole set unprompted.
  case appsChanged = "apps-changed"
}

// MARK: - Codec

/// Frames and parses newline-delimited JSON.
///
/// Kept separate from the socket so the framing rules — which are where line
/// protocols usually go wrong — can be tested directly.
struct ControlCodec {
  /// A throttled request must not pay the cost of full JSON decoding, but a
  /// normal client still needs the response id to resolve its pending command.
  /// Requests are flat objects, so a small top-level prefix scan preserves that
  /// correlation while keeping hostile work strictly bounded.
  static let maximumRequestIDScanBytes = 512

  private var buffer = Data()

  /// Feeds received bytes and returns whatever complete lines they produced.
  ///
  /// Throws `.lineTooLong` if a single line exceeds the cap, which the caller
  /// must treat as fatal for that connection: a client that cannot frame
  /// correctly will not recover, and buffering more would be the memory
  /// exhaustion the cap exists to prevent.
  mutating func append(_ data: Data) throws -> [Data] {
    buffer.append(data)

    var lines: [Data] = []
    var lineStart = buffer.startIndex
    while let newline = buffer[lineStart...].firstIndex(of: 0x0A) {
      let line = buffer[lineStart..<newline]
      guard line.count <= ControlProtocol.maximumLineBytes else {
        throw ControlCodecError.lineTooLong
      }
      // Tolerate CRLF and skip blank keepalive lines rather than erroring.
      var trimmed = Data(line)
      if trimmed.last == 0x0D { trimmed.removeLast() }
      if !trimmed.isEmpty { lines.append(trimmed) }
      lineStart = buffer.index(after: newline)
    }

    let tail = buffer[lineStart...]
    guard tail.count <= ControlProtocol.maximumLineBytes else {
      throw ControlCodecError.lineTooLong
    }
    buffer = Data(tail)
    return lines
  }

  static func decode(_ line: Data) -> ControlRequest? {
    if case let .request(request) = decodeRequest(line) { return request }
    return nil
  }

  enum DecodeResult: Equatable {
    case request(ControlRequest)
    case unknownCommand
    case malformed
  }

  static func decodeRequest(_ line: Data) -> DecodeResult {
    do {
      return .request(try JSONDecoder().decode(ControlRequest.self, from: line))
    } catch ControlRequestDecodingError.unknownCommand {
      return .unknownCommand
    } catch {
      return .malformed
    }
  }

  static func requestIDPrefix(_ line: Data) -> Int? {
    let bytes = Array(line.prefix(maximumRequestIDScanBytes))
    var index = 0
    var depth = 0

    func isWhitespace(_ byte: UInt8) -> Bool {
      byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x7B || byte == 0x5B {
        depth += 1
        index += 1
        continue
      }
      if byte == 0x7D || byte == 0x5D {
        depth = max(0, depth - 1)
        index += 1
        continue
      }
      guard byte == 0x22 else {
        index += 1
        continue
      }

      index += 1
      var key: [UInt8] = []
      var hasEscape = false
      while index < bytes.count, bytes[index] != 0x22 {
        if bytes[index] == 0x5C {
          hasEscape = true
          index += 1
          guard index < bytes.count else { return nil }
        }
        if key.count < 3 { key.append(bytes[index]) }
        index += 1
      }
      guard index < bytes.count else { return nil }
      index += 1

      guard depth == 1, !hasEscape, key == [0x69, 0x64] else { continue }
      while index < bytes.count, isWhitespace(bytes[index]) { index += 1 }
      guard index < bytes.count, bytes[index] == 0x3A else { continue }
      index += 1
      while index < bytes.count, isWhitespace(bytes[index]) { index += 1 }

      let numberStart = index
      if index < bytes.count, bytes[index] == 0x2D { index += 1 }
      let digitStart = index
      while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 {
        index += 1
      }
      guard index > digitStart else { return nil }
      if index < bytes.count {
        let terminator = bytes[index]
        guard isWhitespace(terminator) || terminator == 0x2C || terminator == 0x7D else {
          return nil
        }
      }

      return Int(String(decoding: bytes[numberStart..<index], as: UTF8.self))
    }

    return nil
  }

  static func encode(_ response: ControlResponse) -> Data? {
    guard var data = try? JSONEncoder().encode(response) else { return nil }
    data.append(0x0A)
    return data
  }
}

enum ControlCodecError: Error, Equatable {
  case lineTooLong
}
