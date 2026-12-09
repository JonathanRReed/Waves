#!/usr/bin/env python3
"""Measure two Waves bundles back to back and compare them. See README.md.

  bench.py --baseline <Waves.app> --candidate <Waves.app> --loopback <device UID>
"""
import argparse
import json
import os
import plistlib
import random
import statistics
import subprocess
import sys
import time
import traceback
from pathlib import Path

import lib
from lib import host_now

SIDES = ("baseline", "candidate")
# (title, unit, better, method)
METRICS = {
    "launch_to_usable_s": ("Launch to usable window", "s", "lower",
        "process spawn until a running app's volume slider is in the window's accessibility tree; warm disk cache"),
    "sound_to_row_s": ("Sound start to row in the playing list", "s", "lower",
        "an unmanaged app's first audio buffer until its row is in the playing list's (1.8.0: Live) accessibility tree; random 1-9 s phase"),
    "row_reaction_s": ("Sound to row moving (managed app)", "s", "lower",
        "first audio buffer until the first changed frame inside the app's row, from ScreenCaptureKit"),
    "ui_step_to_audio_s": ("Slider step to audio change", "s", "lower",
        "accessibility increment/decrement on the row slider until the level changes at the loopback; not a mouse drag"),
    "socket_volume_to_audio_s": ("Socket volume to audio change", "s", "lower",
        "control-socket set-volume until the level changes at the loopback; the engine path without the UI"),
    "ui_take_control_s": ("First adjustment (row mute button)", "s", "lower",
        "accessibility press of Mute on an unmanaged playing app until its sound stops at the loopback"),
    "socket_take_control_s": ("First adjustment (socket mute)", "s", "lower",
        "control-socket set-mute on an unmanaged playing app until its sound stops at the loopback"),
    "quit_s": ("Quit time with routes", "s", "lower", "normal quit request until the process exits"),
}
for count, words in ((0, "idle"), (1, "1 app playing"), (4, "4 apps playing")):
    for state in ("visible", "hidden"):
        METRICS[f"cpu_{state}_{count}_percent"] = (f"CPU, window {state}, {words}", "% of one core", "lower",
            "Waves process CPU time over wall time, window frontmost or hidden throughout; "
            "excludes coreaudiod and WindowServer")
        METRICS[f"wakeups_{state}_{count}_per_s"] = (f"Wakeups, window {state}, {words}", "/s", "lower",
            "interrupt wakeups of the Waves process")
    METRICS[f"memory_{count}_mb"] = (f"Memory after the fixed run, {words}", "MB", "lower",
        "physical footprint at the end of launch, settle, visible window and hidden window")
METRICS.update({
    "controls_total": ("Controls in the accessibility tree", "controls", None, "every screen but the Running list, window chrome excluded"),
    "controls_incomplete": ("Controls missing a name or value", "controls", "lower",
        "no name, or no value on a role that carries one"),
    "source_lines": ("Source lines", "lines", "lower", "lines in Sources/ at the bundle's revision, blanks and comments included"),
    "test_lines": ("Test lines", "lines", None, "lines in Tests/ at the bundle's revision"),
    "app_bytes": ("App size", "bytes", "lower", "sum of file sizes in the bundle"),
    "executable_bytes": ("Main executable size", "bytes", "lower", "Contents/MacOS/Waves"),
})
NOT_MEASURED = [
    "Delay from a mouse drag to the audio changing: a real drag would take over the owner's pointer; "
    "the accessibility slider step above uses the same binding but skips mouse tracking.",
    "Meter motion specifically: the row reaction metric times the first visible change in the row, whatever drew it.",
    "Meter or level for unmanaged apps: Waves does not have one.",
    "Tasks possible by keyboard alone: needs a person with Full Keyboard Access; nothing outside the app "
    "can tell that a task was completed by keyboard.",
    "Confirmed bugs fixed: counted from tests and reproductions, not by this harness.",
    "CPU spent for Waves inside coreaudiod and WindowServer, and GPU time.",
    "Audible dropouts and handoff gaps: not part of the plan's table; use a route test for those.",
]


