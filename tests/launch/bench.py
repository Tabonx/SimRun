#!/usr/bin/env python3
"""Where a launch's time goes, in SkyRoom and, run alternately, in SkyRoom without launch templates and a Simulator.

    make build/tests/probe.dylib
    tests/launch/bench.py build/apps/SUI.app                          SkyRoom only
    tests/launch/bench.py --spawned --simulator <udid> --runs 9 App.app -- -Arg value
    tests/launch/bench.py --load 32 App.app                           with that many busy processes beside it

Times are the medians, in ms since the command was entered. "content" is when the app's windows first had 90 % of the
layers they settle on, which works alike in both places and without accessibility."""
import argparse
import json
import os
import plistlib
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SANDBOX = os.path.join(ROOT, "tools", "sandbox")
PROBE = os.path.join(ROOT, "build", "tests", "probe.dylib")
STEPS = ["exec", "libraries", "UIApplicationMain", "didFinishLaunching", "sceneDidActivate", "firstLayers", "content", "usable", "cpu", "mainCpu"]


def read_events(path):
    try:
        with open(path) as f:
            return [json.loads(line) for line in f if line.endswith("\n")]
    except FileNotFoundError:
        return []


def timeline(path, start, settle):
    """The steps of the launch that writes to `path`, once its layers have stayed the same for `settle` seconds."""
    deadline = time.time() + 90
    while time.time() < deadline:
        time.sleep(0.2)
        events = read_events(path)
        layers = [e for e in events if e["event"] == "layers"]
        if layers and time.time() - layers[-1]["t"] > settle:
            break
    else:
        raise SystemExit(f"no launch seen in {path}")
    steps = {}
    for e in events:
        if e["event"] != "layers":
            steps.setdefault(e["event"], e["t"] - start)
    most = max(e["layers"] for e in layers)
    content = next(e for e in layers if e["layers"] >= 0.9 * most)
    steps["firstLayers"] = layers[0]["t"] - start
    steps["content"] = content["t"] - start
    steps["cpu"] = content["cpu"]
    steps["mainCpu"] = content["main"]
    return steps


def skyroom_launch(app, args, options, settle, templates="1"):
    out = tempfile.mktemp(prefix="probe-", dir="/tmp")
    env = dict(os.environ, LAUNCH_PROBE=out, SKYROOM_TEMPLATES=templates)
    start = time.time()
    done = subprocess.run([SANDBOX, "run", "--detach", "--json", "--headless", "--mute", "--insert", PROBE, *options, app, *args],
                          env=env, capture_output=True, text=True)
    usable = time.time() - start
    reply = json.loads(done.stdout)
    if "error" in reply:
        raise SystemExit(done.stdout)
    steps = timeline(out, start, settle)
    steps["usable"] = usable
    subprocess.run([SANDBOX, "quit", str(reply["pid"])], capture_output=True)
    os.unlink(out)
    return steps


def simulator_launch(udid, app, args, settle):
    out = tempfile.mktemp(prefix="probe-", dir="/tmp")
    with open(os.path.join(app, "Info.plist"), "rb") as f:
        bundle = plistlib.load(f)["CFBundleIdentifier"]
    env = dict(os.environ, SIMCTL_CHILD_LAUNCH_PROBE=out, SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=PROBE)
    start = time.time()
    subprocess.run(["xcrun", "simctl", "launch", udid, bundle, *args], env=env, check=True, capture_output=True)
    usable = time.time() - start
    steps = timeline(out, start, settle)
    steps["usable"] = usable
    subprocess.run(["xcrun", "simctl", "terminate", udid, bundle], capture_output=True)
    os.unlink(out)
    return steps


def main():
    argv, app_args = sys.argv[1:], []
    if "--" in argv:
        app_args = argv[argv.index("--") + 1:]
        argv = argv[:argv.index("--")]
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("app")
    p.add_argument("--runs", type=int, default=5)
    p.add_argument("--simulator", metavar="UDID", help="a booted Simulator device of your own to compare with")
    p.add_argument("--spawned", action="store_true", help="compare with SkyRoom without launch templates")
    p.add_argument("--option", action="append", default=[], help="an option for `skyroom run`, e.g. --option=-p --option=x")
    p.add_argument("--load", type=int, default=0, help="busy processes to run beside it")
    p.add_argument("--settle", type=float, default=2.5)
    p.add_argument("--json", action="store_true")
    a = p.parse_args(argv)
    app = os.path.abspath(a.app)
    variants = {"SkyRoom": lambda: skyroom_launch(app, app_args, a.option, a.settle)}
    if a.spawned:
        variants["spawned"] = lambda: skyroom_launch(app, app_args, a.option, a.settle, templates="0")
    if a.simulator:
        subprocess.run(["xcrun", "simctl", "install", a.simulator, app], check=True)
        variants["Simulator"] = lambda: simulator_launch(a.simulator, app, app_args, a.settle)
    busy = [subprocess.Popen(["/usr/bin/yes"], stdout=subprocess.DEVNULL) for _ in range(a.load)]
    results = {name: [] for name in variants}
    loads = []
    try:
        for launch in variants.values():   # not counted: caches
            launch()
        for _ in range(a.runs):
            for name, launch in variants.items():
                loads.append(os.getloadavg()[0])
                results[name].append(launch())
    finally:
        for b in busy:
            b.kill()
    if a.json:
        print(json.dumps(results))
        return
    print(f"{os.path.basename(app)}, median of {a.runs}, load average {min(loads):.0f} to {max(loads):.0f}")
    print(f"{'ms':20}" + "".join(f"{n:>12}" for n in results))
    for step in STEPS:
        row = [[r[step] for r in runs if step in r] for runs in results.values()]
        print(f"{step:20}" + "".join(f"{statistics.median(v) * 1000:12.0f}" if v else f"{'-':>12}" for v in row))


if __name__ == "__main__":
    main()
