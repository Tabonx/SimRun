#!/usr/bin/env python3
# check: any-runtime
# check: covers=tests/check.py,tools/base
# tests/check.py itself, in a checkout with checks of its own and a skyroom that does nothing.
import json, os, re, shutil, signal, subprocess, sys, time, unittest, unittest.mock

sys.path.insert(0, os.path.join(os.environ['ROOT'], 'tests'))
import check

ROOT = os.path.join(os.environ['TMP'], 'checkout')
MEET = 'touch $ROOT/{0}; until [[ -e $ROOT/{1} ]]; do sleep 0.05; done\n'
CHECKS = {
    'left': '# check: timeout=20 covers=src/pair\n' + MEET.format('left', 'right'),
    'right': '# check: timeout=20 covers=src/pair\n' + MEET.format('right', 'left'),
    'broken': '# check: covers=src/broken\necho the reason; exit 3\n',
    'flaky': """#!/usr/bin/env python3\n# check: covers=src/flaky
import os, subprocess, unittest
class A(unittest.TestCase):
    def test_it(self):
        '''what it tests'''
        ran = os.environ['ROOT'] + '/ran'
        if not os.path.exists(ran):
            open(ran, 'w').close()
            raise subprocess.TimeoutExpired('it', 1)
unittest.main()
""",
    'stuck': '# check: slow timeout=1 covers=src/stuck\nsleep 60\n',
    'skipped': '# check: slow covers=src/skipped\necho no such thing here; exit 77\n',
    'doc-links': '# check: any-runtime\n',
}