class Run:
    def __init__(self, arguments):
        self.arguments = arguments
        self.out = Path(arguments.out).resolve()
        self.logs = self.out / "logs"
        self.logs.mkdir(parents=True, exist_ok=True)
        self.tools = lib.Tools(self.out / "tools")
        self.samples = {side: {} for side in SIDES}  # metric -> {launch: values}
        self.launch_number = 0
        self.errors, self.notes, self.access, self.loads, self.walks = [], [], {}, [], []
        self.original = {side: Path(getattr(arguments, side)).resolve() for side in SIDES}
        self.copies = {}
        self.excluded = []
        self.uid = None

    def add(self, side, metric, value):
        if value is not None:
            launches = self.samples[side].setdefault(metric, {})
            launches.setdefault(self.launch_number, []).append(round(value, 4))

    def note(self, side, text):
        self.notes.append(f"{side}: {text}")
        print(f"    note ({side}): {text}", flush=True)

    def waves(self, side, **options):
        return lib.Waves(self.tools, self.copies[side], self.logs, excluded=self.excluded, **options)

    def phase(self, side, name, work):
        self.launch_number += 1
        load = os.getloadavg()[0]
        self.loads.append(load)
        print(f"[{time.strftime('%H:%M:%S')}] {side}: {name} (load {load:.0f})", flush=True)
        try:
            work()
        except Exception as error:  # noqa: BLE001 - one broken phase must not hide the others
            self.errors.append(f"{side} {name}: {error}")
            print(f"    ERROR {error}", flush=True)
            (self.logs / "errors.log").open("a").write(f"{side} {name}\n{traceback.format_exc()}\n")
        self.write()

    # ---- responsiveness

    def latency(self, side, metric, started, found, what):
        if found is None:
            self.note(side, f"{what}: no change seen, no {metric} sample")
        else:
            self.add(side, metric, found - started)

    def steady(self, recorder, frequency):
        """The level just now, or None if it is silent or still moving."""
        end = host_now()
        column = recorder.column[frequency]
        values = [row[column] for row in recorder.rows[-300:] if end - 0.4 <= row[0] < end]
        if not values or min(values) < 0.0005 or max(values) - min(values) > 0.01 * max(values):
            return None
        return statistics.median(values)

    def responsiveness(self, side):
        events = self.arguments.events
        managed, unmanaged = (lib.Tone(self.tools, letter, self.uid) for letter in "AB")
        pressed = [lib.Tone(self.tools, letter, self.uid) for letter in "CD"]
        socketed = [lib.Tone(self.tools, letter, self.uid) for letter in "EF"]
        tones = [managed, unmanaged, *pressed, *socketed]
        waves = self.waves(side, intents=[(managed, self.uid)], pinned=tones)
        recorder = None
        try:
            managed.send("start", "started")
            for tone in pressed + socketed:
                tone.send("on", "onset")
            recorder = lib.Recorder(self.tools, self.uid, [t.frequency for t in [managed, *pressed, *socketed]])
            slider = f"Volume for {managed.name}"
            waves.launch()
            found = waves.ax("wait", "AXSlider", slider, "present", 90, timeout=100)
            self.walks.append(found["walkSeconds"])
            self.add(side, "launch_to_usable_s", found["t"] - waves.spawned_at)
            waves.wait_apps(lambda a: a.get(managed.app_id, {}).get("managed"), 60, "the test app to be managed")
            waves.activate()
            if not waves.in_front():
                self.note(side, "window is not in front; row timings may not reflect a visible window")
            time.sleep(8)
            waves.ax("select-row", "Pinned")
            time.sleep(1.5)

            self.each(side, "first adjustment", lambda: self.take_control(side, waves, recorder, pressed, socketed))
            for tone in pressed + socketed:
                tone.send("stop", "stopped")
            self.each(side, "volume change", lambda: self.volume_change(side, waves, recorder, managed, events))
            self.each(side, "row reaction", lambda: self.row_reaction(side, waves, managed, events))
            self.each(side, "sound to row", lambda: self.sound_to_row(side, waves, unmanaged, events))
            seconds = waves.quit()
            if seconds is None:
                self.note(side, "Waves did not quit within 10 s and was killed")
            self.add(side, "quit_s", seconds)
        finally:
            waves.close()
            if recorder:
                recorder.stop()
            for tone in tones:
                tone.quit()

    def each(self, side, name, work):
        try:
            work()
        except Exception as error:  # noqa: BLE001
            self.errors.append(f"{side} {name}: {error}")
            print(f"    ERROR {name}: {error}", flush=True)

    def take_control(self, side, waves, recorder, pressed, socketed):
        for tone, how in [(t, "ui") for t in pressed] + [(t, "socket") for t in socketed]:
            level = self.steady(recorder, tone.frequency)
            if level is None:
                self.note(side, f"{tone.name} not steady at the loopback before the {how} adjustment")
                continue
            if how == "ui":
                started = waves.ax("press", "AXButton", f"Mute {tone.name}")["t"]
            else:
                started = host_now()
                waves.request({"cmd": "set-mute", "app": tone.app_id, "muted": True})
            found = recorder.first(tone.frequency, started, lambda a: a < level * 0.1)
            self.latency(side, f"{how}_take_control_s", started, found, f"{how} mute of {tone.name}")
            time.sleep(2)

    def volume_change(self, side, waves, recorder, tone, events):
        tone.send("on", "onset")
        time.sleep(2)
        for index in range(events * 2):
            how = "ui" if index < events else "socket"
            level = self.steady(recorder, tone.frequency)
            if level is None:
                self.note(side, f"level not steady before a {how} volume change")
                time.sleep(1)
                continue
            if how == "ui":
                action = "AXDecrement" if index % 2 == 0 else "AXIncrement"
                started = waves.ax("step", "AXSlider", f"Volume for {tone.name}", action)["t"]
            else:
                started = host_now()
                waves.request({"cmd": "set-volume", "app": tone.app_id, "volume": 0.3 if index % 2 == 0 else 0.5})
            found = recorder.first(tone.frequency, started, lambda a: abs(a - level) > level * 0.03, wait=4)
            metric = "ui_step_to_audio_s" if how == "ui" else "socket_volume_to_audio_s"
            self.latency(side, metric, started, found, f"{how} volume change")
            time.sleep(1)
        tone.send("off")

    def row_reaction(self, side, waves, tone, events):
        tone.send("off")
        time.sleep(4)
        found = waves.ax("find", "AXSlider", f"Volume for {tone.name}")
        row, window = found["row"], found["window"]
        watch = lib.Stream(self.tools.spawn_probe(
            "watch", waves.main_window()["id"], row["x"] - window["x"], row["y"] - window["y"], row["w"], row["h"]))
        try:
            if not watch.ready.wait(20):
                raise RuntimeError("window capture did not start: " + watch.error())
            for _ in range(events):
                if not waves.in_front():
                    waves.activate()
                # The meter's tail and the playing-list linger last about 4 s.
                time.sleep(6)
                moving = [r for r in watch.rows if r[0] > host_now() - 1.5]
                if moving:
                    self.note(side, "row still changing while silent (pointer over it?), sample skipped")
                    continue
                if not waves.in_front():
                    self.note(side, "window lost the front, row reaction sample skipped")
                    continue
                onset = tone.send("on", "onset")
                time.sleep(1.5)
                changed = next((r[0] for r in watch.rows if r[0] >= onset), None)
                self.latency(side, "row_reaction_s", onset, changed, "row reaction")
                tone.send("off")
        finally:
            watch.stop()
            tone.send("off")

    def sound_to_row(self, side, waves, tone, events):
        slider = f"Volume for {tone.name}"
        try:
            waves.ax("select-row", "Playing")
        except lib.ProbeError:
            waves.ax("select-row", "Live")  # 1.8.0 and earlier
        time.sleep(1.5)
        for _ in range(events):
            waves.ax("wait", "AXSlider", slider, "absent", 40)
            time.sleep(random.uniform(1, 9))
            waiter = self.tools.spawn_probe("ax", waves.pid, "wait", "AXSlider", slider, "present", 30)
            time.sleep(0.3)
            onset = tone.send("on", "onset")
            out, error = waiter.communicate(timeout=60)
            if waiter.returncode == 0:
                reply = json.loads(out)
                self.walks.append(reply["walkSeconds"])
                self.add(side, "sound_to_row_s", reply["t"] - onset)
            else:
                self.note(side, f"row never appeared in the playing list: {error.strip()}")
            tone.send("stop", "stopped")

    # ---- cost

    def cost(self, side, playing):
        tones = [lib.Tone(self.tools, letter, self.uid) for letter in "ABCD"[:playing]]
        waves = self.waves(side, intents=[(t, self.uid) for t in tones], pinned=tones)
        try:
            for tone in tones:
                tone.send("on", "onset")
            waves.launch()
            managed = lambda apps: bool(apps) and all(apps.get(t.app_id, {}).get("managed") for t in tones)
            waves.wait_apps(managed, 90, f"{playing} managed test apps")
            waves.activate()
            time.sleep(self.arguments.settle)
            self.measure(side, waves, "visible", playing)
            self.tools.probe("hide", waves.pid)
            time.sleep(5)
            self.measure(side, waves, "hidden", playing)
            self.add(side, f"memory_{playing}_mb", lib.usage(waves.pid)["footprintBytes"] / 1e6)
            apps = waves.apps()
            if not managed(apps):
                self.note(side, f"a test app stopped being managed during the {playing}-app run")
            others = sum(1 for key, app in apps.items() if app.get("live") and not key.startswith(lib.PREFIX))
            if others:
                self.note(side, f"{others} other app(s) were playing during the {playing}-app cost run")
        finally:
            waves.close()
            for tone in tones:
                tone.quit()

    def measure(self, side, waves, state, playing):
        def exposure():
            return waves.covered() is None if state == "hidden" else waves.in_front()

        good = exposure()
        before, started = lib.usage(waves.pid), host_now()
        while host_now() - started < self.arguments.seconds:
            time.sleep(min(5.0, self.arguments.seconds))
            good = exposure() and good
        after, ended = lib.usage(waves.pid), host_now()
        if not good:
            self.note(side, f"window was not {state} for the whole {playing}-app sample; discarded")
            return
        span = ended - started
        self.add(side, f"cpu_{state}_{playing}_percent", 100 * (after["cpuSeconds"] - before["cpuSeconds"]) / span)
        self.add(side, f"wakeups_{state}_{playing}_per_s",
                 (after["interruptWakeups"] - before["interruptWakeups"]) / span)

    # ---- access and weight

    def accessibility(self, side):
        tones = [lib.Tone(self.tools, letter, self.uid) for letter in "ABC"]
        waves = self.waves(side, intents=[(t, self.uid) for t in tones[:2]], pinned=tones)
        try:
            for tone in tones:
                tone.send("on", "onset")
            waves.launch()
            waves.wait_apps(lambda a: a.get(tones[1].app_id, {}).get("managed"), 90, "the test apps")
            time.sleep(3)
            notes, screens = [], {}
            for name, window in lib.surfaces(waves, notes):
                screens[name] = lib.controls_in(waves, window)
            for note in notes:
                self.note(side, note)
            self.access[side] = lib.summarize_controls(screens)
            self.add(side, "controls_total", self.access[side]["total"])
            self.add(side, "controls_incomplete", len(self.access[side]["incomplete"]))
        finally:
            waves.close()
            for tone in tones:
                tone.quit()

    def weight(self, side):
        bundle = self.original[side]
        with open(bundle / "Contents/Info.plist", "rb") as file:
            revision = plistlib.load(file).get("WavesSourceRevision", "")
        if revision.endswith("-dirty"):
            self.note(side, "bundle was built from a modified tree; line counts are for its base commit")
            revision = revision[: -len("-dirty")]
        self.add(side, "source_lines", count_lines(revision, "Sources"))
        self.add(side, "test_lines", count_lines(revision, "Tests"))
        files = [p for p in bundle.rglob("*") if p.is_file() and not p.is_symlink()]
        self.add(side, "app_bytes", sum(p.stat().st_size for p in files))
        self.add(side, "executable_bytes", (bundle / "Contents/MacOS/Waves").stat().st_size)

    # ---- reporting

    def bundle_facts(self, side):
        with open(self.original[side] / "Contents/Info.plist", "rb") as file:
            info = plistlib.load(file)
        return {
            "version": info.get("CFBundleShortVersionString"),
            "build": info.get("CFBundleVersion"),
            "revision": info.get("WavesSourceRevision"),
            "configuration": info.get("WavesBenchConfiguration", "unknown"),
        }

    def results(self):
        metrics = {}
        for key, (title, unit, better, method) in METRICS.items():
            sides = {side: describe(self.samples[side].get(key, {})) for side in SIDES}
            if not any(sides[side]["n"] for side in SIDES):
                continue
            exact = key.startswith(("controls_", "source_", "test_", "app_", "executable_"))
            metrics[key] = {"title": title, "unit": unit, "better": better, "method": method,
                            **sides, "verdict": verdict(sides, better, exact)}
        return {
            "generated": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "machine": machine(),
            "loadAverage": {"min": round(min(self.loads), 1), "max": round(max(self.loads), 1)} if self.loads else None,
            "settings": {k: getattr(self.arguments, k) for k in ("reps", "events", "seconds", "settle", "only")},
            "bundles": {side: self.bundle_facts(side) for side in SIDES},
            "accessibilityWalkSeconds": round(statistics.median(self.walks), 3) if self.walks else None,
            "metrics": metrics,
            "notMeasured": NOT_MEASURED,
            "errors": self.errors,
            "notes": self.notes,
            "access": self.access,
        }

    def write(self):
        results = self.results()
        (self.out / "results.json").write_text(json.dumps(results, indent=1) + "\n")
        (self.out / "summary.md").write_text(table(results))


