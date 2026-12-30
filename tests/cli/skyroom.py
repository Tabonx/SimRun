"""What the tests here share: this checkout's skyroom (tools/sandbox)."""
import atexit
import json
import os
import shutil
import subprocess
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SANDBOX = os.path.join(ROOT, "tools", "sandbox")
SUI = os.path.join(ROOT, "build", "apps", "SUI.app")
OVERLAYS = os.path.join(ROOT, "build", "apps", "Overlays.app")


def check_built(app):
    if not os.path.exists(app):
        raise FileNotFoundError(f"{app} isn't built: make test-apps")


def fail_test():
    """FailTest with an executable name of its own: macOS stops writing crash reports at 25 for one name."""
    directory = tempfile.mkdtemp(prefix="skyroom-cli-", dir="/tmp")
    atexit.register(shutil.rmtree, directory, ignore_errors=True)
    built = os.path.join(ROOT, "build", "apps", "FailTest.app")
    check_built(built)
    app, name = os.path.join(directory, "FailTest.app"), f"FailTest{os.getpid()}"
    shutil.copytree(built, app)
    os.rename(os.path.join(app, "FailTest"), os.path.join(app, name))
    subprocess.run(["plutil", "-replace", "CFBundleExecutable", "-string", name, os.path.join(app, "Info.plist")], check=True)
    subprocess.run(["codesign", "-s", "-", "-f", app], check=True, capture_output=True)
    return app


FAIL_TEST = fail_test()


def skyroom(*args, **options):
    for app in {SUI, OVERLAYS}.intersection(args):
        check_built(app)
    return subprocess.run([SANDBOX, *args], capture_output=True, text=True, timeout=120, **options)


def skyroom_json(*args):
    """(exit status, the object on stdout)"""
    done = skyroom(*args, "--json") if args[0] != "run" else skyroom("run", "--json", *args[1:])
    return done.returncode, json.loads(done.stdout)


def running():
    return [app["name"] for app in skyroom_json("list")[1]["apps"]]
