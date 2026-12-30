#!/usr/bin/env python3
"""What a launch and an idle app cost: CPU time, instructions and memory of the app and of every process SkyRoom runs.

    tests/launch/cost.py build/apps/SUI.app                       relaunches of one app
    tests/launch/cost.py --apps 8 --idle 20 App.app -- -Arg value  also 8 of them at once, and what they do for 20 s

Time and instructions both grow with what else the Mac does, so compare two builds by turns. `--wait` is a locator to wait for in each launch."""
import argparse
import collections
import ctypes
import json
import os
import statistics
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SANDBOX = os.path.join(ROOT, "tools", "sandbox")
libc = ctypes.CDLL("/usr/lib/libSystem.dylib")
timebase = (ctypes.c_uint32 * 2)()
libc.mach_timebase_info(timebase)
TICK = timebase[0] / timebase[1] / 1e9
Usage = collections.namedtuple("Usage", "cpu instructions footprint wakeups pageins")


def usage(pid):
    """proc_pid_rusage(RUSAGE_INFO_V4), or None if it has exited or isn't ours."""
    info = (ctypes.c_uint64 * 64)()
    if libc.proc_pid_rusage(pid, 4, ctypes.byref(info)):
        return None
    f = info[2:]   # after the uuid
    return Usage((f[0] + f[1]) * TICK, f[30], f[7], f[2] + f[3], f[4])


def processes():
    """Those of the sandbox's SkyRoom: {pid: name}."""
    server = json.loads(subprocess.run([SANDBOX, "status", "--json"], capture_output=True, text=True).stdout).get("pid")
    rows = [line.split(None, 2) for line in subprocess.run(["ps", "-axo", "pid=,ppid=,comm="], capture_output=True, text=True).stdout.splitlines()]
    found = {}
    grew = bool(server)
    while grew:
        grew = False
        for pid, parent, name in rows:
            if int(pid) not in found and (int(pid) == server or int(parent) in found):
                found[int(pid)] = os.path.basename(name)
                grew = True
    return found


def snapshot():
    return {pid: (name, u) for pid, name in processes().items() if (u := usage(pid))}


def skyroom(*command):
    answer = json.loads(subprocess.run([SANDBOX, command[0], "--json", *command[1:]], capture_output=True, text=True).stdout)
    if "error" in answer:
        raise SystemExit(json.dumps(answer, indent=1))
    return answer


def launch(a, profile):
    app = skyroom("run", "--headless", "--mute", "--detach", "-p", profile, *a.option, a.app, *a.args)
    where = [str(app["pid"])]
    if a.wait:
        skyroom("eval", *where, f"await app.{a.wait}.first().waitFor({{state: 'attached', timeout: 30000}})")
    skyroom("eval", *where, "await app.waitForIdle({quiet: 800, timeout: 20000})")
    return app["pid"]


def added(before, after, apps):
    """CPU and instructions between two snapshots, by process name; the app itself as `app`."""
    total = collections.defaultdict(lambda: [0, 0, 0])
    for pid, (name, u) in after.items():
        old = before.get(pid, (name, Usage(0, 0, 0, 0, 0)))[1]
        row = total["app" if pid in apps else name]
        row[0] += u.cpu - old.cpu
        row[1] += u.instructions - old.instructions
        row[2] += u.wakeups - old.wakeups
    return total


def table(title, rows, unit=1):
    print(title)
    for name, (cpu, instructions, wakeups) in sorted(rows.items(), key=lambda r: -r[1][0]):
        if cpu / unit > 0.0005:
            print(f"  {name:28}{cpu / unit * 1000:9.1f} ms{instructions / unit / 1e6:10.0f} M instructions{wakeups / unit:8.0f} wakeups")


def main():
    argv, args = sys.argv[1:], []
    if "--" in argv:
        args = argv[argv.index("--") + 1:]
        argv = argv[:argv.index("--")]
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("app")
    p.add_argument("--runs", type=int, default=5)
    p.add_argument("--apps", type=int, default=0, help="also this many at once, each in a profile of its own")
    p.add_argument("--idle", type=float, default=0, help="and what they use in so many seconds")
    p.add_argument("--wait", help="a locator each launch waits for, such as 'getByText(\"Hello\")'")
    p.add_argument("--option", action="append", default=[], help="an option for `skyroom run`")
    p.add_argument("--json", action="store_true")
    a = p.parse_args(argv)
    a.app, a.args = os.path.abspath(a.app), args
    for _ in range(2):   # not counted: the template, and caches
        skyroom("quit", str(launch(a, "cost")))
    runs = []
    for _ in range(a.runs):
        before = snapshot()
        pid = launch(a, "cost")
        runs.append(added(before, snapshot(), {pid}))
        skyroom("quit", str(pid))
    names = {n for r in runs for n in r}
    launches = {n: [statistics.median(r[n][i] if n in r else 0 for r in runs) for i in range(3)] for n in names}
    table(f"a relaunch until it is idle, median of {a.runs}", launches)
    result = {"launch": launches}
    if a.apps:
        empty = snapshot()
        apps = {launch(a, f"cost{i}") for i in range(a.apps)}
        time.sleep(3)
        before = snapshot()
        time.sleep(a.idle)
        after = snapshot()
        if a.idle:
            result["idle"] = added(before, after, apps)
            table(f"{a.apps} idle apps, per second", result["idle"], a.idle)
        memory = collections.Counter()
        for pid, (name, u) in after.items():
            memory["app" if pid in apps else name] += u.footprint
        print(f"memory of {a.apps} apps")
        for name, bytes_ in memory.most_common():
            print(f"  {name:28}{bytes_ / 1e6:9.1f} MB" + (f"   {bytes_ / a.apps / 1e6:.1f} MB each" if name == "app" else ""))
        whole, start = sum(memory.values()), sum(u.footprint for _, u in empty.values())
        print(f"  {'all':28}{whole / 1e6:9.1f} MB, {start / 1e6:.1f} MB before them, {(whole - start) / a.apps / 1e6:.1f} MB for each")
        result["memory"] = memory
        for pid in apps:
            skyroom("quit", str(pid))
    if a.json:
        print(json.dumps(result))


if __name__ == "__main__":
    main()