def count_lines(revision, folder):
    def git(*arguments, **options):
        return subprocess.run(["git", "-C", str(lib.REPO), *arguments], capture_output=True, check=True, **options)

    entries = git("ls-tree", "-r", revision, "--", folder).stdout.decode().splitlines()
    objects = [line.split()[2] for line in entries if line.endswith((".swift", ".c", ".h"))]
    data = git("cat-file", "--batch", input="\n".join(objects).encode() + b"\n").stdout
    total, offset = 0, 0
    for _ in objects:
        header_end = data.index(b"\n", offset)
        size = int(data[offset:header_end].split()[2])
        total += data.count(b"\n", header_end + 1, header_end + 1 + size)
        offset = header_end + 1 + size + 1
    return total


def describe(launches):
    values = [value for group in launches.values() for value in group]
    if not values:
        return {"n": 0, "launches": 0, "samples": []}
    return {"n": len(values), "launches": len(launches), "median": round(statistics.median(values), 4),
            "min": min(values), "max": max(values), "samples": values,
            "launchMedians": [round(statistics.median(group), 4) for group in launches.values()]}


def rank_sum_p(a, b):
    """Two-sided Wilcoxon rank-sum p value over random relabelings."""
    pooled = sorted(a + b)
    rank = {v: pooled.index(v) + (pooled.count(v) + 1) / 2 for v in set(pooled)}
    ranks = [rank[v] for v in a + b]
    expected = len(a) * sum(ranks) / len(ranks)
    observed = abs(sum(ranks[: len(a)]) - expected)
    shuffle, tries = random.Random(1), 20_000
    return sum(abs(sum(shuffle.sample(ranks, len(a))) - expected) >= observed - 1e-9 for _ in range(tries)) / tries


