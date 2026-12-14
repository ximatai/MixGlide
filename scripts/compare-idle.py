#!/usr/bin/env python3
"""Compare two local betas with processing paused. Leave existing apps untouched."""
from pathlib import Path
import json
import subprocess
import time

root = Path(__file__).resolve().parents[1]
packages = [("baseline", root / "build/local.noindex/baseline/MixGlide.app"), ("final", root / "build/local.noindex/MixGlide.app")]


def running():
    result = subprocess.run(["pgrep", "-x", "AppMixer|MixGlide"], capture_output=True, text=True)
    if result.returncode not in (0, 1):
        raise SystemExit("Unable to inspect running copies.")
    return [int(v) for v in result.stdout.split()]


def stop_baseline(pid, path):
    # Only the baseline started by this script is asked to quit.
    subprocess.run(["swift", "-e", """
import AppKit
guard let app = NSRunningApplication(processIdentifier: Int32(CommandLine.arguments[1])!),
      app.bundleIdentifier == "com.aruistar.mixglide",
      app.bundleURL?.resolvingSymlinksInPath().path == CommandLine.arguments[2],
      app.terminate() else { exit(1) }
""", str(pid), str(path)], check=True)
    for _ in range(100):
        if pid not in running():
            return
        time.sleep(0.1)
    raise SystemExit("The baseline did not exit. No other action was taken.")


if running():
    raise SystemExit("Close any running mixer before starting this comparison.")
for _, path in packages:
    subprocess.run(["codesign", "--verify", "--deep", "--strict", "-R",
                    '=identifier "com.aruistar.mixglide"', str(path)], check=True)
    binary = path / "Contents/MacOS/MixGlide"
    if b"--beta-processing" not in binary.read_bytes():
        raise SystemExit("Use local betas supporting the paused-state check.")
    if subprocess.check_output([str(binary), "--beta-processing"], text=True, timeout=10).strip() != "paused":
        raise SystemExit("Pause processing before measuring idle.")
for stage, path in packages:
    if running():
        raise SystemExit("Another copy is running. It was left untouched.")
    subprocess.run(["/usr/bin/open", "-n", str(path)], check=True)
    time.sleep(5)
    pids = running()
    if len(pids) != 1:
        raise SystemExit("Expected a single local MixGlide process.")
    pid = pids[0]
    executable = subprocess.check_output(["ps", "-p", str(pid), "-o", "comm="], text=True).strip()
    if Path(executable).resolve() != path / "Contents/MacOS/MixGlide":
        raise SystemExit("Unexpected running application. It was left untouched.")
    try:
        data = json.loads(subprocess.check_output(["python3", str(root / "scripts/measure-idle.py"), str(pid), "20"]))
        data["warmup_s"] = 5
        destination = root / "build" / stage
        destination.mkdir(exist_ok=True)
        (destination / "idle-controlled.json").write_text(json.dumps(data, indent=2) + "\n")
        print(stage, json.dumps(data), flush=True)
    finally:
        if stage == "baseline":
            stop_baseline(pid, path)
print("Final local MixGlide.app left running without audio processing.", flush=True)
