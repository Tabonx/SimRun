#!/usr/bin/env python3
"""Runs the checks in tests/checks (docs/checks.md): `make check`, or tests/check.py [option...] [name...]."""
import argparse, ast, collections, concurrent.futures, contextlib, copy, ctypes, fcntl, functools, glob, itertools, json, os, re, shlex, shutil, signal, socket, subprocess, sys, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHECKS = os.path.join(ROOT, 'tests/checks')
RESULTS = os.path.join(ROOT, 'build/check-results')
FAILURES = os.path.join(ROOT, 'build/failed-checks')
TIMES = os.path.join(ROOT, 'build/check-times.json')
FLAKY = os.path.join(ROOT, 'build/flaky-checks.log')
SKYROOM = os.path.join(ROOT, 'build/bin/skyroom')
SKIP = 77
UNDECIDED = 'UNDECIDED'   # neither passed nor failed: SkyRoom didn't answer
UNREACHABLE = re.compile(r"(cannot|can't) reach SkyRoom")   # src/host/skyroom/client.m, src/sim/shims/xctest/daemon.m
ANSWER_TIME = 60   # of a skyroom command
KEYS = {'app', 'args', 'env', 'timeout', 'needs', 'min', 'own-server', 'parts', 'slow', 'any-runtime', 'macos', 'covers'}
CHUNK = 8   # tests of one Python class that run in one go
SLOTS = max(2, min(os.cpu_count() or 4, os.sysconf('SC_PAGE_SIZE') * os.sysconf('SC_PHYS_PAGES') >> 31))   # checks at a time on this Mac, of every checkout together
JOBS = max(2, SLOTS * 2 // 3)   # of one run, so that others find a slot
SLOTS_DIR = '/tmp/skyroom-check-slots'
FOLDERS = '/tmp/skyroom-check-'
TIMED_OUT = 'timed out'
NOT_STOPPED = '`skyroom stop` took too long'
KEPT = 20   # failures of one check, or of one of its parts, whose files stay
FEW = 5   # failures that may be flakes; more of them are a break, also those that then passed
BASICS = {'exit-status', 'hello', 'runtime-names', 'swiftui'}   # after any change in src/
READS_ALL = 'doc-links'   # after any change
UNTESTED = re.compile(r'\.|docs/|tools/(?!sandbox)|tests/(audio|fidelity|reference|scripts)/|LICENSE|.*\.md$')


class Failed(Exception):
    pass


class Skipped(Exception):
    pass


class Undecided(Exception):
    pass


class Check:
    def __init__(self, path):
        self.path = path
        self.name, self.kind = os.path.splitext(os.path.basename(path))
        self.text, self.options, self.env, self.covers = read(path), {}, {}, []
        for line in self.text.splitlines()[:40]:
            m = re.match(r'\s*(?://|#)\s*check:\s*(.*)$', line)
            for word in shlex.split(m.group(1)) if m else []:
                key, _, value = word.partition('=')
                if key not in KEYS:
                    raise SystemExit(f'{path}: unknown option "{key}" in its check: line')
                if key == 'env':
                    name, _, value = value.partition('=')
                    self.env[name] = value
                elif key == 'covers':
                    part, _, paths = value.rpartition(':')
                    self.covers += [(part, path) for path in paths.split(',')]
                    for path in paths.split(','):
                        if not glob.glob(os.path.join(ROOT, path + '*')):
                            raise SystemExit(f'{self.path}: it covers {path}, which is not there')
                else:
                    self.options[key] = value or True
        self.timeout = float(self.options.get('timeout', 120))
        self.label = self.unit = self.name   # its label also has its runtime and round, if there are more
        self.runner, self.module, self.tests, self.dir = None, None, [], None   # dir: what it left
        self.slow = self.options.get('slow') is True

    def variant(self, label, **values):
        check = copy.copy(self)
        check.label = label
        vars(check).update(values)
        return check

    def parts_with(self, option):
        value = self.options.get(option, True)
        return [] if value is True else value.split(',')

    def has(self, option):
        """Whether it has this option, itself or as one of the parts that the option names."""
        return self.options.get(option) is True or self.env.get('PART') in self.parts_with(option)

    def split(self):
        """Its parts, which run at the same time: those named by parts=a,b, which the script finds in $PART, or for
        parts=classes the classes of its Python tests, a long one in chunks."""
        parts = self.options.get('parts')
        if not parts:
            return [self]
        classes = self.classes() if parts == 'classes' else {}
        names = list(classes) or parts.split(',')
        unknown = {p for option in ('slow', 'any-runtime', 'own-server', 'macos') for p in self.parts_with(option)} | {p for p, _ in self.covers if p}
        unknown -= set(names)
        if unknown:
            raise SystemExit(f'{self.path}: there is no part {", ".join(sorted(unknown))}')
        if not classes:
            return [self.part(p, f'{self.name}-{p}') for p in names]
        found = []
        for name, (module, tests) in classes.items():
            chunks = [tests[i:i + CHUNK] for i in range(0, len(tests), CHUNK)]
            for n, chunk in enumerate(chunks, 1):
                label = f'{self.name}-{name}' + (f'-{n}' if len(chunks) > 1 else '')
                found.append(self.part(name, label, tests=chunk, module=module, text=self.text + read(os.path.join(ROOT, module))))
        return found

    def part(self, part, label, **values):
        slow = part in self.parts_with('slow')
        covers = [(p, path) for p, path in self.covers if p == part or not p and not slow]
        return self.variant(label, unit=label, env=dict(self.env, PART=part), slow=slow or self.slow, covers=covers, **values)

    def classes(self):
        """{class: (its file, its tests as unittest names them)}"""
        folder, found = re.search(r'-s \$ROOT/(\S+)', self.text)[1], {}
        for path in sorted(glob.glob(os.path.join(ROOT, folder, 'test*.py'))):
            module = os.path.basename(path)[:-3]
            for made in ast.parse(read(path), path).body:
                tests = [f'{module}.{made.name}.{t.name}' for t in made.body if isinstance(t, ast.FunctionDef) and t.name.startswith('test')] if isinstance(made, ast.ClassDef) else []
                if tests:
                    found[made.name] = os.path.relpath(path, ROOT), tests
        return found

    def again(self):
        """What to run again of it after it failed: of Python tests only those that did."""
        output = read(os.path.join(self.dir, 'output.log'))
        failed = [f'{c}.{t}' for t, c in re.findall(r'^(?:FAIL|ERROR): (test\w+) \((\w+\.\w+)', output, re.M)]
        return self.variant(self.label + '.again', tests=failed or self.tests)

    def runs_for(self, file):
        """Whether a change of this file is in what it covers itself."""
        return file in (os.path.relpath(self.path, ROOT), self.module) or any(file.startswith(path) for _, path in self.covers)

    def mentions(self, file):
        """Whether it uses this file in tests/: an app by its name, anything else by its folder or the program made of it."""
        folder, rest = file.split('/', 2)[1:]
        if folder == 'apps':
            app = re.search(r'^(\w+)_DIR', read(os.path.join(ROOT, 'tests/apps', rest.split('/')[0], 'app.mk')), re.M)
            return app and re.search(rf'\b{app[1]}\b', self.text)
        return f'tests/{folder}' in self.text or f'$TESTS/{os.path.splitext(rest)[0]}' in self.text


class Server:
    """A SkyRoom of our own: its socket, data and log are in `dir`, which its processes' environment names."""

    def __init__(self, dir, env):
        self.dir = dir
        os.makedirs(os.path.join(dir, 'data'))
        self.env = dict(env, SKYROOMD_SOCKET=os.path.join(dir, 's.sock'), SKYROOM_DATA=os.path.join(dir, 'data'),
                        SKYROOMD_LOG=os.path.join(dir, 'skyroomd.log'))

    def processes(self):
        """{pid: its command}, from the kernel, for ps can take half a minute on a loaded Mac"""
        libc, pids, found = ctypes.CDLL(None), (ctypes.c_int * 10000)(), {}
        libc.proc_listpids(4, os.getuid(), pids, ctypes.sizeof(pids))   # PROC_UID_ONLY
        data = ctypes.create_string_buffer(1 << 20)
        for pid in filter(None, pids):
            size = ctypes.c_size_t(len(data))
            if libc.sysctl((ctypes.c_int * 3)(1, 49, pid), 3, data, ctypes.byref(size), None, ctypes.c_size_t(0)) == 0:   # KERN_PROCARGS2
                _, *strings = data[4:size.value].decode(errors='replace').split('\0')   # after the number of arguments
                if f'SKYROOM_DATA={self.dir}/data' in strings:
                    found[pid] = ' '.join(filter(None, strings)).split(' SKYROOM')[0][:160]
        return found

    def stop(self):
        """Stops it; returns whether it did within ANSWER_TIME, and what outlived it (and is then killed)."""
        stopped = True
        try:
            subprocess.run([SKYROOM, 'stop'], env=self.env, capture_output=True, timeout=ANSWER_TIME)
        except subprocess.TimeoutExpired:
            stopped = False
        for _ in range(100):
            left = self.processes()
            if not left:
                return stopped, []
            time.sleep(0.1)
        for pid in left:
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, signal.SIGKILL)
        return stopped, [f'{pid} {command}' for pid, command in left.items()]

    def forget_crashes(self):
        """Deletes macOS's reports of the crashes that it had, and no other: one it only cites is of another process."""
        log = read(self.env['SKYROOMD_LOG'])
        crashed = re.findall(r'\(pid (\d+)\) crashed: ', log)
        for report in re.findall(r'(?m)^full report: (\S+\.ips)$', log):
            pid = re.search(r'"pid" : (\d+)', read(report))
            if pid and pid[1] in crashed:
                os.remove(report)


