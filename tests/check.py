#!/usr/bin/env python3
"""Runs the checks in tests/checks (docs/checks.md): `make check`, or tests/check.py [option...] [name...]."""
import argparse, ast, contextlib, copy, concurrent.futures, fcntl, glob, json, os, re, shlex, shutil, signal, subprocess, sys, tempfile, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHECKS = os.path.join(ROOT, 'tests/checks')
RESULTS = os.path.join(ROOT, 'build/check-results')
TIMES = os.path.join(ROOT, 'build/check-times.json')
SIMRUN = os.path.join(ROOT, 'build/bin/simrun')
SKIP = 77
KEYS = {'app', 'args', 'env', 'timeout', 'needs', 'min', 'own-server', 'parts'}
UNKNOWN_TIME = 10
SLOTS = max(2, (os.cpu_count() or 4) * 3 // 2)   # they also wait a lot. Checks at a time on this Mac, of every checkout together
SLOTS_DIR = '/tmp/simrun-check-slots'
FEW = 5   # failures that may be flakes; more of them are a break, also those that then passed
# seconds of the long ones, until this checkout has a run of its own (build/check-times.json)
FIRST_TIMES = {
    'animations': 26, 'build-build': 42, 'build-rebuild': 40, 'capture-states': 36, 'conditions': 28, 'home-activity': 37, 'home-widget': 30, 'launch': 38,
    'overlays-menus': 26, 'overlays-pages': 25, 'profiles': 32, 'share': 33, 'springboard-banners': 34, 'springboard-contacts': 28, 'springboard-covered': 35,
    'springboard-touches': 27, 'stress-launches': 31, 'widgets': 31, 'window': 37,
    'xctest-jump-around': 32, 'xctest-ui-apps': 28, 'xctest-ui-around': 31, 'xctest-ui-keyboard': 30,
    'system:test_location.Location.test_route': 15, 'system:test_store.Purchases.test_buying_outside': 19,
    'system:test_store.Purchases.test_while_closed': 26, 'system:test_web.Web.test_sign_in': 16,
}

ALL = '*'
BASICS = 'apps exit-status hello swiftui'   # after any change in src/
TCC = 'camera conditions isolation phone share springboard system xctest'
TEXT = 'cli determinism documents keyboard overlays phone playwright settling showcase sliders sliders-locale springboard system xctest'
WINDOWS = 'app-page hub hub-simulator menu-bar window'
# CHANGED=1: which checks a change in a path can break; `hub` stands for hub-simulator too. The longest path that matches counts; all of them for a path that isn't here.
AFFECTS = {
    'LICENSE': '', 'README.md': '', 'AGENTS.md': '', 'docs/': '', 'skills/': 'cli', 'tools/publish': '', 'tools/crash.py': '',
    'tools/runtime-names': 'runtime-names',
    'resources/remote.html': 'phone',

    'src/host/simbox/': 'first-launch isolation xctest',
    'src/host/simrun/build/': 'build reload',
    'src/host/simrun/capture/': 'capture cli',
    'src/host/simrun/diff': 'capture cli',
    'src/host/simrun/mcp.m': 'cli',
    'src/host/simrun/reload/': 'build reload',
    'src/host/simrun/skill.m': 'cli',
    'src/host/simrun/test/': 'xctest',
    'src/host/simrund/crash/': 'cli crash hub menu-bar phone runs window xctest',
    'src/host/simrund/hub/': WINDOWS,
    'src/host/simrund/inspector/': WINDOWS + ' conditions',
    'src/host/simrund/interface/': WINDOWS + ' cli phone runs',
    'src/host/simrund/isolation/': 'first-launch isolation xctest',
    'src/host/simrund/remote/': WINDOWS + ' phone',
    'src/host/simrund/run/': WINDOWS + ' cli phone runs',
    'src/host/simrund/sim2host/camerahost': 'camera conditions share showcase',
    'src/host/simrund/sim2host/docpickerhost': 'documents isolation share',
    'src/host/simrund/sim2host/motionhost': 'motion',
    'src/host/simrund/sim2host/pasteboardhost': 'cli keyboard pasteboard share',

    'src/sim/simpair/': 'watchconnectivity',
    'src/sim/simstore/': 'system',
    'src/sim/shims/camera/': 'camera conditions share showcase',
    'src/sim/shims/containermanagerd/': 'containers daemons profiles system',
    'src/sim/shims/determinism/': 'determinism springboard system xctest',
    'src/sim/shims/locationd/': 'conditions daemons springboard system xctest',
    'src/sim/shims/runningboardd/': 'home springboard widgets',
    'src/sim/shims/sharingd/': 'share',
    'src/sim/shims/storekitd/': 'daemons system',
    'src/sim/shims/tccd/': TCC,
    'src/sim/shims/wcd/': 'watchconnectivity',
    'src/sim/shims/webinspectord/': 'daemons system',
    'src/sim/shims/widgets/': 'home system widgets',
    'src/sim/shims/xctest/': 'xctest',
    'src/sim/shims/app/audio/': 'camera conditions mute showcase',
    'src/sim/shims/app/camera/': 'camera conditions share showcase',
    'src/sim/shims/app/docpicker/': 'documents isolation share',
    'src/sim/shims/app/drag/': 'cli overlays',
    'src/sim/shims/app/http/': 'conditions determinism input network network-offline network-requests opened-urls showcase system',
    'src/sim/shims/app/keyboard/': TEXT,
    'src/sim/shims/app/keychain/': 'cli determinism isolation keychain system',
    'src/sim/shims/app/locale/': 'locale sliders-locale system',
    'src/sim/shims/app/motion/': 'motion',
    'src/sim/shims/app/mps/': 'mps',
    'src/sim/shims/app/pboard/': 'cli keyboard pasteboard share',
    'src/sim/shims/app/reload/': 'build reload',
    'src/sim/shims/app/springboard/': 'home springboard system widgets xctest',
    'src/sim/shims/app/statusbar/': 'metrics overlays settling share still system',
    'src/sim/shims/app/swift/': 'conformances launch reload',
    'src/sim/shims/app/system/': 'cli conditions containers determinism home left-behind log network-offline oslog phone runs share springboard '
                                 'system widgets xctest',
    'src/sim/shims/app/tcc/': TCC,
    'src/sim/shims/app/textinput/': TEXT,
    'src/sim/shims/app/watch/': 'watchconnectivity',
    'src/sim/shims/app/webkit/': 'determinism network-offline system webview xctest',

    'tests/apps/': 'apps',
    'tests/apps/around/': 'apps home springboard widgets xctest',
    'tests/apps/audioplayer/': 'apps mute',
    'tests/apps/doctest/': 'apps documents',
    'tests/apps/failtest/': 'apps cli launch phone',
    'tests/apps/hello/': ALL,
    'tests/apps/keyboardtest/': 'apps keyboard',
    'tests/apps/nettest/': 'apps log network-offline network-requests opened-urls',
    'tests/apps/overlays/': 'animations apps cli determinism overlays settling snapshot-wait',
    'tests/apps/pickertest/': 'apps documents isolation',
    'tests/apps/repeattest/': 'apps determinism input unwatched',
    'tests/apps/sharetest/': 'apps share',
    'tests/apps/showcase/': 'apps showcase',
    'tests/apps/storyboard/': 'apps storyboard',
    'tests/apps/swiftui/': ALL,
    'tests/apps/systemtest/': 'apps cli isolation springboard system xctest',
    'tests/apps/systemuikit/': 'apps system',
    'tests/apps/wcphone/': 'apps watchconnectivity',
    'tests/apps/wcwatch/': 'apps watchconnectivity',
    'tests/apps/webtest/': 'apps determinism system webview xctest',
    'tests/audio/': '', 'tests/fidelity/': '', 'tests/reference/': '',
    'tests/camera/': 'camera',
    'tests/cli/': 'cli determinism launch system',
    'tests/containers/': 'containers isolation',
    'tests/crash/': 'crash exit-status runs stress',
    'tests/daemons/': 'daemons',
    'tests/determinism/': 'determinism',
    'tests/hub/': WINDOWS,
    'tests/isolation/': 'isolation',
    'tests/keychain/': 'exit-status isolation keychain',
    'tests/launch/': 'launch',
    'tests/locale/': 'locale',
    'tests/motion/': 'motion',
    'tests/mps/': 'mps',
    'tests/net/': 'isolation network',
    'tests/pboard/': 'pasteboard',
    'tests/reload/': 'build reload',
    'tests/remote/': 'phone',
    'tests/swift/': 'conformances',
    'tests/system/': 'system',
    'tests/window/': 'window',
    'tests/xctest/': 'xctest',
}


class Failed(Exception):
    pass


class Skipped(Exception):
    pass


class Check:
    def __init__(self, path):
        self.path = path
        self.name, self.kind = os.path.splitext(os.path.basename(path))
        self.options, self.env = {}, {}
        with open(path, encoding='utf-8') as f:
            head = [next(f, '') for _ in range(40)]
        for line in head:
            m = re.match(r'\s*(?://|#)\s*check:\s*(.*)$', line)
            for word in shlex.split(m.group(1)) if m else []:
                key, _, value = word.partition('=')
                if key not in KEYS:
                    raise SystemExit(f'{path}: unknown option "{key}" in its check: line')
                if key == 'env':
                    name, _, value = value.partition('=')
                    self.env[name] = value
                else:
                    self.options[key] = value or True
        self.timeout = float(self.options.get('timeout', 120))
        if self.kind == '.js' and 'app' not in self.options:
            raise SystemExit(f'{path}: a script needs "// check: app=<name in build/apps>"')
        self.label = self.name   # with its part, runtime and round, if there are more
        self.runner, self.time, self.tests = None, 0, []

    def variant(self, label, **values):
        check = copy.copy(self)
        check.label = label
        vars(check).update(values)
        return check

    def split(self, times):
        """Its parts, which run at the same time: those named by parts=a,b, which the script finds in $PART, or for parts=3
        its Python tests in three groups that take about as long; a class stays whole unless it is long."""
        parts = str(self.options.get('parts', ''))
        time_of = lambda label, unknown: times.get(label, FIRST_TIMES.get(label, unknown))
        if not parts:
            return [self.variant(self.name, time=time_of(self.name, UNKNOWN_TIME))]
        if not parts.isdigit():
            return [self.variant(f'{self.name}-{p}', env=dict(self.env, PART=p), time=time_of(f'{self.name}-{p}', UNKNOWN_TIME)) for p in parts.split(',')]
        time_of_test = lambda t: time_of(f'{self.name}:{t}', 2)
        share = sum(time_of_test(t) for tests in self.classes().values() for t in tests) / int(parts)
        units = []
        for name, tests in self.classes().items():
            time = sum(map(time_of_test, tests))
            units += [(time_of_test(t), t) for t in tests] if time > share / 2 else [(time, f'{name}.*')]
        groups = [self.variant(f'{self.name}-{n + 1}', tests=[]) for n in range(int(parts))]
        for time, tests in sorted(units, reverse=True):
            group = min(groups, key=lambda g: g.time)
            group.tests.append(tests)
            group.time += time
        return [g for g in groups if g.tests]

    def has_tests(self):
        with open(self.path, encoding='utf-8') as f:
            return 'python3 -m unittest' in f.read()

    def classes(self):
        """{class: its tests}, as unittest names them."""
        with open(self.path, encoding='utf-8') as f:
            folder = re.search(r'-s \$ROOT/(\S+)', f.read())[1]
        found = {}
        for path in sorted(glob.glob(os.path.join(ROOT, folder, 'test*.py'))):
            module = os.path.basename(path)[:-3]
            with open(path, encoding='utf-8') as f:
                for c in ast.parse(f.read()).body:
                    if isinstance(c, ast.ClassDef):
                        inherited = [t for b in c.bases if isinstance(b, ast.Name) for t in found.get(f'{module}.{b.id}', [])]
                        names = [t.rpartition('.')[2] for t in inherited] + [d.name for d in c.body if isinstance(d, ast.FunctionDef) and d.name.startswith('test')]
                        found[f'{module}.{c.name}'] = [f'{module}.{c.name}.{n}' for n in dict.fromkeys(names)]
        return found

    def again(self):
        """What to run again of it after it failed: of Python tests only those that did."""
        found = (re.match(r'(?:FAIL|ERROR): (\w+) \((\w+\.\w+)', line) for line in tail(os.path.join(RESULTS, self.label, 'output.log'), 1000000))
        failed = [f'{m[2]}.{m[1]}' if m[1].startswith('test') else f'{m[2]}.*' for m in found if m] if self.has_tests() else []
        return self.variant(self.label + '.again', tests=failed or self.tests)

    def test_times(self):
        """{test: seconds}, as unittest printed them"""
        times = {}
        for line in tail(os.path.join(RESULTS, self.label, 'output.log'), 1000):
            m = re.match(r'(\d+\.\d+)s\s+(test\w+) \((\w+\.\w+)', line)
            if m:
                times[f'{self.name}:{m[3]}.{m[2]}'] = float(m[1])
        return times


class Server:
    """A SimRun of our own: its socket, data and log are in `dir`, which its processes' environment names."""

    def __init__(self, dir, env):
        self.dir = dir
        os.makedirs(os.path.join(dir, 'data'))
        self.env = dict(env, SIMRUND_SOCKET=os.path.join(dir, 's.sock'), SIMRUN_DATA=os.path.join(dir, 'data'),
                        SIMRUND_LOG=os.path.join(dir, 'simrund.log'))

    def processes(self):
        out = subprocess.run(['ps', '-axEww', '-o', 'pid=,command='], capture_output=True, text=True, errors='replace', timeout=20).stdout
        mark = f' SIMRUN_DATA={self.dir}/data '
        return {int(l.split(None, 1)[0]): l.split(None, 1)[1].split(' SIMRUN')[0][:160] for l in out.splitlines() if mark in l + ' '}

    def stop(self):
        """Stops it; returns what outlived it (and is then killed)."""
        subprocess.run([SIMRUN, 'stop'], env=self.env, capture_output=True, timeout=60)
        for _ in range(100):
            try:
                left = self.processes()
            except subprocess.TimeoutExpired:
                return ["unknown, for macOS's ps doesn't answer"]
            if not left:
                return []
            time.sleep(0.1)
        for pid in left:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        return [f'{pid} {command}' for pid, command in left.items()]


class Runner:
    def __init__(self, args, runtime):
        self.args = args
        self.tmp = tempfile.mkdtemp(prefix='simrun-check-', dir='/tmp')
        self.children, self.lock, self.stopping = set(), threading.Lock(), False
        env = {k: v for k, v in os.environ.items() if not re.match(r'(SIMRUN|SIMRUND|SIMNS|DYLD|MAKE|MFLAGS|SCENES)', k)}
        env.update(SIMRUN_SERVER=os.path.join(ROOT, 'build/SimRun.app/Contents/MacOS/SimRun'), SIMRUND_IDLE='120', SIMRUN_HEADLESS='1',
                   AUDIO_MUTE='1', LLVM_PROFILE_FILE='/dev/null', SIMRUN=SIMRUN, ROOT=ROOT, APPS=os.path.join(ROOT, 'build/apps'),
                   SIMRUND_PERMISSIONS='camera:undetermined,microphone:undetermined,audio-capture:undetermined',   # macOS isn't asked
                   TESTS=os.path.join(ROOT, 'build/tests'), CHECKS=os.path.join(ROOT, 'build/checks'),
                   PATH=os.path.dirname(SIMRUN) + ':' + env['PATH'])
        self.runtimes = json.loads(subprocess.run(['xcrun', 'simctl', 'list', 'runtimes', '-j'], capture_output=True, text=True, check=True).stdout)['runtimes']
        self.runtimes = [r for r in self.runtimes if r.get('isAvailable') and r.get('runtimeRoot')]
        self.runtime = self.pick_runtime(runtime)
        env['SIMRUN_RUNTIME_ROOT'] = self.runtime['runtimeRoot']
        env['RUNTIME_VERSION'] = self.runtime['version']
        self.env = env
        self.shared, self.hooks = Server(os.path.join(self.tmp, 'shared'), env), set()

    def pick_runtime(self, spec):
        ios = [r for r in self.runtimes if r.get('platform', 'iOS') == 'iOS']
        found = [r for r in ios if not spec or spec in (r['version'], r['buildversion'], r['name'], r['identifier'], r['runtimeRoot'])]
        if not found:
            raise SystemExit(f'no installed iOS runtime {spec or ""}: there is ' + (', '.join(f"{r['name']} ({r['buildversion']})" for r in ios) or 'none'))
        return max(found, key=lambda r: version(r['version']))

    def spawn(self, argv, env, out):
        with self.lock:
            if self.stopping:
                raise Failed('interrupted')
            p = subprocess.Popen(argv, env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT, cwd=ROOT, start_new_session=True)
            self.children.add(p)
        return p

    def end(self, p):
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        p.wait()
        with self.lock:
            self.children.discard(p)

    def wait(self, p, deadline, what):
        try:
            return p.wait(max(0.1, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            raise Failed(f'timed out: {what}')

    def unmet(self, check):
        for need in str(check.options.get('needs', '')).split(','):
            if need == 'watchos' and not any(r.get('platform') == 'watchOS' for r in self.runtimes):
                return 'no watchOS runtime'
            if need == 'network' and not online():
                return 'no network'
            if need not in ('', 'watchos', 'network'):
                raise Failed(f'unknown need "{need}"')
        if 'min' in check.options and version(self.runtime['version']) < version(check.options['min']):
            return f"needs iOS {check.options['min']}"
        return None

    @contextlib.contextmanager
    def slot(self):
        """One of the Mac's SLOTS, shared with the other check.py that run."""
        os.makedirs(SLOTS_DIR, exist_ok=True)
        while not self.stopping:
            for n in range(SLOTS):
                with open(os.path.join(SLOTS_DIR, str(n)), 'w') as f:
                    try:
                        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except BlockingIOError:
                        continue
                    yield
                    return
            time.sleep(0.3)
        raise Failed('interrupted')

    def run(self, check):
        with self.slot():
            return self.run_now(check)

    def run_now(self, check):
        start = time.monotonic()
        result, why = 'ok', ''
        dir = os.path.join(RESULTS, check.label)
        shutil.rmtree(dir, ignore_errors=True)
        os.makedirs(dir)
        server = self.shared
        try:
            missing = self.unmet(check)
            if missing:
                raise Skipped(missing)
            own = check.options.get('own-server')
            if own is True or own and check.env.get('PART') in own.split(','):
                server = Server(os.path.join(self.tmp, check.label), self.env)
            tmp = os.path.join(self.tmp, check.label + '.tmp')
            os.makedirs(tmp)
            env = dict(server.env, **check.env, TMP=tmp, PROFILE='check-' + check.label)
            with open(os.path.join(dir, 'output.log'), 'wb') as out:
                getattr(self, 'run_' + {'.js': 'script', '.sh': 'shell', '.m': 'program'}[check.kind])(check, env, dir, out, start + check.timeout)
        except Skipped as e:
            result, why = 'skip', str(e)
        except Failed as e:
            result, why = 'FAIL', str(e)
        except Exception as e:
            result, why = 'FAIL', f'{type(e).__name__}: {e}'
        if server is not self.shared:
            left = server.stop()
            if left and result == 'ok':
                result, why = 'FAIL', 'processes outlived SimRun: ' + '; '.join(left)
            if os.path.exists(server.env['SIMRUND_LOG']):
                shutil.copy(server.env['SIMRUND_LOG'], os.path.join(dir, 'simrund.log'))
        return check, result, why, time.monotonic() - start

    def run_shell(self, check, env, dir, out, deadline):
        with open(check.path, encoding='utf-8') as f:
            shell = f.readline()
        p = self.spawn([*(shlex.split(shell[2:]) if shell.startswith('#!') else ['/bin/zsh', '-f']), check.path,
                        *(['-k', self.args.test] if self.args.test else []),
                        *(['--durations', '0'] if check.has_tests() and sys.version_info >= (3, 12) else []), *(a for t in check.tests for a in ('-k', t))], env, out)
        try:
            status = self.wait(p, deadline, 'the script')
        finally:
            self.end(p)
        if self.args.test and status in (0, 5) and any(l.startswith('Ran 0 tests') for l in tail(out.name, 10)):
            raise Skipped(f'no test "{self.args.test}"')
        if status == SKIP:
            out.flush()
            raise Skipped((tail(out.name, 1) or ['it says so'])[0].strip())
        if status:
            raise Failed(f'exit status {status}')

    def run_program(self, check, env, dir, out, deadline):
        p = self.spawn([SIMRUN, 'run', '--headless', '--mute', '-p', env['PROFILE'], os.path.join(ROOT, 'build/checks', check.name)] +
                       shlex.split(str(check.options.get('args', ''))), env, out)
        try:
            status = self.wait(p, deadline, 'the program')
        finally:
            self.end(p)
        if status == SKIP:
            out.flush()
            raise Skipped((tail(out.name, 1) or ['it says so'])[0].strip())
        if status:
            raise Failed(f'exit status {status}')

    def run_script(self, check, env, dir, out, deadline):
        app, target = check.options['app'], ['-p', env['PROFILE'], check.options['app']]
        simrun = lambda *a, **k: subprocess.run([SIMRUN, *a], env=env, cwd=ROOT, capture_output=True, text=True, timeout=60, **k)
        with open(os.path.join(dir, 'app.log'), 'wb') as log:
            run = self.spawn([SIMRUN, 'run', '--headless', '--mute', '-p', env['PROFILE'], os.path.join(env['APPS'], app + '.app')] +
                             shlex.split(str(check.options.get('args', ''))), env, log)
        eval_ = None
        try:
            while simrun('eval', *target, 'true').returncode:
                if run.poll() is not None:
                    raise Failed(f'{app} exited with status {run.returncode} before it could take a script')
                if time.monotonic() > deadline:
                    raise Failed(f'timed out: {app} never took a script')
                time.sleep(0.2)
            source = os.path.join(env['TMP'], 'script.js')
            with open(check.path, encoding='utf-8') as f, open(source, 'w', encoding='utf-8') as g:
                # a loaded Mac; on line 1, so errors keep their lines
                g.write(f"app.setDefaultTimeout(20000); const PART = '{check.env.get('PART', '')}'; {f.read()}")
            eval_ = self.spawn([SIMRUN, 'eval', *target, '--timeout', str(check.timeout), '-f', source], env, out)
            status = self.wait(eval_, deadline, 'the script')
            if status:
                raise Failed(f'the script failed (exit status {status})')
            if run.poll() is not None:
                raise Failed(f'{app} exited with status {run.returncode}')
        except Failed:
            for args, name in (['screenshot', *target, '-o', os.path.join(dir, 'screen.png')], None), (['eval', *target, 'app.snapshot({ all: true })'], 'snapshot.txt'):
                try:
                    r = simrun(*args)
                    if name and not r.returncode:
                        with open(os.path.join(dir, name), 'w') as f:
                            f.write(r.stdout)
                except subprocess.TimeoutExpired:
                    pass
            raise
        finally:
            if eval_:
                self.end(eval_)
            if run.poll() is None:
                simrun('quit', *target)
            self.end(run)

    def end_all(self):
        with self.lock:
            self.stopping = True
            children = list(self.children)
        for p in children:
            self.end(p)

    def close(self):
        self.end_all()
        left = self.shared.stop()
        for log in glob.glob(os.path.join(self.tmp, '*', '*', 'hooks.log')):
            self.hooks.update(tail(log, 1000000))
        if os.path.exists(self.shared.env['SIMRUND_LOG']):
            shutil.copy(self.shared.env['SIMRUND_LOG'], os.path.join(RESULTS, f"simrund-{self.runtime['version']}.log"))
        shutil.rmtree(self.tmp, ignore_errors=True)
        return left


def version(s):
    return tuple(int(x) for x in re.findall(r'\d+', str(s)))


def tail(path, n):
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            return f.read().splitlines()[-n:]
    except OSError:
        return []


def online(state={}):
    if 'ok' not in state:
        state['ok'] = subprocess.run(['curl', '-sfm', '10', '-o', '/dev/null', 'https://example.com/']).returncode == 0
    return state['ok']


def affected(files, names):
    """The names of the checks that a change of these files can break."""
    chosen = set()
    for file in files:
        if file.startswith('tests/checks/'):
            chosen.add(os.path.splitext(os.path.basename(file))[0])
            continue
        path = max((p for p in AFFECTS if file.startswith(p)), key=len, default=None)
        if path is None or AFFECTS[path] == ALL:
            print(f'every check, for {file} has changed')
            return names
        if file.startswith('src/sim/'):
            chosen.add('runtime-names')
        chosen.update((AFFECTS[path] + (' ' + BASICS if file.startswith('src/') else '')).split())
    return chosen


def changed_files():
    git = lambda *a: subprocess.run(['git', *a], cwd=ROOT, capture_output=True, text=True, check=True).stdout.split('\0')
    base = git('merge-base', 'origin/main', 'HEAD')[0].strip()
    return sorted({f for f in git('diff', '-z', '--name-only', '--no-renames', base) + git('ls-files', '-z', '--others', '--exclude-standard') if f})


def explain(check, why):
    dir = os.path.join(RESULTS, check.label)
    print(f'======== {check.label}: {why}\n         tests/checks/{check.name}{check.kind}, everything in {os.path.relpath(dir, ROOT)}/')
    for name, n in ('output.log', 40), ('app.log', 25), ('simrund.log', 15):
        lines = [l for l in tail(os.path.join(dir, name), 1000) if not re.match(r'\d+\.\d+s\s+\w+ \(|Slowest test durations', l)][-n:]
        if lines:
            print(f'-------- {name}')
            print('\n'.join(l[:300] for l in lines))
    print('========', flush=True)


def read_times():
    try:
        with open(TIMES, encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def main():
    ap = argparse.ArgumentParser(description='Runs the checks in tests/checks (docs/checks.md).')
    ap.add_argument('names', nargs='*', help='only the checks whose name contains one of these')
    ap.add_argument('-r', '--runtime', default='', help='the iOS runtime: its version or build, or several with commas (default: the newest)')
    ap.add_argument('-j', '--jobs', type=int, default=SLOTS, help=f'checks at a time (at most {SLOTS} on this Mac, whoever runs them)')
    ap.add_argument('-n', '--repeat', type=int, default=1, metavar='N', help='run them N times, one round after another')
    ap.add_argument('-k', '--test', help='only the tests with this in their name, of the checks made of Python tests')
    ap.add_argument('-c', '--changed', action='store_true', help='only those that the changes since origin/main can break')
    ap.add_argument('-l', '--list', action='store_true', help='list the checks')
    args = ap.parse_args()
    checks = [Check(os.path.join(CHECKS, f)) for f in sorted(os.listdir(CHECKS)) if os.path.splitext(f)[1] in ('.js', '.sh', '.m')]
    names = {c.name for c in checks}
    unknown = {n for value in (*AFFECTS.values(), BASICS) if value != ALL for n in value.split()} - names
    if unknown:
        raise SystemExit(f'AFFECTS names checks that are not there: {", ".join(sorted(unknown))}')
    if args.changed:
        chosen = affected(changed_files(), names)
        checks = [c for c in checks if any(c.name == n or c.name.startswith(n + '-') for n in chosen)]
        if not checks:
            print('no check for what has changed')
            return 0
    times = read_times()
    if args.test:
        checks = [c for c in checks if c.has_tests()]
    else:
        checks = [part for c in checks for part in c.split(times)]
    checks = [c for c in checks if not args.names or any(n in c.label for n in args.names)]
    if args.list:
        print('\n'.join(dict.fromkeys(c.name for c in checks)))
        return 0
    if not checks:
        print('no such check', file=sys.stderr)
        return 2
    os.makedirs(RESULTS, exist_ok=True)
    runners = [Runner(args, runtime) for runtime in dict.fromkeys(args.runtime.split(','))]
    checks = [c.variant(c.label + (f"-{r.runtime['version']}" if len(runners) > 1 else ''), runner=r) for c in checks for r in runners]
    checks.sort(key=lambda c: -c.time * (1.2 if c.kind == '.js' else 1))
    for ended in signal.SIGTERM, signal.SIGHUP:
        signal.signal(ended, lambda number, _: sys.exit(128 + number))
    start, results = time.monotonic(), []
    rounds = [[c.variant(f'{c.label}.{n + 1}') for c in checks] for n in range(args.repeat)] if args.repeat > 1 else [checks]
    runtimes = ' and '.join('{name} ({buildversion})'.format(**r.runtime) for r in runners)
    print(f"{len(checks)} checks{f', {args.repeat} times,' if args.repeat > 1 else ''} on {runtimes}, "
          f"{args.jobs} at a time, load {os.getloadavg()[0]:.1f}", flush=True)

    failed, flaky, left, lock = [], [], [], threading.Lock()

    def report(check, result, why, took):
        with lock:
            print(f"{result:4}  {check.label:28} {took:6.1f} s{'  ' + why if why else ''}", flush=True)
            if result == 'FAIL':
                explain(check, why)
            elif result == 'ok' and not args.test and not check.label.endswith('.again'):
                times.update(check.test_times() if check.tests else {'-'.join(filter(None, [check.name, check.env.get('PART')])): round(took, 1)})

    def run(check):
        ran = check.runner.run(check)
        if check.runner.stopping:
            return
        report(*ran)
        results.append(ran[:3])
        if ran[1] == 'FAIL':
            failed.append(ran[0])
            if args.repeat == 1 and len(failed) <= FEW:   # at once, in the same place of the pool
                again = check.runner.run(check.again())
                report(*again)
                if again[1] != 'FAIL':
                    flaky.append(ran[:3])

    try:
        for round_ in rounds:
            with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
                try:
                    for f in concurrent.futures.as_completed([pool.submit(run, c) for c in round_]):
                        f.result()
                except BaseException:
                    pool.shutdown(wait=False, cancel_futures=True)
                    for r in runners:
                        r.end_all()
                    raise
        if len(failed) > FEW:
            flaky = []
        results = [r for r in results if r not in flaky]
    finally:
        left = [l for r in runners for l in r.close()]
        with open(TIMES, 'w', encoding='utf-8') as f:
            json.dump(times, f, indent=1, sort_keys=True)

    failed = [(c, why) for c, result, why in results if result == 'FAIL']
    print()
    for c, _, why in flaky:
        print(f'FLAKY  {c.label}: failed, then passed: {why}, see {os.path.relpath(os.path.join(RESULTS, c.label), ROOT)}/')
    for c, why in failed:
        print(f'FAIL  {c.label}: {why}, see {os.path.relpath(os.path.join(RESULTS, c.label), ROOT)}/')
    if left:
        print('FAIL  processes outlived SimRun:\n  ' + '\n  '.join(left))
    hooks = sorted({h for r in runners for h in r.hooks})
    if hooks:
        print('FAIL  hooks that could not be installed (src/sim/common/hook.h):\n  ' + '\n  '.join(hooks))
    if args.repeat > 1:
        for c in checks:
            ran = [r for other, r, _ in results if other.label.rpartition('.')[0] == c.label and r != 'skip']
            print(f"{c.label:28} failed {ran.count('FAIL')} of {len(ran)}")
    if args.test and results and all(why.startswith('no test ') for _, _, why in results):
        print(f'no such test: {args.test}', file=sys.stderr)
        return 2
    count = lambda what: sum(r == what for _, r, _ in results)
    print(f"{'FAILED' if failed or left or hooks else 'PASSED'}: {count('ok')} ok, {count('FAIL')} failed, {len(flaky)} failed, then passed, "
          f"{count('skip')} skipped in {time.monotonic() - start:.0f} s (load {os.getloadavg()[0]:.1f})")
    return 1 if failed or left or hooks else 0


if __name__ == '__main__':
    sys.exit(main())