def write(path, text):
    path = os.path.join(ROOT, path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w') as f:
        f.write(text)
    return path


def git(*args):
    return subprocess.run(['git', *args], cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip()


class Runner(unittest.TestCase):
    def setUp(self):
        self.addCleanup(shutil.rmtree, ROOT)
        for name, script in CHECKS.items():
            write(f'tests/checks/{name}.sh', script)
            write(f'src/{name}', '')
        write('src/pair', '')
        write('.gitignore', '/build/\n')
        os.chmod(write('build/bin/skyroom', '#!/bin/sh\n'), 0o755)
        shutil.copy(os.path.join(os.environ['ROOT'], 'tests/check.py'), os.path.join(ROOT, 'tests'))
        git('init', '-q')
        self.commit()

    def commit(self):
        git('add', '.')
        base = git('commit-tree', git('write-tree'), '-m', 'base')
        git('update-ref', 'HEAD', base)
        git('update-ref', 'refs/remotes/origin/main', base)

    def command(self, *args, setup=''):
        # slots of its own, for this check already has one of the Mac's
        run = f'import check, sys; check.SLOTS_DIR = {ROOT + "/build/slots"!r}; {setup}\nsys.exit(check.main())'
        return dict(args=[sys.executable, '-B', '-c', run, *args], env=dict(os.environ, PYTHONPATH=os.path.join(ROOT, 'tests')), cwd=ROOT, text=True)

    def check(self, *args, setup='', stdin=None):
        done = subprocess.run(**self.command(*args, setup=setup), capture_output=True, timeout=60, input=stdin)
        return done.returncode, (done.stdout + done.stderr).replace('reach SkyRoom', 'reach it')   # or a failure here would be undecided

    def test_changed_paths_choose_the_checks(self):
        self.assertEqual(self.check('--changed', '-l'), (0, 'no check for what has changed\n'))
        write('src/stuck', 'changed')
        write('tests/checks/broken.sh', 'exit 0\n')
        write('docs/checks.md', '')
        self.assertEqual(self.check('--changed', '-l'), (0, 'doc-links\nstuck\nbroken\n'))
        write('unknown', '')
        status, output = self.check('--changed', '-l')
        self.assertIn('no check covers unknown', output)
        self.assertEqual(output.splitlines()[:-1], ['doc-links', 'stuck', 'broken', 'flaky', 'left', 'right'])

    def test_the_name_of_a_check_picks_only_that_one(self):
        write('tests/checks/mac-left.sh', '# check: parts=up,down\n')
        for names, picked in (['left'], ['left']), (['mac-left'], ['mac-left-up', 'mac-left-down']), (['mac-left-up', 'right'], ['mac-left-up', 'right']), (['lef'], ['left', 'mac-left-up', 'mac-left-down']):
            self.assertEqual(self.check('-l', *names), (0, '\n'.join(picked) + '\n'))
        # also when that one isn't among those that a change can break
        self.assertEqual(self.check('--changed', '-l', 'left')[1].strip(), '')

    def test_a_list_of_files_chooses_the_checks_without_git(self):
        shutil.rmtree(os.path.join(ROOT, '.git'))
        self.assertEqual(self.check('--files', '-', '-l', stdin='src/stuck\ntests/checks/broken.sh\n'), (0, 'stuck\ndoc-links\nbroken\n'))
        self.assertEqual(self.check('--files', write('changed', '\n'), '-l'), (0, 'no check for what has changed\n'))
        self.assertIn('No such file', self.check('--files', 'missing', '-l')[1])

    def test_results(self):
        status, output = self.check('--slow', '-j', '2')
        self.assertEqual(status, 1, output)
        self.assertRegex(output, r'the reason')
        self.assertRegex(output, r'(?m)^FAIL  broken: exit status 3')
        self.assertRegex(output, r'(?m)^FAIL  stuck: timed out')
        self.assertRegex(output, r'(?m)^FLAKY  flaky: failed, then passed')
        self.assertRegex(output, r'(?m)^skip +skipped .*no such thing here')
        self.assertIn('FAILED: 3 ok, 2 failed, 1 failed, then passed, 1 skipped, 0 undecided', output)
        self.assertRegex(self.flaky(), r'\A[-\d]+ [:\d]+  load [.\d]+  flaky: exit status 1: ERROR: test_it .*; subprocess\.TimeoutExpired: Command .* timed out after 1 seconds\n\Z')

    def test_only_the_time_ends_a_check(self):
        write('tests/checks/left.sh', 'sleep 0.3; echo ran to its end\n')
        write('tests/checks/stuck.sh', '# check: timeout=1\necho $$ > $ROOT/stuck; sleep 60\n')
        early = """
wait = check.subprocess.Popen.wait
def early(run, timeout=None):   # as Python 3.15 does when the process is about to be gone
    if timeout and run.args[0] == '/bin/zsh' and not hasattr(run, 'early'):
        run.early = True
        raise check.subprocess.TimeoutExpired(run.args, timeout)
    return wait(run, timeout)
check.subprocess.Popen.wait = early
"""
        status, output = self.check('-j', '2', 'left', 'stuck', setup=early)
        self.assertEqual(status, 1, output)
        self.assertRegex(output, r'(?m)^ok    left ')
        self.assertRegex(output, r'(?m)^FAIL  stuck +1\.\d s  timed out')
        with open(os.path.join(ROOT, 'stuck')) as f:
            self.assertRaises(ProcessLookupError, os.kill, int(f.read()), 0)

    def test_a_check_without_an_answer_is_undecided(self):
        silent = 'echo "cannot reach SkyRoom at /tmp/s.sock"; exit 1\n'
        write('tests/checks/left.sh', silent)
        write('tests/checks/right.sh', '[[ -e $ROOT/asked ]] && exit 0; touch $ROOT/asked\n' + silent)
        status, output = self.check('left', 'right', 'doc-links')
        self.assertEqual(status, 3, output)
        self.assertRegex(output, r'(?m)^UNDECIDED  left.again: exit status 1, see build/failed-checks/')
        self.assertRegex(output, r'(?m)^UNDECIDED: 2 ok, 0 failed, 0 failed, then passed, 0 skipped, 1 undecided')
        status, output = self.check('left', 'broken')
        self.assertEqual(status, 1, output)
        self.assertRegex(output, r'(?m)^FAILED: 0 ok, 1 failed, .* 1 undecided')
        # one that had failed before the server was silent
        write('tests/checks/right.sh', '[[ -e $ROOT/failed ]] || { touch $ROOT/failed; exit 1; }\n' + silent)
        self.assertEqual(self.check('right')[0], 1)

    def test_a_failure_beside_one_without_an_answer_counts(self):
        write('tests/checks/left.sh', """#!/usr/bin/env python3
import os, unittest
class A(unittest.TestCase):
    def test_broken(self):
        self.assertTrue(os.path.exists('asked'))
    def test_silent(self):
        if not os.path.exists('asked'):
            open('asked', 'w').close()
            self.fail('cannot reach SkyRoom at /tmp/s.sock')
unittest.main()
""")
        status, output = self.check('left')
        self.assertEqual(status, 0, output)
        self.assertRegex(output, r'(?m)^FLAKY  left: ')

    def test_the_same_in_a_script_that_goes_on(self):
        silent = 'echo "FAIL this"; echo "cannot reach SkyRoom at /tmp/s.sock"\n'
        for more, status in ('exit 1', 3), (silent + 'exit 1', 3), ('echo "FAIL that"; exit 1', 1), ('echo "cannot reach SkyRoom"; echo "FAIL that"; exit 1', 1), ('# check: timeout=1\nsleep 5', 1):
            write('tests/checks/left.sh', silent + more + '\n')
            ran, output = self.check('left')
            self.assertEqual(ran, status, output)

    def test_what_outlives_a_server_counts_whatever_the_check_said(self):
        write('tests/checks/left.sh', '# check: own-server\necho "cannot reach SkyRoom at /tmp/s.sock"\n')
        status, output = self.check('left', setup="stop = check.Server.stop; check.Server.stop = lambda self: (True, ['1 it'] if 'left' in self.env['SKYROOMD_LOG'] else [])")
        self.assertEqual(status, 1, output)
        self.assertRegex(output, r'(?m)^FAIL  left: processes outlived SkyRoom: 1 it')

    def test_a_check_without_an_answer_may_still_fail_and_then_pass(self):
        write('tests/checks/left.sh', """echo >> $ROOT/runs
case $(wc -l < $ROOT/runs) in
  *1) echo "cannot reach SkyRoom at /tmp/s.sock"; exit 1;;
  *2) exit 1;;
esac
""")
        status, output = self.check('left')
        self.assertEqual(status, 0, output)
        self.assertRegex(output, r'(?m)^FLAKY  left.again: ')

    def test_a_script_without_an_answer_is_undecided(self):
        write('tests/checks/script.js', '// check: app=App timeout=5\n')
        for hangs, status, why in ('quit', 3, 'UNDECIDED  script.again: `skyroom quit` took too long'), ('eval', 1, 'FAIL  script: App never took a script'):
            write('build/bin/skyroom', f'#!/bin/sh\n[ "$1" = {hangs} ] && exec sleep 60\n[ "$1" = run ] && exec sleep 20\nexit 0\n')
            ran, output = self.check('script', setup='check.ANSWER_TIME = 1')
            self.assertEqual(ran, status, output)
            self.assertIn(why, output)

    def test_a_server_that_does_not_stop_leaves_the_results(self):
        write('build/bin/skyroom', '#!/bin/sh\nexec sleep 60\n')
        write('tests/checks/left.sh', '# check: own-server\n')
        write('tests/checks/right.sh', '# check: own-server\nexit 1\n')
        status, output = self.check('left', 'doc-links', setup='check.ANSWER_TIME = 0.5')
        self.assertEqual(status, 3, output)
        self.assertRegex(output, r'(?m)^ok +doc-links')
        self.assertRegex(output, r'(?m)^UNDECIDED  left.again: `skyroom stop` took too long')
        self.assertRegex(output, r'(?m)^UNDECIDED  `skyroom stop` took too long$')
        self.assertRegex(output, r'(?m)^UNDECIDED: 1 ok, 0 failed, .* 1 undecided')
        self.assertEqual(self.check('right', setup='check.ANSWER_TIME = 0.5')[0], 1)

    def test_runs_once_what_needs_no_runtime(self):
        runtimes = "check.Runner.pick_runtime = lambda self, version: dict(version=version, name=version, buildversion='', runtimeRoot='')"
        write('tests/two/test_two.py', 'import unittest\n' + ''.join(f'class {name}(unittest.TestCase):\n    def test(self): pass\n' for name in 'AB'))
        script = '# check: parts=classes any-runtime={}\nexec python3 -m unittest discover -s $ROOT/tests/two "$@"\n'
        write('tests/checks/two.sh', script.format('A'))
        status, output = self.check('-j', '4', '-r', '1.0,2.0', 'left', 'right', 'doc-links', 'two', setup=runtimes)
        self.assertEqual(status, 0, output)
        self.assertEqual(sorted(re.findall(r'(?m)^ok +(\S+)', output)),
                         ['doc-links', 'left-1.0', 'left-2.0', 'right-1.0', 'right-2.0', 'two-A', 'two-B-1.0', 'two-B-2.0'])
        for slow, ran, told in ((), ['skipped-1.0', 'skipped-2.0'], []), (['--slow'], ['skipped'], ['1 of them are slow and run only on iOS 1.0']):
            output = self.check('-r', '1.0,2.0', 'skipped', *slow, setup=runtimes)[1]
            self.assertEqual(sorted(re.findall(r'(?m)^skip +(\S+)', output)), ran)
            self.assertEqual(re.findall('.*are slow.*', output), told)
        write('tests/checks/two.sh', script.format('C'))
        self.assertIn('there is no part C', self.check('-l')[1])

    def test_runs_every_test_of_a_class(self):
        lines = "    def test_lines(self):\n        self.assertIn('two', \"\"\"one\ntwo\nclass B:\n    def test_no_method(self): pass\n\"\"\")\n"
        write('tests/two/test_two.py', 'import unittest\nclass A(unittest.TestCase):\n' + lines + '    def test_after(self): self.fail()\n')
        write('tests/checks/two.sh', '# check: parts=classes\nexec python3 -m unittest discover -s $ROOT/tests/two "$@"\n')
        self.assertEqual(self.check('-l', 'two'), (0, 'two-A\n'))
        status, output = self.check('two')
        self.assertEqual(status, 1, output)
        self.assertRegex(output, r'(?s)FAIL: test_after .*Ran 2 tests')

    def test_finds_what_outlives_skyroom_while_ps_is_slow(self):
        os.chmod(write('build/slow/ps', '#!/bin/sh\nsleep 30\n'), 0o755)
        with unittest.mock.patch.dict(os.environ, PATH=os.path.join(ROOT, 'build/slow') + ':' + os.environ['PATH']):
            server = check.Server(os.path.join(ROOT, 'server'), os.environ)
            with subprocess.Popen([sys.executable, '-c', 'print(flush=True); input()'], env=server.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as left:
                left.stdout.readline()
                self.assertRegex(server.processes()[left.pid], r'ython -c print')
                left.communicate(b'\n')
            self.assertEqual(server.processes(), {})

    def test_later_runs_leave_what_a_failure_left(self):
        for n in range(30):
            write(f'build/failed-checks/flaky/20000101-0000{n}-flaky/output.log', 'old')
        output = self.check('flaky')[1]
        [left] = re.findall(r'(?m)^FLAKY  flaky: .*, see (build/failed-checks/flaky/.*)/$', output)
        write('tests/checks/flaky.sh', 'echo another reason; exit 1\n')
        self.assertIn('another reason', self.check('flaky')[1])
        with open(os.path.join(ROOT, left, 'output.log')) as f:
            self.assertIn("TimeoutExpired: Command 'it'", f.read())
        self.assertEqual(len([d for d in os.listdir(os.path.join(ROOT, 'build/failed-checks/flaky')) if d.startswith('20000101')]), 19)

    def test_a_run_leaves_every_folder_it_names(self):
        named = re.findall(r'everything in (build/failed-checks/broken/.*)/', self.check('--repeat', '25', 'broken')[1])
        self.assertEqual(len(named), 25)
        self.assertEqual([d for d in named if not os.path.exists(os.path.join(ROOT, d, 'output.log'))], [])

    def wait_for(self, path, run):
        while not os.path.exists(path):
            self.assertIsNone(run.poll())
            time.sleep(0.05)

    def test_a_folder_is_taken_again_unless_something_runs_in_it(self):
        check.FOLDERS = os.path.join(os.environ['TMP'], 'run-')
        (first, lock), (second, other) = check.take_folder(), check.take_folder()
        self.assertEqual((first[-5:], second[-5:]), ('run-1', 'run-2'))
        lock.close()   # as a run does that is killed
        with check.socket.socket(check.socket.AF_UNIX) as server:
            os.mkdir(first + '/shared')
            server.bind(first + '/shared/s.sock')
            server.listen()
            third, _ = check.take_folder()
            self.assertEqual(third[-5:], 'run-3')
        again, lock = check.take_folder()
        self.assertEqual((again, os.listdir(again)), (first, []))
        other.close()

    def test_the_longest_checks_start_first(self):
        names = ['left', 'doc-links', 'mac', 'other', 'right', 'last']
        for name in names:
            write(f'tests/checks/{name}.sh', f"# check: {'' if name == 'doc-links' else 'macos'}\n")
        write('build/check-times.json', json.dumps({name: 9 - n for n, name in enumerate(names)}))
        status, output = self.check('-j', '1', *names)
        self.assertEqual(status, 0, output)
        self.assertEqual(re.findall(r'(?m)^ok +(\S+)', output), names)
        self.assertEqual(self.check('-l', '--no-mac', *names), (0, 'doc-links\n'))

    def test_a_check_says_that_it_starts_a_macos_app(self):
        for option, script in ('', 'left'), ('own-server', 'right'):
            script_text = f'# check: {option}\nmkdir -p $SKYROOM_DATA/Containers/Data/Mac/Profiles/com.example.app/$PROFILE\n'
            write(f'tests/checks/{script}.sh', script_text)
            status, output = self.check(script)
            self.assertEqual(status, 1, output)
            self.assertRegex(output, rf'(?m)^FAIL  {script}: it starts a macOS app and has no option macos')
            write(f'tests/checks/{script}.sh', script_text.replace('check:', 'check: macos'))
            self.assertEqual(self.check(script)[0], 0)

    def test_a_run_for_a_change_names_the_macos_checks_it_left_out(self):
        write('tests/checks/mac.sh', '# check: macos covers=src/skipped,src/broken\n')
        write('tests/checks/parted.sh', '# check: parts=a,b macos=b covers=src/skipped\n')
        write('tests/checks/mac-other.sh', '# check: macos covers=src/left\n')
        self.commit()
        write('src/skipped', 'changed')
        said = '\nleft out, as they start macOS apps: make check CHECK="mac parted-b"\nPASSED: '
        self.assertIn(said, self.check('--changed', '--no-mac')[1])
        self.assertIn(said, self.check('--files', '-', '--no-mac', stdin='src/skipped\n')[1])
        for args in ('--changed',), ('--no-mac', 'mac', 'left', 'right'), ('--changed', '--no-mac', 'parted-a'):
            self.assertNotIn('left out', self.check(*args)[1])
        self.assertIn('CHECK="mac"\nFAILED: ', self.check('--files', '-', '--no-mac', stdin='src/broken\n')[1])

    def test_an_interrupted_run_tells_what_it_has(self):
        for ends in signal.SIGINT, signal.SIGTERM:
            write('build/check-times.json', '{"broken": 3, "right": 2, "doc-links": 1}')
            write('tests/checks/right.sh', f'touch $ROOT/started-{ends}; exec sleep 60\n')
            heard = 'check.signal.signal(check.signal.SIGINT, check.signal.default_int_handler)'   # a job of a shell ignores it
            with subprocess.Popen(**self.command('-j', '1', 'broken', 'right', 'doc-links', setup=heard), stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as run:
                self.wait_for(f'{ROOT}/started-{ends}', run)
                run.send_signal(ends)
                output = run.communicate(timeout=30)[0]
            self.assertEqual(run.returncode, 128 + ends, output)
            self.assertRegex(output, r'(?m)^FAIL  broken: exit status 3, see ')
            self.assertRegex(output, r'(?m)^INTERRUPTED, 2 unfinished: 0 ok, 1 failed, ')
            self.assertNotIn('Traceback', output)

    def flaky(self):
        with open(os.path.join(ROOT, 'build/flaky-checks.log')) as f:
            return f.read()

    def test_repeat_counts_the_failures(self):
        status, output = self.check('--repeat', '3', '-j', '1', 'flaky')
        self.assertEqual(status, 1, output)
        self.assertRegex(output, r'(?m)^flaky +failed 1 of 3$')
        self.assertRegex(self.flaky(), r'\A.*  flaky\.1: exit status 1: ERROR: test_it .*; subprocess\.TimeoutExpired: Command .* timed out after 1 seconds\n\Z')
        self.check('--repeat', '2', 'broken')
        self.assertNotIn('broken', self.flaky())

    def test_counts_the_failures_on_the_base_too(self):
        with open(os.path.join(ROOT, 'tests/check.py')) as f:
            write('tests/check.py', f.read().replace("'/tmp/skyroom-check-slots'", repr(ROOT + '/build/slots')))
        with open(os.path.join(os.environ['ROOT'], 'tools/base')) as f:
            write('tools/base', f.read())
        for script in 'tests/check.py', 'tools/base':
            os.chmod(os.path.join(ROOT, script), 0o755)
        write('Makefile', 'core tests:\n\tmkdir -p build/bin && cp ../bin/skyroom build/bin\n')
        write('tests/checks/two.sh', '# check: parts=classes\nexec python3 -m unittest discover -s $ROOT/tests/two "$@"\n')
        tests = ''.join(f'    def test_{n}(self): self.assertNotEqual({n}, 8)\n' for n in range(1, 10))
        write('tests/two/test_two.py', 'import unittest\nclass A(unittest.TestCase):\n' + tests)
        self.commit()
        write('tests/checks/doc-links.sh', 'exit 1\n')
        write('tests/checks/new.sh', 'exit 0\n')
        write('src/broken', 'changed')
        said = self.check('--changed')[1]
        self.assertRegex(said, r'(?m)^whether .*: make check CHECK="(broken doc-links|doc-links broken)" BASE=1\nFAILED: ')
        write('tests/two/test_two.py', 'import unittest\nclass A(unittest.TestCase):\n    def test_new(self): pass\n' + tests)   # moves test_8 on
        status, output = self.check('--base', '--repeat', '2', 'broken', 'doc-links', 'new', 'skipped', 'two-A-2')
        self.assertEqual(status, 1, output)
        self.assertEqual(sorted(re.findall(r'(?m)^(\S+) +failed (.*)$', output)),
                         [('broken', '2 of 2 here, 2 of 2 on origin/main'), ('doc-links', '2 of 2 here, 0 of 2 on origin/main'),
                          ('new', '0 of 2 here, not run on origin/main'), ('skipped', '0 of 0 here, 0 of 0 on origin/main'),
                          ('two-A', '2 of 4 here, 2 of 4 on origin/main')])


unittest.main()