def answers(path):
    with socket.socket(socket.AF_UNIX) as s:
        return s.connect_ex(path) == 0


def take_folder():
    """FOLDERS + the lowest number that no run has, and what keeps it. The number is used again, as macOS never forgets a path an app
    has started from, and looks through all of those with the app's name whenever it starts."""
    for number in itertools.count(1):
        folder = f'{FOLDERS}{number}'
        lock = open(folder + '.lock', 'w', encoding='utf-8')
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            lock.close()
            continue
        if not any(answers(path) for path in glob.glob(folder + '/*/s.sock')):   # a SkyRoom outlives a run that was killed
            shutil.rmtree(folder, ignore_errors=True)
            with contextlib.suppress(FileExistsError):
                os.mkdir(folder, 0o700)
                return folder, lock
        lock.close()


class Runner:
    def __init__(self, runtime):
        self.tmp, self.keeps_tmp = take_folder()
        self.children, self.lock, self.stopping = set(), threading.Lock(), False
        env = {k: v for k, v in os.environ.items() if not re.match(r'(SKYROOM|SKYROOMD|SIMNS|DYLD|MAKE|MFLAGS|SCENES)', k)}
        env.update(SKYROOM_SERVER=os.path.join(ROOT, 'build/SkyRoom.app/Contents/MacOS/SkyRoom'), SKYROOMD_IDLE='120', SKYROOM_HEADLESS='1',
                   AUDIO_MUTE='1', LLVM_PROFILE_FILE='/dev/null', SKYROOM=SKYROOM, ROOT=ROOT, APPS=os.path.join(ROOT, 'build/apps'),
                   SKYROOMD_PERMISSIONS='camera:undetermined,microphone:undetermined,audio-capture:undetermined',   # macOS isn't asked
                   TESTS=os.path.join(ROOT, 'build/tests'), CHECKS=CHECKS,
                   PATH=os.path.dirname(SKYROOM) + ':' + env['PATH'])
        self.runtimes = json.loads(subprocess.run(['xcrun', 'simctl', 'list', 'runtimes', '-j'], capture_output=True, text=True, check=True).stdout)['runtimes']
        self.runtimes = [r for r in self.runtimes if r.get('isAvailable') and r.get('runtimeRoot')]
        self.runtime = self.pick_runtime(runtime)
        env['SKYROOM_RUNTIME_ROOT'] = self.runtime['runtimeRoot']
        env['RUNTIME_VERSION'] = self.runtime['version']
        self.env = env
        self.shared, self.misfits = Server(os.path.join(self.tmp, 'shared'), env), set()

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
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.killpg(p.pid, signal.SIGKILL)
        p.wait()
        with self.lock:
            self.children.discard(p)

    def finish(self, p, deadline, out):
        status = None
        try:
            while status is None:
                with contextlib.suppress(subprocess.TimeoutExpired):   # also before the time is up: https://github.com/python/cpython/issues/162438
                    status = p.wait(max(0.1, deadline - time.monotonic()))
                if status is None and time.monotonic() >= deadline:
                    raise Failed(TIMED_OUT)
        finally:
            self.end(p)
        if status == SKIP:
            out.flush()
            raise Skipped((tail(out.name, 1) or ['it says so'])[0].strip())
        if status:
            raise Failed(f'exit status {status}')

    def unmet(self, check):
        if check.options.get('needs') == 'network' and not online():
            return 'no network'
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
        start = time.monotonic()
        result, why = 'ok', ''
        check.dir = dir = os.path.join(RESULTS, check.label)
        shutil.rmtree(dir, ignore_errors=True)
        os.makedirs(dir)
        server = self.shared
        try:
            missing = self.unmet(check)
            if missing:
                raise Skipped(missing)
            if check.has('own-server'):
                server = Server(os.path.join(self.tmp, check.label), self.env)
            tmp = os.path.join(self.tmp, check.label + '.tmp')
            os.makedirs(tmp)
            env = dict(server.env, **check.env, TMP=tmp, PROFILE='check-' + check.label)
            with open(os.path.join(dir, 'output.log'), 'wb') as out:
                (self.run_script if check.kind == '.js' else self.run_shell)(check, env, dir, out, start + check.timeout)
        except Skipped as e:
            result, why = 'skip', str(e)
        except Failed as e:
            result, why = 'FAIL', str(e)
        except Undecided as e:
            result, why = UNDECIDED, str(e)
        except Exception as e:
            result, why = 'FAIL', f'{type(e).__name__}: {e}'
        output = read(os.path.join(dir, 'output.log'))
        if result == 'FAIL' and why != TIMED_OUT and self.is_silent(output, read(os.path.join(dir, 'app.log'))):
            result = UNDECIDED
        mac_apps = os.path.join(server.dir, 'data/Containers/Data/Mac', f'Profiles/*/check-{check.label}' if server is self.shared else '*')
        if result == 'ok' and glob.glob(mac_apps) and not check.has('macos'):
            result, why = 'FAIL', 'it starts a macOS app and has no option macos'
        if server is not self.shared:
            stopped, left = server.stop()
            server.forget_crashes()
            if not stopped and result == 'ok':
                result, why = UNDECIDED, NOT_STOPPED
            elif left and result == 'ok':
                result, why = 'FAIL', 'processes outlived SkyRoom: ' + '; '.join(left)
            if os.path.exists(server.env['SKYROOMD_LOG']):
                shutil.copy(server.env['SKYROOMD_LOG'], os.path.join(dir, 'skyroomd.log'))
        if result in ('FAIL', UNDECIDED) and not self.stopping:
            test = re.search(r'(?m)^((?:FAIL|ERROR): .*)\n(?:.*\n)*?Traceback.*\n(?:(?: .*)?\n)*(.+)', output)   # unittest's, and its exception
            said = '; '.join(test.groups()) if test else (re.findall(r'(?m)^(?:FAIL|ERROR|\w*Error)\b.*', output) or output.splitlines()[-1:] or [''])[0]
            check.failure = f"{time.strftime('%F %T')}  load {os.getloadavg()[0]:.1f}  {check.label}: {why}: {said[:300]}\n"
            for log in glob.glob(os.path.join(server.dir, 'apps', f'*-check-{check.label}*.log' if server is self.shared else '*.log')):
                shutil.copy(log, dir)
            check.dir = keep(check)
        return check, result, why, time.monotonic() - start

    def is_silent(self, output, log):
        """Whether all that failed in a check says that SkyRoom didn't answer."""
        tests = re.split('(?m)^={70}$', output)[1:]   # unittest's
        others = re.split('(?m)^(?=FAIL )', output)[1:]   # of a script that goes on after one
        return all(map(UNREACHABLE.search, tests or (others if len(others) > 1 else [output + log])))

    def run_shell(self, check, env, dir, out, deadline):
        shell = shlex.split(check.text.splitlines()[0].removeprefix('#!')) if check.text.startswith('#!') else ['/bin/zsh', '-f']
        self.finish(self.spawn([*shell, check.path, *(a for t in check.tests for a in ('-k', t))], env, out), deadline, out)

    def run_script(self, check, env, dir, out, deadline):
        app, target = check.options['app'], ['-p', env['PROFILE'], check.options['app']]

        def skyroom(*a, to=subprocess.DEVNULL):
            """Its exit status, None without an answer"""
            with contextlib.suppress(subprocess.TimeoutExpired):
                return subprocess.run([SKYROOM, *a], env=env, cwd=ROOT, stdout=to, stderr=subprocess.DEVNULL, timeout=ANSWER_TIME).returncode

        with open(os.path.join(dir, 'app.log'), 'wb') as log:
            run = self.spawn([SKYROOM, 'run', '--headless', '--mute', '-p', env['PROFILE'], os.path.join(env['APPS'], app + '.app')] +
                             shlex.split(str(check.options.get('args', ''))), env, log)
        try:
            while skyroom('eval', *target, 'true') != 0:
                if run.poll() is not None or time.monotonic() > deadline:
                    raise Failed(f'{app} never took a script')
                time.sleep(0.2)
            source = os.path.join(env['TMP'], 'script.js')
            with open(source, 'w', encoding='utf-8') as f:
                # a loaded Mac; on line 1, so errors keep their lines
                f.write(f"app.setDefaultTimeout(20000); const PART = '{check.env.get('PART', '')}'; {check.text}")
            self.finish(self.spawn([SKYROOM, 'eval', *target, '--timeout', str(check.timeout), '-f', source], env, out), deadline, out)
            if run.poll() is not None:
                raise Failed(f'{app} exited with status {run.returncode}')
        except Failed:
            with open(os.path.join(dir, 'snapshot.txt'), 'w') as f:
                skyroom('screenshot', *target, '-o', os.path.join(dir, 'screen.png'))
                skyroom('eval', *target, 'app.snapshot({ all: true })', to=f)
            raise
        finally:
            silent = run.poll() is None and skyroom('quit', *target) is None
            self.end(run)
        if silent:
            raise Undecided('`skyroom quit` took too long')

    def end_all(self):
        with self.lock:
            self.stopping = True
            children = list(self.children)
        for p in children:
            self.end(p)

    def close(self):
        self.end_all()
        stopped = self.shared.stop()
        self.shared.forget_crashes()
        for system in glob.glob(os.path.join(self.tmp, '*', 'data', 'misfits', '*')):
            self.misfits.update(f'{os.path.basename(system)} {line}' for line in read(system).splitlines())
        if os.path.exists(self.shared.env['SKYROOMD_LOG']):
            shutil.copy(self.shared.env['SKYROOMD_LOG'], os.path.join(RESULTS, f"skyroomd-{self.runtime['version']}.log"))
        shutil.rmtree(self.tmp, ignore_errors=True)
        self.keeps_tmp.close()
        return stopped


