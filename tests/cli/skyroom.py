"""What the tests of skyroom's commands share: this checkout's skyroom (tools/sandbox) and what they do with it.

make -j4 core test-apps && python3 -m unittest discover -s tests/cli
"""
import atexit
import contextlib
import json
import os
import shutil
import signal
import subprocess
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SANDBOX = os.path.join(ROOT, "tools", "sandbox")
SUI = os.path.join(ROOT, "build", "apps", "SUI.app")
OVERLAYS = os.path.join(ROOT, "build", "apps", "Overlays.app")


def check_built(app):
    if not os.path.exists(app):
        raise FileNotFoundError(f"{app} isn't built: make test-apps")


if "CHECKS" in os.environ:
    FILES = os.environ["TMP"]
else:
    FILES = tempfile.mkdtemp(prefix="skyroom-cli-", dir="/tmp")
    atexit.register(shutil.rmtree, FILES, ignore_errors=True)


def new_folder(name):
    """A new one, where the last of that name was: macOS never forgets a path an app has started from
    (take_folder in tests/check.py)."""
    path = os.path.join(FILES, name)
    shutil.rmtree(path, ignore_errors=True)
    os.makedirs(path)
    return path


def fail_test():
    """FailTest with an executable name of its own: macOS stops writing crash reports at 25 for one name."""
    directory = new_folder("fail")
    built = os.path.join(ROOT, "build", "apps", "FailTest.app")
    check_built(built)
    app, name = os.path.join(directory, "FailTest.app"), f"FailTest{os.getpid()}"
    shutil.copytree(built, app)
    os.rename(os.path.join(app, "FailTest"), os.path.join(app, name))
    subprocess.run(["plutil", "-replace", "CFBundleExecutable", "-string", name, os.path.join(app, "Info.plist")], check=True)
    subprocess.run(["codesign", "-s", "-", "-f", app], check=True, capture_output=True)
    return app


FAIL_TEST = fail_test()


def answer(command, **options):
    """What a skyroom command said. Without an answer of the server tests/check.py takes the test for undecided."""
    done = subprocess.run(command, capture_output=True, text=True, **options)
    for line in (done.stdout + done.stderr).splitlines():
        if "cannot reach SkyRoom" in line:
            raise ConnectionError(line)
    return done


def skyroom(*args, **options):
    for app in {SUI, OVERLAYS}.intersection(args):
        check_built(app)
    return answer([SANDBOX, *args], timeout=120, **options)


atexit.register(skyroom, "stop")


class Reply(dict):
    def __missing__(self, key):
        raise KeyError(f"{key} in {dict(self)}")


def skyroom_json(*args):
    """(exit status, the object on stdout)"""
    done = skyroom(*args, "--json") if args[0] != "run" else skyroom("run", "--json", *args[1:])
    return done.returncode, Reply(json.loads(done.stdout))


def running():
    return [app["name"] for app in skyroom_json("list")[1]["apps"]]


def launch(*args):
    return skyroom_json("run", "--detach", "--headless", "--mute", *args)


def block(app, seconds, call=None):
    """Keeps the app's main thread busy."""
    call = call or f"objc.send('NSThread', 'sleepForTimeInterval:', {seconds})"
    script = subprocess.Popen([SANDBOX, "eval", app, f"console.log('busy'); {call}"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    with script.stdout:
        script.stdout.readline()
    return script


@contextlib.contextmanager
def hanging(pid):
    """The app doesn't answer in here; SkyRoom kills it 2 s after it asked it to quit."""
    os.kill(pid, signal.SIGSTOP)
    try:
        yield
    finally:
        with contextlib.suppress(ProcessLookupError):
            os.kill(pid, signal.SIGCONT)


def alive(pid):
    return subprocess.run(["ps", "-p", str(pid)], capture_output=True).returncode == 0
