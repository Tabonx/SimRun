"""Drives Epoch through its screens again and again, offline from a recording and on a manual clock, and compares the
screenshots byte by byte (docs/determinism.md). Epoch isn't part of this repository: give its simulator build.

python3 tests/determinism/epoch.py /path/to/Epoch.app [--runs 2] [--recording epoch.har] [--keep <directory>]

Without a recording that exists, the first run makes one, online. Exits 1 if any two runs differ.
"""
import argparse
import hashlib
import json
import os
import sys
import tempfile
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "cli"))
from simrun import simrun  # noqa: E402

PROFILE = "epoch-proof"
OPTIONS = ["--headless", "--mute", "-p", PROFILE, "--clock", "manual", "--date", "2026-01-01T12:00:00Z", "--time-zone", "UTC", "--seed", "7"]
ARGUMENTS = ["-UITestSandbox", "manual", "-UITestReset", "-DebugSeedScenario", "regression", "-UITestOpen", "show/87108"]
SCREENS = [
    ("show", "await app.waitForIdle()"),
    ("history", "await app.getByTestId('detail.history').tap()"),
    ("back", "await app.getByTestId('BackButton').tap()"),
    ("details", "await app.getByRole('button', { name: 'Details', exact: true }).tap()"),
    ("shows", "await app.getByTestId('BackButton').tap()"),
    ("scrolled", "await app.swipe(200, 700, 200, 250)"),
    ("movies", "await app.getByTestId('tab.movies').tap()"),
    ("calendar", "await app.getByTestId('tab.calendar').tap()"),
    ("collections", "await app.getByTestId('tab.collections').tap()"),
    ("search", "await app.getByTestId('tab.search').tap()"),
    ("results", "await app.getByRole('searchbox').first().fill('dark')"),
]


def do(*args):
    done = simrun(*args)
    if done.returncode:
        sys.exit(f"simrun {args[0]}: {done.stderr}")
    return done.stdout


def drive(app, network, directory):
    """The screenshots' hashes, and how long it took."""
    started = time.monotonic()
    do("run", "--detach", *OPTIONS, *network, app, *ARGUMENTS)
    hashes = []
    for name, script in SCREENS:
        do("eval", "Epoch", "-p", PROFILE, script)
        file = os.path.join(directory, f"{name}.png")
        do("screenshot", "Epoch", "-p", PROFILE, "-o", file)
        with open(file, "rb") as f:
            hashes.append(hashlib.sha256(f.read()).hexdigest()[:12])
    took = time.monotonic() - started
    do("quit", "Epoch", "-p", PROFILE)
    return hashes, took


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("app")
    parser.add_argument("--runs", type=int, default=2)
    parser.add_argument("--recording")
    parser.add_argument("--keep", help="keep the screenshots in this directory")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory() as temporary:
        directory = options.keep or temporary
        recording = options.recording or os.path.join(temporary, "epoch.har")
        if not os.path.exists(recording):
            _, took = drive(options.app, ["--record", recording], temporary)
            with open(recording) as f:
                print(f"recorded {len(json.load(f)['log']['entries'])} requests in {took:.1f} s")
        else:
            do("run", "--detach", *OPTIONS, "--replay", recording, options.app, *ARGUMENTS)   # so that the profile has data
            do("quit", "Epoch", "-p", PROFILE)
        do("state", "save", options.app, "start", "-p", PROFILE)
        runs = []
        for i in range(options.runs):
            do("state", "restore", options.app, "start", "-p", PROFILE)
            os.makedirs(os.path.join(directory, str(i)), exist_ok=True)
            hashes, took = drive(options.app, ["--replay", recording], os.path.join(directory, str(i)))
            runs.append(hashes)
            print(f"run {i}: {took:.1f} s, load {os.getloadavg()[0]:.0f}")
        do("state", "delete", options.app, "start")
        different = 0
        for (name, _), hashes in zip(SCREENS, zip(*runs)):
            different += len(set(hashes)) > 1
            print(f"{'same' if len(set(hashes)) == 1 else 'DIFFERENT':9} {name:12} {' '.join(hashes)}")
    sys.exit(1 if different else 0)


if __name__ == "__main__":
    main()