def version(s):
    return tuple(int(x) for x in re.findall(r'\d+', str(s)))


def read(path):
    with contextlib.suppress(OSError), open(path, encoding='utf-8', errors='replace') as f:
        return f.read()
    return ''


def tail(path, n):
    return read(path).splitlines()[-n:]


@functools.cache
def online():
    return subprocess.run(['curl', '-sfm', '10', '-o', '/dev/null', 'https://example.com/']).returncode == 0


def affected(files, checks):
    """The checks that a change of these files can break."""
    chosen, named = {}, [p for c in checks for _, p in c.covers if not p.endswith('/')]
    for file in files:
        found = [c for c in checks if c.runs_for(file)]
        if file.count('/') > 1 and file.startswith('tests/') and not any(file in (os.path.relpath(c.path, ROOT), c.module) for c in found):
            using = [c for c in checks if c.mentions(file)]
            found += [c for c in using if not c.slow] or using
        if not found and not UNTESTED.match(file):
            print(f'the default checks, for no check covers {file}', file=sys.stderr)
            found = [c for c in checks if not c.slow]
        elif found and file.startswith('src/') and not any(map(file.startswith, named)) and os.path.dirname(file) in map(os.path.dirname, named):
            print(f'only checks of its whole folder cover {file}, and others there have their own', file=sys.stderr)
        if file.startswith('src/'):
            found += [c for c in checks if c.name in BASICS]
        found += [c for c in checks if c.name == READS_ALL]
        chosen.update((c.label, c) for c in found)
    return list(chosen.values())


