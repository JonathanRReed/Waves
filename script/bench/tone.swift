// A test app Waves can see and control: one quiet sine on one chosen output.
//   tone <output device UID> <hertz> <amplitude>
// stdin:  start (IO running, silent) | on | off | stop (IO stopped) | quit
// stdout: ready | started <t> | onset <t> | stopped <t>, t in mach host seconds
import AppKit
import CoreAudio

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
guard arguments.count == 4, let hertz = Double(arguments[2]), let amplitude = Float(arguments[3])
else { fatalError("usage: tone <device UID> <hertz> <amplitude>") }

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
let secondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1e9
@Sendable func now() -> Double { Double(mach_absolute_time()) * secondsPerTick }

func address(
  _ selector: AudioObjectPropertySelector,
  _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
) -> AudioObjectPropertyAddress {
  AudioObjectPropertyAddress(
    mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

// Never "the default output": an unknown UID is an error, so the tone cannot
// land on speakers by accident.
var deviceAddress = address(kAudioHardwarePropertyTranslateUIDToDevice)
var uid = arguments[1] as CFString
var device = AudioDeviceID(kAudioObjectUnknown)
var size = UInt32(MemoryLayout<AudioDeviceID>.size)
let found = withUnsafeMutablePointer(to: &uid) {
  AudioObjectGetPropertyData(
    AudioObjectID(kAudioObjectSystemObject), &deviceAddress,
    UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
}
guard found == noErr, device != kAudioObjectUnknown else { fatalError("no such device") }

var rate = 0.0
var rateAddress = address(kAudioDevicePropertyNominalSampleRate)
size = UInt32(MemoryLayout<Double>.size)
AudioObjectGetPropertyData(device, &rateAddress, 0, nil, &size, &rate)

nonisolated(unsafe) var audible = false
nonisolated(unsafe) var wasAudible = false
nonisolated(unsafe) var phase = 0.0

var procID: AudioDeviceIOProcID?
let step = 2 * Double.pi * hertz / rate
guard
  AudioDeviceCreateIOProcIDWithBlock(
    &procID, device, nil,
    { _, _, _, output, outputTime in
      let sounding = audible
      if sounding, !wasAudible {
        let onset = Double(outputTime.pointee.mHostTime) * secondsPerTick
        DispatchQueue.main.async { print("onset \(onset)") }
      }
      wasAudible = sounding
      var frames = 0
      for buffer in UnsafeMutableAudioBufferListPointer(output) {
        guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
        let channels = Int(max(1, buffer.mNumberChannels))
        frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        for frame in 0..<frames {
          let sample = sounding ? amplitude * Float(sin(phase + step * Double(frame))) : 0
          for channel in 0..<channels { data[frame * channels + channel] = sample }
        }
      }
      phase = (phase + step * Double(frames)).truncatingRemainder(dividingBy: 2 * .pi)
    }) == noErr, let procID
else { fatalError("could not create the IO proc") }

// Output only, as a media app is: switch this proc's input streams off.
func disableInput() {
  var streams = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
  var bytes: UInt32 = 0
  guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes) == noErr, bytes > 0
  else { return }
  let count = Int(bytes) / MemoryLayout<AudioStreamID>.size
  let flagsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
  let total = flagsOffset + count * MemoryLayout<UInt32>.size
  let usage = UnsafeMutableRawPointer.allocate(byteCount: total, alignment: 8)
  usage.initializeMemory(as: UInt8.self, repeating: 0, count: total)
  usage.storeBytes(of: unsafeBitCast(procID, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
  usage.storeBytes(
    of: UInt32(count),
    toByteOffset: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams)!,
    as: UInt32.self)
  var property = address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
  AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(total), usage)
  usage.deallocate()
}
disableInput()

var running = false
func start() {
  guard !running else { return }
  running = AudioDeviceStart(device, procID) == noErr
  print(running ? "started \(now())" : "error could not start")
}
func stop() {
  guard running else { return }
  audible = false
  AudioDeviceStop(device, procID)
  // The proc is stopped, so it cannot notice the silence itself.
  wasAudible = false
  running = false
  print("stopped \(now())")
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
Thread.detachNewThread {
  while let line = readLine() {
    DispatchQueue.main.async {
      switch line {
      case "start": start()
      case "on":
        start()
        audible = true
      case "off": audible = false
      case "stop": stop()
      default:
        stop()
        exit(0)
      }
    }
  }
  // The harness went away; do not keep playing.
  exit(0)
}
DispatchQueue.main.async { print("ready") }
application.run()
