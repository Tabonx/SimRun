#!/usr/bin/env python3
"""Runs the checks in tests/checks (docs/checks.md): `make check`, or tests/check.py [option...] [name...]."""
import argparse, copy, concurrent.futures, json, os, re, shlex, shutil, signal, subprocess, sys, tempfile, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHECKS = os.path.join(ROOT, 'tests/checks')
RESULTS = os.path.join(ROOT, 'build/check-results')
SIMRUN = os.path.join(ROOT, 'build/bin/simrun')
SKIP = 77
KEYS = {'app', 'args', 'env', 'timeout', 'needs', 'min', 'own-server', 'alone'}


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
        self.label = self.name   # with its round, if there are more

    def in_round(self, n):
        check = copy.copy(self)
        check.label = f'{self.name}.{n}'
        return check

    def has_tests(self):
        with open(self.path, encoding='utf-8') as f:
            return 'python3 -m unittest' in f.read()


class Server:
    """A SimRun of our own: its socket, data and log are in `dir`, which its processes' environment names."""

    def __init__(self, dir, env):
        self.dir = dir
        os.makedirs(os.path.join(dir, 'data'))
        self.env = dict(env, SIMRUND_SOCKET=os.path.join(dir, 's.sock'), SIMRUN_DATA=os.path.join(dir, 'data'),
                        SIMRUND_LOG=os.path.join(dir, 'simrund.log'))

    def processes(self):
        out = subprocess.run(['ps', '-axEww', '-o', 'pid=,command='], capture_output=True, text=True, errors='replace').stdout
        mark = f' SIMRUN_DATA={self.dir}/data '
        return {int(l.split(None, 1)[0]): l.split(None, 1)[1].split(' SIMRUN')[0][:160] for l in out.splitlines() if mark in l + ' '}

    def stop(self):
        """Stops it; returns what outlived it (and is then killed)."""
        subprocess.run([SIMRUN, 'stop'], env=self.env, capture_output=True, timeout=60)
        for _ in range(100):
            left = self.processes()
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
    def __init__(self, args):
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
        self.runtime = self.pick_runtime(args.runtime)
        env['SIMRUN_RUNTIME_ROOT'] = self.runtime['runtimeRoot']
        env['RUNTIME_VERSION'] = self.runtime['version']
        self.env = env
        self.shared = Server(os.path.join(self.tmp, 'shared'), env)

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

    def run(self, check):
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
            if 'own-server' in check.options:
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
                        *(['-k', self.args.test] if self.args.test else [])], env, out)
        try:
            status = self.wait(p, deadline, 'the script')
        finally:
            self.end(p)
        if self.args.test and status in (0, 5) and any(l.startswith('Ran 0 tests') for l in tail(out.name, 5)):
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
                g.write('app.setDefaultTimeout(20000); ' + f.read())   # a loaded Mac; on line 1, so errors keep their lines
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

    def close(self):
        with self.lock:
            self.stopping = True
            children = list(self.children)
        for p in children:
            self.end(p)
        left = self.shared.stop()
        if os.path.exists(self.shared.env['SIMRUND_LOG']):
            shutil.copy(self.shared.env['SIMRUND_LOG'], os.path.join(RESULTS, 'simrund.log'))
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


def main():
    ap = argparse.ArgumentParser(description='Runs the checks in tests/checks (docs/checks.md).')
    ap.add_argument('names', nargs='*', help='only the checks whose name contains one of these')
    ap.add_argument('-r', '--runtime', help='the iOS runtime to run on: a version or build (default: the newest installed)')
    ap.add_argument('-j', '--jobs', type=int, default=max(2, min(6, (os.cpu_count() or 4) // 2)), help='checks at a time')
    ap.add_argument('-n', '--repeat', type=int, default=1, metavar='N', help='run them N times, one round after another')
    ap.add_argument('-k', '--test', help='only the tests with this in their name, of the checks made of Python tests')
    ap.add_argument('-l', '--list', action='store_true', help='list the checks')
    args = ap.parse_args()
    checks = [Check(os.path.join(CHECKS, f)) for f in sorted(os.listdir(CHECKS)) if os.path.splitext(f)[1] in ('.js', '.sh', '.m')]
    checks = [c for c in checks if not args.names or any(n in c.name for n in args.names)]
    checks = [c for c in checks if not args.test or c.has_tests()]
    if args.list:
        print('\n'.join(c.name for c in checks))
        return 0
    if not checks:
        print('no such check', file=sys.stderr)
        return 2
    os.makedirs(RESULTS, exist_ok=True)
    runner = Runner(args)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    start, results = time.monotonic(), []
    rounds = [[c.in_round(n + 1) for c in checks] for n in range(args.repeat)] if args.repeat > 1 else [checks]
    print(f"{len(checks)} checks{f', {args.repeat} times,' if args.repeat > 1 else ''} on {runner.runtime['name']} ({runner.runtime['buildversion']}), {args.jobs} at a time, load {os.getloadavg()[0]:.1f}", flush=True)

    def report(future):
        check, result, why, took = future.result()
        results.append((check, result, why))
        print(f"{result:4}  {check.label:28} {took:6.1f} s{'  ' + why if why else ''}", flush=True)
    left = []
    try:
        # a check that is `alone` measures or stresses the Mac: after the others, one at a time
        for round in rounds:
            for group, jobs in ([c for c in round if 'alone' not in c.options], args.jobs), ([c for c in round if 'alone' in c.options], 1):
                with concurrent.futures.ThreadPoolExecutor(jobs) as pool:
                    for f in concurrent.futures.as_completed([pool.submit(runner.run, c) for c in group]):
                        report(f)
    finally:
        left = runner.close()

    failed = [(c, why) for c, result, why in results if result == 'FAIL']
    for c, why in failed:
        dir = os.path.join(RESULTS, c.label)
        print(f'\n======== {c.label}: {why}\n         tests/checks/{c.name}{c.kind}, everything in {os.path.relpath(dir, ROOT)}/')
        for name, n in ('output.log', 40), ('app.log', 25), ('simrund.log', 15):
            lines = tail(os.path.join(dir, name), n)
            if lines:
                print(f'-------- {name}')
                print('\n'.join(l[:300] for l in lines))
    if left:
        print('\nFAIL  processes outlived SimRun:\n  ' + '\n  '.join(left))
    if args.repeat > 1:
        print()
        for c in checks:
            ran = [r for other, r, _ in results if other.name == c.name and r != 'skip']
            print(f"{c.name:28} failed {ran.count('FAIL')} of {len(ran)}")
    if args.test and all(why.startswith('no test ') for _, _, why in results):
        print(f'no such test: {args.test}', file=sys.stderr)
        return 2
    count = lambda what: sum(r == what for _, r, _ in results)
    print(f"\n{'FAILED' if failed or left else 'PASSED'}: {count('ok')} ok, {count('FAIL')} failed, {count('skip')} skipped in {time.monotonic() - start:.0f} s (load {os.getloadavg()[0]:.1f})")
    return 1 if failed or left else 0


if __name__ == '__main__':
    sys.exit(main())