def changed_files():
    git = lambda *a: subprocess.run(['git', *a], cwd=ROOT, capture_output=True, text=True, check=True).stdout.split('\0')
    base = git('merge-base', 'origin/main', 'HEAD')[0].strip()
    return sorted({f for f in git('diff', '-z', '--name-only', '--no-renames', base) + git('ls-files', '-z', '--others', '--exclude-standard') if f})


def beside_base(checks, args):
    """Runs the checks here and on origin/main at the same time, and says how often each of them failed."""
    if subprocess.run([os.path.join(ROOT, 'tools/base'), 'core', 'tests']).returncode:
        return 2
    options = ['-n', str(args.repeat if args.repeat > 1 else 5), '-j', str(args.jobs), '-r', args.runtime, *(['-k', args.test] if args.test else [])]
    whole = lambda label: re.sub(r'-\d+(?=$|-[\d.]+$)', '', label)   # the chunks of a class together, as each can have other tests there
    names = dict.fromkeys(whole(c.label) for c in checks)
    runs, counts = [], []
    try:
        for where, tree in ('here', ROOT), ('on origin/main', os.path.join(ROOT, 'build/base')):
            log = os.path.join(tree, 'build/beside-base.log')
            print(f'{options[1]} times {where}, see {os.path.relpath(log, ROOT)}', flush=True)
            with open(log, 'w') as f:
                command = [os.path.join(tree, 'tests/check.py'), *options, *names]
                runs.append((log, subprocess.Popen(command, stdout=f, stderr=f, start_new_session=True)))
        for log, run in runs:
            run.wait()
            failed, ran = collections.Counter(), collections.Counter()
            for label, bad, all_ in re.findall(r'(?m)^(\S+) +failed (\d+) of (\d+)$', read(log)):
                failed[whole(label)] += int(bad)
                ran[whole(label)] += int(all_)
            counts.append({name: f'{failed[name]} of {ran[name]}' for name in ran})
            if not ran:
                print(f'{os.path.relpath(log, ROOT)}: {"".join(tail(log, 1))}')
    finally:
        for _, run in runs:
            run.terminate()
            run.wait()
    here, base = counts
    for name in here:
        print(f"{name:28} failed {here[name]} here, {base.get(name, 'not run')} on origin/main")
    return runs[0][1].returncode


