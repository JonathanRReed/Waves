#!/usr/bin/env python3
"""Capture the real main window, Sound, Settings and menu bar popover, light and dark.

  shots.py --baseline <Waves.app> --candidate <Waves.app> --loopback <device UID>

Either bundle may be left out. The PNGs show the real app list of this Mac, so
keep them out of git and look before sharing them.
"""
import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

import lib


def capture(tools, bundle, directory, logs, uid, appearance, excluded):
    # A managed playing app, a managed muted one and an unmanaged playing one.
    tones = [lib.Tone(tools, letter, uid) for letter in "ABC"]
    waves = lib.Waves(tools, bundle, logs, excluded=excluded, pinned=tones,
                      intents=[(t, uid) for t in tones[:2]], appearance=appearance)
    directory.mkdir(parents=True, exist_ok=True)
    notes, screens = [], {}
    try:
        for tone in tones:
            tone.send("on", "onset")
        waves.launch()
        waves.wait_apps(lambda a: a.get(tones[1].app_id, {}).get("managed"), 90, "the test apps")
        waves.request({"cmd": "set-mute", "app": tones[1].app_id, "muted": True})
        time.sleep(4)
        for name, window in lib.surfaces(waves, notes):
            if window["covered"] > 0.05 and name != "popover":
                notes.append(f"{name}: partly covered by another window")
            path = directory / f"{name}.png"
            subprocess.run(["screencapture", "-o", "-x", "-l", str(window["id"]), str(path)], check=True)
            screens[name] = lib.controls_in(waves, window)
            print(f"    {path}", flush=True)
    finally:
        waves.close()
        for tone in tones:
            tone.quit()
    access = lib.summarize_controls(screens)
    (directory / "access.json").write_text(json.dumps(access, indent=1) + "\n")
    return {"screens": sorted(screens), "notes": notes,
            "controls": access["total"], "incomplete": len(access["incomplete"])}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--baseline")
    parser.add_argument("--candidate")
    parser.add_argument("--loopback", required=True)
    parser.add_argument("--out", default=str(lib.REPO / "dist" / time.strftime("shots-%Y%m%d-%H%M%S")))
    parser.add_argument("--appearances", default="light,dark")
    arguments = parser.parse_args()
    bundles = {side: getattr(arguments, side) for side in ("baseline", "candidate") if getattr(arguments, side)}
    if not bundles:
        parser.error("give --baseline, --candidate or both")

    out = Path(arguments.out).resolve()
    logs = out / "logs"
    logs.mkdir(parents=True, exist_ok=True)
    tools = lib.Tools(out / "tools")
    permissions = tools.probe("permissions")
    missing = sorted(name for name, granted in permissions.items() if not granted)
    if missing:
        sys.exit(f"Not ready: {', '.join(missing)}. Nothing was launched.")
    if lib.running_waves():
        sys.exit("Waves is running. Quit it first; nothing was launched.")
    uid = lib.pick_loopback(tools, arguments.loopback)

    front = tools.probe("frontmost")
    results, failed = {}, False
    try:
        copies = {side: lib.test_copy(path, out / "bundles" / side) for side, path in bundles.items()}
        excluded = set()
        for copy in copies.values():
            excluded |= set(lib.other_apps(tools, copy, logs))
        for appearance in arguments.appearances.split(","):
            for side, copy in copies.items():
                print(f"{side}, {appearance}", flush=True)
                try:
                    result = capture(tools, copy, out / side / appearance, logs, uid, appearance, sorted(excluded))
                except Exception as error:  # noqa: BLE001
                    result, failed = {"error": str(error)}, True
                    print(f"    ERROR {error}", flush=True)
                results[f"{side}/{appearance}"] = result
    finally:
        (out / "shots.json").write_text(json.dumps(results, indent=1) + "\n")
        tools.probe("activate", front)

    print("\n| Capture | Screens | Controls | Missing name or value | Notes |\n| --- | --- | --- | --- | --- |")
    for key, result in results.items():
        if "error" in result:
            print(f"| {key} | failed |  |  | {result['error']} |")
        else:
            print(f"| {key} | {len(result['screens'])} | {result['controls']} | {result['incomplete']} | "
                  f"{'; '.join(result['notes'])} |")
    print(f"\nWrote {out}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