def verdict(sides, better, exact):
    a, b = sides["baseline"], sides["candidate"]
    if not a["n"] or not b["n"]:
        return "missing on one side"
    if better is None:
        return "information"
    if exact:
        gain = a["median"] - b["median"]
    else:
        # One number per launch: events inside a launch share its conditions.
        first, second = a["launchMedians"], b["launchMedians"]
        if min(len(first), len(second)) < 4:
            return "too few launches"
        if rank_sum_p(first, second) >= 0.05:
            return "no measurable difference"
        gain = statistics.median(first) - statistics.median(second)
    if gain == 0:
        return "same"
    return "better" if gain > 0 else "worse"


def machine():
    def read(*command):
        return subprocess.run(command, capture_output=True, text=True).stdout.strip()

    return {"chip": read("sysctl", "-n", "machdep.cpu.brand_string"), "cores": os.cpu_count(),
            "macOS": read("sw_vers", "-productVersion")}


def table(results):
    def number(value):
        return f"{value:,.0f}" if abs(value) >= 1000 else f"{value:.3g}"

    def cell(side):
        if not side["n"]:
            return "not measured"
        if side["n"] == 1:
            return number(side["median"])
        return f"{number(side['median'])} ({number(side['min'])} to {number(side['max'])}, n={side['n']})"

    bundles = results["bundles"]
    lines = ["# Waves benchmark", ""]
    lines += [f"- {side}: {bundles[side]['version']} ({bundles[side]['revision']}, {bundles[side]['configuration']})"
              for side in SIDES]
    load = results["loadAverage"] or {"max": 0}
    cores = results["machine"]["cores"]
    lines.append(f"- {results['machine']['chip']}, {cores} cores, macOS {results['machine']['macOS']}; "
                 f"load average {load.get('min', 0)} to {load['max']}")
    if load["max"] > cores / 2:
        lines.append("- **The machine was busy. Treat timing and CPU numbers as a harness check, not as results.**")
    if bundles["baseline"]["configuration"] != bundles["candidate"]["configuration"]:
        lines.append("- **The two bundles were not built the same way; do not compare them.**")
    if results["accessibilityWalkSeconds"]:
        lines.append("- Launch and playing-row times can read late by up to one accessibility walk "
                     f"(median {results['accessibilityWalkSeconds']} s here).")
    lines += ["", "| Metric | Unit | Baseline median (range) | Candidate median (range) | Verdict |",
              "| --- | --- | --- | --- | --- |"]
    for metric in results["metrics"].values():
        lines.append(f"| {metric['title']} | {metric['unit']} | {cell(metric['baseline'])} | "
                     f"{cell(metric['candidate'])} | {metric['verdict']} |")
    for title, key in (("Not measured", "notMeasured"), ("Errors", "errors"), ("Notes", "notes")):
        if results[key]:
            lines += ["", f"## {title}", ""] + [f"- {item}" for item in results[key]]
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--baseline", required=True, help="Waves.app of the version to beat")
    parser.add_argument("--candidate", required=True, help="Waves.app under test")
    parser.add_argument("--loopback", help="UID of a loopback device that is not the default output")
    parser.add_argument("--out", default=str(lib.REPO / "dist" / time.strftime("bench-%Y%m%d-%H%M%S")))
    parser.add_argument("--reps", type=int, default=5, help="alternating rounds per side")
    parser.add_argument("--events", type=int, default=3, help="latency events per launch")
    parser.add_argument("--seconds", type=float, default=20, help="length of each CPU sample")
    parser.add_argument("--settle", type=float, default=15, help="wait before the CPU samples")
    parser.add_argument("--only", default="weight,access,responsiveness,cost")
    arguments = parser.parse_args()
    wanted = set(arguments.only.split(","))
    unknown = wanted - {"weight", "access", "responsiveness", "cost"}
    if unknown:
        parser.error(f"unknown parts: {', '.join(sorted(unknown))}")

    run = Run(arguments)
    live = wanted - {"weight"}
    front = None
    if live:
        permissions = run.tools.probe("permissions")
        missing = sorted(name for name, granted in permissions.items() if not granted)
        if missing:
            sys.exit(f"Not ready: {', '.join(missing)}. Grant these to the app running this script; "
                     "nothing was launched.")
        if lib.running_waves():
            sys.exit("Waves is running. Quit it first; nothing was launched.")
        if not arguments.loopback:
            parser.error("--loopback is required for everything but weight")
        run.uid = lib.pick_loopback(run.tools, arguments.loopback)
        for side in SIDES:
            run.copies[side] = lib.test_copy(run.original[side], run.out / "bundles" / side)
        front = run.tools.probe("frontmost")

    try:
        if "weight" in wanted:
            for side in SIDES:
                run.phase(side, "weight", lambda: run.weight(side))
        if live:
            for side in SIDES:
                # Also warms the disk cache, so the first launch is not penalised.
                run.excluded = sorted(set(run.excluded)
                                      | set(lib.other_apps(run.tools, run.copies[side], run.logs)))
        if "access" in wanted:
            for side in SIDES:
                run.phase(side, "access", lambda: run.accessibility(side))
        for rep in range(arguments.reps):
            order = SIDES if rep % 2 == 0 else SIDES[::-1]
            if "responsiveness" in wanted:
                for side in order:
                    run.phase(side, f"responsiveness {rep + 1}/{arguments.reps}",
                              lambda: run.responsiveness(side))
            if "cost" in wanted:
                for playing in (0, 1, 4):
                    for side in order:
                        run.phase(side, f"cost, {playing} playing {rep + 1}/{arguments.reps}",
                                  lambda: run.cost(side, playing))
    finally:
        run.write()
        if front:
            run.tools.probe("activate", front)
    print("\n" + (run.out / "summary.md").read_text())
    print(f"Wrote {run.out / 'results.json'}")
    sys.exit(1 if run.errors else 0)


if __name__ == "__main__":
    main()
