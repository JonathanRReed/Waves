"""Shared by bench.py and shots.py: the tools, the test apps, one Waves at a time.

Waves only ever runs in a throwaway home. Every other running app is excluded
from it, the test apps play very quietly into a loopback device, and nothing
here changes the system output device or any volume.
"""
import ctypes
import json
import os
import plistlib
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

# A kill must still run the cleanup that quits Waves and the test apps.
for _signal in (signal.SIGTERM, signal.SIGHUP):
    signal.signal(_signal, lambda number, _frame: sys.exit(128 + number))

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
PREFIX = "dev.wavesbench."
FREQUENCIES = [1000, 1400, 1800, 2200, 2600, 3000, 3400, 3800]
AMPLITUDE = 0.02  # -34 dBFS


class _Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


_libc = ctypes.CDLL(None)
_libc.mach_absolute_time.restype = ctypes.c_uint64
_timebase = _Timebase()
_libc.mach_timebase_info(ctypes.byref(_timebase))
_SECONDS_PER_TICK = _timebase.numer / _timebase.denom / 1e9


def host_now():
    """The clock Core Audio, ScreenCaptureKit and the Swift tools stamp with."""
    return _libc.mach_absolute_time() * _SECONDS_PER_TICK


def usage(pid):
    """Cumulative CPU seconds, wakeups and memory footprint of one process."""
    buffer = (ctypes.c_uint64 * 64)()
    if _libc.proc_pid_rusage(pid, 4, ctypes.byref(buffer)) != 0:
        raise RuntimeError(f"no usage for {pid}")
    # struct rusage_info_v4: 16 bytes of UUID, then uint64 fields.
    field = list(buffer)[2:]
    return {
        "cpuSeconds": (field[0] + field[1]) * _SECONDS_PER_TICK,
        "idleWakeups": field[2],
        "interruptWakeups": field[3],
        "footprintBytes": field[7],
    }


class ProbeError(RuntimeError):
    pass


