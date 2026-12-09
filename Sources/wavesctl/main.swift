import Foundation
import WavesControlClient

private let socketPath =
  ProcessInfo.processInfo.environment["WAVES_CONTROL_SOCKET"]
  ?? NSHomeDirectory() + "/Library/Application Support/Waves/control.sock"

private let usage = WavesCTLUsage.text

private func fail(_ message: String, code: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(code)
}

private func describe(_ response: [String: JSONValue]) {
  guard response["ok"]?.boolValue == false else { return }
  let code = WavesCTLTerminalText.sanitized(response["error"]?.stringValue ?? "unknown")
  let message = response["message"]?.stringValue.map(WavesCTLTerminalText.sanitized) ?? ""
  fail(message.isEmpty ? "error: \(code)" : "error: \(code)\n\(message)")
}

/// Every line that carries daemon-supplied text goes through the sanitizer
/// before it reaches the terminal.
private func emit(_ line: String) {
  FileHandle.standardOutput.write(Data((WavesCTLTerminalText.sanitized(line) + "\n").utf8))
}

var arguments = Array(CommandLine.arguments.dropFirst())
let confirm = arguments.first == "--confirm"
if confirm { arguments.removeFirst() }

let command: WavesCTLCommand
do {
  command = try WavesCTLCommand.parse(arguments)
} catch let error as WavesCTLValidationError {
  fail("\(error.description)\n\n\(usage)", code: 2)
} catch {
  fail("Invalid command.\n\n\(usage)", code: 2)
}

if confirm, !command.supportsConfirmation {
  fail("--confirm requires volume, nudge, mute, unmute or toggle.", code: 2)
}

if command == .help {
  print(usage)
  exit(0)
}

do {
  let timeout = confirm ? WavesControlProtocol.longCommandTimeoutSeconds : command.ioTimeoutSeconds
  let client = try WavesControlSocketClient(path: socketPath, ioTimeoutSeconds: timeout)
  let hello = try client.request([
    "id": .number(0), "cmd": .string("hello"), "client": .string("wavesctl"),
    "protocol": .number(1),
  ])
  describe(hello)
  let capabilities = WavesControlCapabilities(hello: hello)
  if confirm, !capabilities.confirmsVolumeAndMute {
    fail("This version of Waves does not support --confirm. Update Waves to use it.")
  }
  if let serverCommand = command.serverCommand, let message = capabilities.unsupportedMessage(for: serverCommand) {
    fail(WavesCTLTerminalText.sanitized(message))
  }
  var request = command.request(id: 1)
  if confirm { request["confirm"] = .bool(true) }

  switch command {
  case .apps:
    let response = try client.request(request)
    describe(response)
    let apps = response["apps"]?.arrayValue?.compactMap(\.objectValue) ?? []
    guard !apps.isEmpty else {
      print("Waves is not showing any apps right now.")
      exit(0)
    }
    let width = apps.compactMap { $0["id"]?.stringValue?.count }.max() ?? 0
    for app in apps {
      let id = app["id"]?.stringValue ?? "?"
      let name = app["name"]?.stringValue ?? "?"
      let flags = [
        app["muted"]?.boolValue == true ? "muted" : nil,
        app["live"]?.boolValue == true ? "live" : nil,
        app["managed"]?.boolValue == true ? "managed" : nil,
      ].compactMap { $0 }.joined(separator: " ")
      emit(
        "\(id.padding(toLength: max(width, id.count), withPad: " ", startingAt: 0))  "
          + "\(String(format: "%3d", WavesCTLDisplay.percentage(app["volume"])))%  \(name)  \(flags)")
    }

  case .icon:
    let response = try client.request(request)
    describe(response)
    emit(response["icon"]?.stringValue ?? "(no icon)")

  case .volume(_, let requested):
    let response = try client.request(request)
    describe(response)
    print("volume: \(response["volume"]?.numberValue ?? requested)")

  case .nudge:
    let response = try client.request(request)
    describe(response)
    print("volume: \(response["volume"]?.numberValue ?? 0)")

  case .mute(_, _):
    let response = try client.request(request)
    describe(response)
    print("muted: \(response["muted"]?.boolValue ?? false)")

  case .toggle:
    let response = try client.request(request)
    describe(response)
    print("muted: \(response["muted"]?.boolValue ?? false)")

  case .boost(_, let requested):
    let response = try client.request(request)
    describe(response)
    print("boost: \(response["boost"]?.numberValue ?? requested)x")

  case .profiles:
    let response = try client.request(request)
    describe(response)
    for name in response["profiles"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
      emit(name)
    }

  case .profile:
    let response = try client.request(request)
    let counts = response["profile"]?.objectValue
    if let counts {
      let parts = [
        ("applied", "applied"), ("partial", "levels only"), ("savedForLater", "saved for later"),
        ("skipped", "skipped"), ("failed", "failed"),
      ]
      .compactMap { key, label -> String? in
        guard let count = counts[key]?.numberValue, count > 0 else { return nil }
        return "\(Int(count)) \(label)"
      }
      emit("profile: \(counts["name"]?.stringValue ?? "?")\(parts.isEmpty ? "" : " (" + parts.joined(separator: ", ") + ")")")
    }
    describe(response)

  case .refresh:
    let response = try client.request(request)
    describe(response)
    print("refreshed: \(response["apps"]?.arrayValue?.count ?? 0) apps")

  case .help:
    print(usage)

  case .watch:
    describe(try client.request(request))
    try client.setReadTimeout(seconds: 0)
    emit("Watching Waves. Press Ctrl-C to stop.")
    while true {
      let event = try client.receive()
      guard let name = event["event"]?.stringValue else { continue }
      if let changed = event["changed"]?.objectValue {
        let id = changed["id"]?.stringValue ?? "?"
        let muted = changed["muted"]?.boolValue == true
        emit("\(name): \(id) \(WavesCTLDisplay.percentage(changed["volume"]))%\(muted ? " muted" : "")")
      } else {
        emit(name)
      }
    }

  case .raw:
    let response = try client.request(request)
    emit(JSONValue.object(response).description)
  }
} catch let error as WavesCTLTransportError {
  fail(error.description)
} catch {
  fail("Control request failed: \(error.localizedDescription)")
}