def keep(check):
    """Moves what a failed check left to where no later run writes; returns the folder."""
    failures = os.path.join(FAILURES, check.unit)
    os.makedirs(failures, exist_ok=True)
    kept = os.path.join(failures, time.strftime('%Y%m%d-%H%M%S') + f'{time.time() % 1:.3f}-'[1:] + check.label)
    os.rename(check.dir, kept)
    return kept


def forget_old_failures():
    """Before a run and not in it, which names the folders of its own."""
    for failures in glob.glob(os.path.join(FAILURES, '*')):
        for old in sorted(os.listdir(failures))[:-KEPT]:
            shutil.rmtree(os.path.join(failures, old), ignore_errors=True)


def record_flaky(check):
    with open(FLAKY, 'a', encoding='utf-8') as f:
        f.write(check.failure)


def explain(check, why):
    print(f'======== {check.label}: {why}\n         tests/checks/{check.name}{check.kind}, everything in {os.path.relpath(check.dir, ROOT)}/')
    for name, n in ('output.log', 40), ('app.log', 25), ('skyroomd.log', 15):
        lines = tail(os.path.join(check.dir, name), n)
        if lines:
            print(f'-------- {name}')
            print('\n'.join(l[:300] for l in lines))
    print('========', flush=True)


def main():
    ap = argparse.ArgumentParser(description='Runs the checks in tests/checks (docs/checks.md).')
    ap.add_argument('names', nargs='*', help='only these checks; a name that is none picks those that contain it')
    ap.add_argument('-r', '--runtime', default='', help='the iOS runtime: its version or build, or several with commas (default: the newest)')
    ap.add_argument('-j', '--jobs', type=int, default=JOBS, help=f'checks at a time (default: {JOBS}; at most {SLOTS} on this Mac, whoever runs them)')
    ap.add_argument('-n', '--repeat', type=int, default=1, metavar='N', help='run them N times, one round after another')
    ap.add_argument('-k', '--test', help='only the tests with this in their name, of the checks made of Python tests')
    ap.add_argument('-c', '--changed', action='store_true', help='only those that the changes since origin/main can break')
    ap.add_argument('-f', '--files', type=argparse.FileType(), metavar='LIST', help='only those that a change of the files in this list can break, one on each line (- for standard input)')
    ap.add_argument('-s', '--slow', action='store_true', help='the slow ones too, on the first of several runtimes')
    ap.add_argument('-b', '--base', action='store_true', help='count how often each fails here and on origin/main, which it builds (5 times, or --repeat)')
    ap.add_argument('--no-mac', action='store_true', help='none of those that start macOS apps')
    ap.add_argument('-l', '--list', action='store_true', help='list the checks')
    args = ap.parse_args()
    checks = [Check(os.path.join(CHECKS, f)) for f in sorted(os.listdir(CHECKS)) if os.path.splitext(f)[1] in ('.js', '.sh')]
    checks = [part for c in checks for part in c.split()]
    known = {name for c in checks for name in (c.name, c.label)}
    if args.changed or args.files:
        checks = affected(filter(None, args.files.read().splitlines()) if args.files else changed_files(), checks)
        if not checks:
            print('no check for what has changed', file=sys.stderr)
            return 0
    elif not (args.slow or args.names or args.test):
        checks = [c for c in checks if not c.slow]
    checks = [c for c in checks if not args.names or any(n in (c.name, c.label) if n in known else n in c.label for n in args.names)]
    left_out = [c.label for c in checks if c.has('macos')] if args.no_mac else []
    checks = [c for c in checks if c.label not in left_out]
    if args.test:
        python = [c for c in checks if c.tests]
        if checks and not python:
            print(f'TEST only works for checks made of Python tests, not for {", ".join(c.label for c in checks)}', file=sys.stderr)
            return 2
        checks = [c.variant(c.label, tests=[t for t in c.tests if args.test in t]) for c in python]
        checks = [c for c in checks if c.tests]
    if args.list:
        print('\n'.join(c.label for c in checks))
        return 0
    if not checks:
        print('no such check', file=sys.stderr)
        return 2
    for ended in signal.SIGTERM, signal.SIGHUP:
        signal.signal(ended, lambda number, _: sys.exit(128 + number))
    if args.base:
        return beside_base(checks, args)
    times = json.loads(read(TIMES) or '{}')
    checks.sort(key=lambda c: -times.get(c.label, c.timeout / 10))
    os.makedirs(RESULTS, exist_ok=True)
    forget_old_failures()
    runners = [Runner(runtime) for runtime in dict.fromkeys(args.runtime.split(','))]
    runners_of = lambda check: runners[:1] if check.has('any-runtime') or args.slow and check.slow else runners
    checks = [c.variant(c.label + (f"-{r.runtime['version']}" if len(runners_of(c)) > 1 else ''), runner=r) for c in checks for r in runners_of(c)]
    start, results = time.monotonic(), []
    rounds = [[c.variant(f'{c.label}.{n + 1}') for c in checks] for n in range(args.repeat)] if args.repeat > 1 else [checks]
    interrupted, unfinished = None, sum(map(len, rounds))
    runtimes = ' and '.join('{name} ({buildversion})'.format(**r.runtime) for r in runners)
    print(f"{len(checks)} checks{f', {args.repeat} times,' if args.repeat > 1 else ''} on {runtimes}, "
          f"{args.jobs} at a time, load {os.getloadavg()[0]:.1f}", flush=True)
    once = sum(args.slow and c.slow and not c.has('any-runtime') for c in checks)
    if once and len(runners) > 1:
        print(f"{once} of them are slow and run only on iOS {runners[0].runtime['version']}", flush=True)

    failed, flaky, undecided, lock = [], [], [], threading.Lock()

    def report(check, result, why, took):
        with lock:
            print(f"{result:4}  {check.label:28} {took:6.1f} s{'  ' + why if why else ''}", flush=True)
            if result in ('FAIL', UNDECIDED):
                explain(check, why)
            elif result == 'ok' and not args.test and not check.label.endswith('.again'):
                times[check.unit] = round(took, 1)

    def attempt(check):
        with check.runner.slot():
            ran = check.runner.run(check)
        if check.runner.stopping:
            raise Failed('interrupted')
        report(*ran)
        return ran[:3]

    def run(check):
        ran = attempt(check)
        if ran[1] == UNDECIDED:
            undecided.append(ran[0])
            if args.repeat == 1 and len(undecided) <= FEW:
                ran = attempt(check.again())
        results.append(ran)
        if ran[1] == 'FAIL':
            failed.append(ran[0])
            # at once, by the same worker
            if args.repeat == 1 and len(failed) <= FEW and attempt(ran[0].again())[1] in ('ok', 'skip'):
                flaky.append(ran)
                record_flaky(ran[0])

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
    except (KeyboardInterrupt, SystemExit) as e:
        interrupted = e
        print('interrupted, SkyRoom is stopping', flush=True)
    finally:
        stops = [r.close() for r in runners]
        with open(TIMES, 'w', encoding='utf-8') as f:
            json.dump(times, f, indent=1, sort_keys=True)

    unfinished -= len(results)
    if len(failed) > FEW:
        flaky = []
    results = [r for r in results if r not in flaky]
    failed = [(c, why) for c, result, why in results if result == 'FAIL']
    undecided = [(c, why) for c, result, why in results if result == UNDECIDED]
    left = [l for stopped, outlived in stops if stopped for l in outlived]
    unstopped = not all(stopped for stopped, _ in stops)
    print()
    for what, c, why in [('FLAKY', c, f'failed, then passed: {why}') for c, _, why in flaky] + [(UNDECIDED, *u) for u in undecided] + [('FAIL', *f) for f in failed]:
        print(f'{what}  {c.label}: {why}, see {os.path.relpath(c.dir, ROOT)}/')
    if unstopped:
        print(f'{UNDECIDED}  {NOT_STOPPED}')
    if left:
        print('FAIL  processes outlived SkyRoom:\n  ' + '\n  '.join(left))
    misfits = sorted({m for r in runners for m in r.misfits})
    if misfits:
        print('FAIL  methods that SkyRoom could not replace (src/sim/common/hook.h):\n  ' + '\n  '.join(misfits))
    if args.repeat > 1:
        for c in checks:
            ran = [r for other, r, _ in results if other.label.rpartition('.')[0] == c.label and r in ('ok', 'FAIL')]
            print(f"{c.label:28} failed {ran.count('FAIL')} of {len(ran)}")
            if 'ok' in ran:
                for other in [other for other, r, _ in results if r == 'FAIL' and other.label.rpartition('.')[0] == c.label]:
                    record_flaky(other)
    if failed and args.changed:
        also = f' RUNTIME={args.runtime}' if args.runtime else ''
        print(f'whether they fail without the change too: make check CHECK="{" ".join(dict.fromkeys(c.unit for c, _ in failed))}"{also} BASE=1')
    if left_out and (args.changed or args.files):
        print(f'left out, as they start macOS apps: make check CHECK="{" ".join(left_out)}"')
    count = lambda what: sum(r == what for _, r, _ in results)
    status, said = (1, 'FAILED') if failed or left or misfits else (3, UNDECIDED) if undecided or unstopped else (0, 'PASSED')
    if interrupted:
        status, said = interrupted.code if isinstance(interrupted, SystemExit) else 128 + signal.SIGINT, f'INTERRUPTED, {unfinished} unfinished'
    print(f"{said}: {count('ok')} ok, {count('FAIL')} failed, {len(flaky)} failed, then passed, "
          f"{count('skip')} skipped, {count(UNDECIDED)} undecided in {time.monotonic() - start:.0f} s (load {os.getloadavg()[0]:.1f})")
    return status


if __name__ == '__main__':
    sys.exit(main())