class Tools:
    def __init__(self, directory):
        self.directory = Path(directory)
        self.directory.mkdir(parents=True, exist_ok=True)
        env = dict(os.environ)
        env.setdefault("SDKROOT", "/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk")
        for name in ("probe", "tone"):
            source, binary = HERE / f"{name}.swift", self.directory / name
            if not binary.exists() or binary.stat().st_mtime < source.stat().st_mtime:
                subprocess.run(["swiftc", "-O", str(source), "-o", str(binary)], env=env, check=True)
        self.probe_path = str(self.directory / "probe")

    def probe(self, *arguments, timeout=90):
        run = subprocess.run(
            [self.probe_path, *map(str, arguments)], capture_output=True, text=True, timeout=timeout
        )
        if run.returncode != 0:
            raise ProbeError(f"probe {' '.join(map(str, arguments))}: {run.stderr.strip()}")
        out = run.stdout.strip()
        try:
            return json.loads(out) if out else None
        except json.JSONDecodeError:
            return out

    def spawn_probe(self, *arguments):
        return subprocess.Popen(
            [self.probe_path, *map(str, arguments)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
        )


class Stream:
    """A child that prints one timed line per observation."""

    def __init__(self, process):
        self.process = process
        self.rows = []
        self.ready = threading.Event()
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self.process.stdout:
            parts = line.split()
            if parts == ["ready"]:
                self.ready.set()
                continue
            try:
                self.rows.append([float(value) for value in parts])
                self.ready.set()
            except ValueError:
                pass

    def stop(self):
        self.process.kill()
        self.process.wait()

    def error(self):
        if self.process.poll() is None:
            return "no output"
        return self.process.stderr.read().strip()


class Recorder(Stream):
    """Tone amplitudes arriving at the loopback, one column per frequency."""

    def __init__(self, tools, uid, frequencies):
        super().__init__(tools.spawn_probe("record", uid, *frequencies))
        self.column = {frequency: index + 1 for index, frequency in enumerate(frequencies)}
        if not self.ready.wait(15):
            raise RuntimeError("the loopback recorder did not start: " + self.error())

    def first(self, frequency, after, test, wait=8.0, run=3):
        """The first time from `after` at which `test(amplitude)` holds for `run` windows."""
        column = self.column[frequency]
        deadline = host_now() + wait
        index = max(0, len(self.rows) - 4000)
        while index and self.rows[index][0] > after:
            index = max(0, index - 4000)
        hits = []
        while True:
            while index < len(self.rows):
                row = self.rows[index]
                index += 1
                if row[0] < after:
                    continue
                hits = hits + [row[0]] if test(row[column]) else []
                if len(hits) >= run:
                    return hits[0]
            if host_now() > deadline:
                return None
            time.sleep(0.02)


class Tone:
    """One quiet test app, visible to Waves under its own bundle identifier."""

    def __init__(self, tools, letter, uid):
        self.letter = letter
        self.index = "ABCDEFGH".index(letter)
        self.frequency = FREQUENCIES[self.index]
        self.name = f"Bench Tone {letter}"
        self.app_id = PREFIX + "tone" + letter.lower()
        contents = tools.directory / "tones" / f"{self.name}.app" / "Contents"
        binary = contents / "MacOS" / "tone"
        (contents / "MacOS").mkdir(parents=True, exist_ok=True)
        shutil.copy2(tools.directory / "tone", binary)
        with open(contents / "Info.plist", "wb") as file:
            plistlib.dump(
                {
                    "CFBundleExecutable": "tone",
                    "CFBundleIdentifier": self.app_id,
                    "CFBundleName": self.name,
                    "CFBundleDisplayName": self.name,
                    "CFBundlePackageType": "APPL",
                    "LSUIElement": True,
                },
                file,
            )
        self.process = subprocess.Popen(
            [str(binary), uid, str(self.frequency), str(AMPLITUDE)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        self.events = []
        self.changed = threading.Condition()
        threading.Thread(target=self._read, daemon=True).start()
        self._expect("ready", 0)

    def _read(self):
        for line in self.process.stdout:
            with self.changed:
                self.events.append(line.split())
                self.changed.notify_all()

    def _expect(self, kind, seen, timeout=15):
        deadline = time.monotonic() + timeout
        with self.changed:
            while True:
                for event in self.events[seen:]:
                    if event[0] == kind:
                        return float(event[1]) if len(event) > 1 else None
                    if event[0] == "error":
                        raise RuntimeError(f"{self.name}: {' '.join(event)}")
                if not self.changed.wait(max(0.0, deadline - time.monotonic())):
                    raise RuntimeError(f"{self.name} did not report {kind}")

    def send(self, command, expect=None):
        seen = len(self.events)
        self.process.stdin.write(command + "\n")
        self.process.stdin.flush()
        return self._expect(expect, seen) if expect else None

    def quit(self):
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait()


BENCH_SUFFIX = ".bench"


def test_copy(bundle, directory):
    """A copy of the bundle under its own identifier.

    The throwaway home isolates Waves's files but not UserDefaults, which
    follows the bundle identifier into the real user's preferences. The binary
    is untouched; only the identifier and the ad hoc signature differ.
    """
    target = Path(directory) / "Waves.app"
    shutil.rmtree(target, ignore_errors=True)
    shutil.copytree(bundle, target, symlinks=True)
    info = target / "Contents/Info.plist"
    with open(info, "rb") as file:
        contents = plistlib.load(file)
    contents["CFBundleIdentifier"] += BENCH_SUFFIX
    with open(info, "wb") as file:
        plistlib.dump(contents, file)
    subprocess.run(
        ["codesign", "--force", "--sign", "-", "--preserve-metadata=entitlements", str(target)],
        check=True, capture_output=True,
    )
    return target


def bundle_identifier(bundle):
    with open(Path(bundle) / "Contents/Info.plist", "rb") as file:
        return plistlib.load(file)["CFBundleIdentifier"]


def running_waves():
    found = set()
    for arguments in (["-f", "Waves.app/Contents/MacOS"], ["-x", "Waves"]):
        run = subprocess.run(["pgrep", *arguments], capture_output=True, text=True)
        found.update(int(pid) for pid in run.stdout.split())

    def is_waves(pid):
        # -f also matches a codesign or cp whose arguments name the bundle.
        run = subprocess.run(["ps", "-o", "comm=", "-p", str(pid)], capture_output=True, text=True)
        return run.stdout.strip().rsplit("/", 1)[-1] == "Waves"

    return sorted(filter(is_waves, found))


class Waves:
    """One launch of one bundle in a throwaway home."""

    def __init__(self, tools, bundle, log_directory, excluded=(), intents=(), pinned=(), appearance="system"):
        self.tools = tools
        self.bundle = Path(bundle).resolve()
        self.home = Path(tempfile.mkdtemp(prefix="wbench.", dir="/private/tmp"))
        self.support = self.home / "Library/Application Support/Waves"
        self.support.mkdir(parents=True)
        self.log_path = Path(log_directory) / f"{self.home.name}.log"
        self.process = None
        self.preferences = {
            "hasCompletedPrivacySetup": True,
            "hasCompletedGuidedSetup": True,
            "requiredSetupVersion": 1,
            "guidedTourDismissedVersion": 99,
            "whatsNewDismissedVersion": 99,
            "appAudioIntentMigrationVersion": 1,
            "pinMigrationVersion": 1,
            "enableExternalControl": True,
            # On by default, and it would mute the owner's music during a call.
            "autoPauseMusicForConferencing": False,
            "appearance": appearance,
            "excludedAppIDs": sorted(excluded),
            "pinnedAppIDs": [tone.app_id for tone in pinned],
            # A pinned output keeps a managed test app on the loopback, never the speakers.
            "appAudioIntents": {
                tone.app_id: {
                    "appID": tone.app_id,
                    "desiredVolume": 0.5,
                    "isMuted": False,
                    "volumeBoost": 1,
                    "targetDeviceUID": uid,
                }
                for tone, uid in intents
            },
        }
        (self.support / "preferences.json").write_text(
            json.dumps({"schemaVersion": 1, "payload": self.preferences})
        )

    def launch(self):
        others = running_waves()
        if others:
            raise SystemExit(f"Waves is already running (pid {others}); refusing to start a second one.")
        identifier = bundle_identifier(self.bundle)
        if not identifier.endswith(BENCH_SUFFIX):
            raise RuntimeError("only a test copy may be launched")
        # Same window size and state for every launch.
        subprocess.run(["defaults", "delete", identifier], capture_output=True)
        env = dict(os.environ, HOME=str(self.home), CFFIXED_USER_HOME=str(self.home))
        log = open(self.log_path, "wb")
        self.spawned_at = host_now()
        self.process = subprocess.Popen(
            [
                str(self.bundle / "Contents/MacOS/Waves"),
                "-SUEnableAutomaticChecks", "NO",
                "-ApplePersistenceIgnoreState", "YES",
            ],
            env=env,
            stdout=log,
            stderr=log,
        )
        log.close()
        return self

    @property
    def pid(self):
        return self.process.pid

    def request(self, command, timeout=15):
        # During startup apps can already be listed as managed while commands
        # are still refused with "audio-not-running".
        deadline = time.monotonic() + 30
        while True:
            reply = self._exchange(command, timeout)
            if reply.get("ok") is not False:
                return reply
            if reply.get("error") != "audio-not-running" or time.monotonic() > deadline:
                raise RuntimeError(f"{command['cmd']} refused: {reply.get('error')}")
            time.sleep(0.5)

    def _exchange(self, command, timeout):
        with socket.socket(socket.AF_UNIX) as connection:
            connection.settimeout(timeout)
            connection.connect(str(self.support / "control.sock"))
            buffered = b""

            def exchange(value):
                nonlocal buffered
                connection.sendall((json.dumps(value) + "\n").encode())
                while b"\n" not in buffered:
                    chunk = connection.recv(65536)
                    if not chunk:
                        raise RuntimeError("control socket closed")
                    buffered += chunk
                line, buffered = buffered.split(b"\n", 1)
                return json.loads(line)

            exchange({"id": 1, "cmd": "hello", "protocol": 1, "client": "bench"})
            return exchange({"id": 2, **command})

    def apps(self):
        return {app["id"]: app for app in self.request({"cmd": "list-apps"}).get("apps", [])}

    def wait_apps(self, test, seconds, what):
        deadline = time.monotonic() + seconds
        last = None
        while time.monotonic() < deadline:
            if self.process.poll() is not None:
                raise RuntimeError(f"Waves exited with {self.process.returncode} while waiting for {what}")
            try:
                last = self.apps()
                if test(last):
                    return last
            except (OSError, RuntimeError, ValueError):
                pass
            time.sleep(0.25)
        mine = {key: value for key, value in (last or {}).items() if key.startswith(PREFIX)}
        raise RuntimeError(f"timed out waiting for {what}; test apps: {mine}")

    def ax(self, *arguments, **options):
        return self.tools.probe("ax", self.pid, *arguments, **options)

    def windows(self):
        return self.tools.probe("windows", self.pid)

    def main_window(self, seconds=20):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            candidates = [w for w in self.windows() if w["layer"] == 0 and w["w"] > 600]
            if candidates:
                return max(candidates, key=lambda w: w["w"] * w["h"])
            time.sleep(0.2)
        raise RuntimeError("no main window on screen")

    def activate(self):
        """Bring Waves to the front; returns how much of its window is still covered."""
        # The control socket answers before the window is on screen.
        self.main_window(60)
        for _ in range(3):
            self.tools.probe("activate", self.pid)
            time.sleep(0.8)
            covered = self.covered()
            if covered is not None and covered < 0.05:
                break
        return covered

    def in_front(self):
        """Frontmost and uncovered: Waves draws at half rate when it is not active."""
        covered = self.covered()
        return covered is not None and covered < 0.05 and self.tools.probe("frontmost") == self.pid

    def covered(self):
        mains = [w for w in self.windows() if w["layer"] == 0 and w["w"] > 600]
        return max(mains, key=lambda w: w["w"] * w["h"])["covered"] if mains else None

    def quit(self):
        """Seconds a normal quit took, or None when it had to be killed."""
        if self.process is None or self.process.poll() is not None:
            return None
        started = time.monotonic()
        self.tools.probe("quit", self.pid)
        try:
            self.process.wait(timeout=10)
            return time.monotonic() - started
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
            return None

    def close(self):
        seconds = self.quit()
        shutil.rmtree(self.home, ignore_errors=True)
        return seconds


def other_apps(tools, bundle, log_directory):
    """IDs of everything Waves lists here, so it can be told to leave them alone."""
    waves = Waves(tools, bundle, log_directory)
    try:
        waves.launch()
        apps = waves.wait_apps(lambda listed: bool(listed), 60, "the app list")
        time.sleep(2)
        apps = waves.apps()
        return sorted(key for key in apps if not key.startswith(PREFIX))
    finally:
        waves.close()


def pick_loopback(tools, uid):
    devices = tools.probe("devices")
    device = next((d for d in devices if d["uid"] == uid), None)
    if device is None or not (device["inputs"] and device["outputs"]):
        usable = ", ".join(d["uid"] for d in devices if d["inputs"] and d["outputs"]) or "none found"
        raise SystemExit(f"--loopback needs the UID of a loopback device. With inputs and outputs: {usable}")
    if device["defaultOutput"]:
        raise SystemExit("The loopback is the default output; other apps' sound would be recorded. Switch first.")
    return uid


def surfaces(waves, notes):
    """Walk the app's screens, yielding (name, window) with the screen showing.

    A screen that cannot be opened is added to `notes` instead.
    """
    waves.activate()
    yield "main", waves.main_window()
    previous = waves.ax("audit")
    for name, row in (("main-pinned", "Pinned"), ("sound", "Sound")):
        waves.ax("select-row", row)
        time.sleep(1.5)
        waves.activate()
        current = waves.ax("audit")
        if name == "sound" and current == previous:
            notes.append("Sound did not open")
        else:
            yield name, waves.main_window()
        previous = current
    waves.ax("select-row", "Running")
    time.sleep(0.5)

    before = {w["id"] for w in waves.windows()}
    waves.ax("menu", "Settings")
    time.sleep(2)
    opened = [w for w in waves.windows() if w["id"] not in before and w["layer"] == 0 and w["h"] > 200]
    if not opened:
        notes.append("Settings did not open")
    else:
        settings = max(opened, key=lambda w: w["w"] * w["h"])
        title = settings["title"]
        for pane in waves.ax("rows", title) or []:
            waves.ax("select-row", pane)
            time.sleep(1.2)
            waves.activate()
            current = next((w for w in waves.windows() if w["id"] == settings["id"]), None)
            if current is None:
                notes.append(f"Settings closed while showing {pane}")
                break
            short = pane.lower().split(" settings")[0].split(",")[0]
            yield "settings-" + "-".join("".join(c if c.isalnum() else " " for c in short).split()), current

    # Last, because it closes as soon as something else takes focus.
    waves.activate()
    before = {w["id"] for w in waves.windows()}
    try:
        clicked = waves.ax("click-status-item")
    except ProbeError as error:
        notes.append(f"popover: {error}")
        return
    time.sleep(1.5)
    popover = [w for w in waves.windows() if w["id"] not in before and w["h"] > 150 and w["w"] > 250]
    if popover:
        yield "popover", max(popover, key=lambda w: w["w"] * w["h"])
    else:
        notes.append("the popover did not open")
    if clicked["expandedOverflow"]:
        waves.ax("collapse-overflow")


def controls_in(waves, window):
    """The accessibility controls of the window now on screen."""
    for candidate in waves.ax("audit"):
        frame = candidate["frame"]
        if all(abs(frame[key] - window[key]) < 3 for key in ("x", "y", "w", "h")):
            return candidate["controls"]
    raise RuntimeError("the window is not in the accessibility tree")


def summarize_controls(screens):
    """A control is complete when it has a name, and a value if its role carries one."""
    # The Running list ("main") shows whatever else is open on this Mac, so it
    # would count different apps on each side. "main-pinned" has the same rows.
    screens = {name: controls for name, controls in screens.items() if name != "main"}
    incomplete, per_screen, total = [], {}, 0
    for screen, controls in screens.items():
        missing = [c for c in controls if not c["name"] or (c["needsValue"] and not c["hasValue"])]
        total += len(controls)
        per_screen[screen] = {"controls": len(controls), "incomplete": len(missing)}
        incomplete += [
            {"screen": screen, "role": c["role"], "name": c["name"],
             "missing": "name" if not c["name"] else "value", "frame": c["frame"]}
            for c in missing
        ]
    # A name that exists can still be useless ("More", an icon's description),
    # so every name is listed for a person to read.
    names = sorted({f"{screen}: {c['role']} {c['name']}" for screen, controls in screens.items() for c in controls})
    return {"total": total, "incomplete": incomplete, "screens": per_screen, "names": names}
