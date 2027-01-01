#!/usr/bin/env python3
# check: any-runtime
# check: covers=tests/check.py
# tests/check.py itself, in a checkout with checks of its own and a skyroom that does nothing.
import os, re, shutil, subprocess, sys, unittest, unittest.mock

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
        git('add', '.')
        base = git('commit-tree', git('write-tree'), '-m', 'base')
        git('update-ref', 'HEAD', base)
        git('update-ref', 'refs/remotes/origin/main', base)

    def check(self, *args, runtimes='', stdin=None):
        # slots of its own, for this check already has one of the Mac's
        run = f'import check, sys; check.SLOTS_DIR = {ROOT + "/build/slots"!r}; {runtimes}\nsys.exit(check.main())'
        done = subprocess.run([sys.executable, '-B', '-c', run, *args], env=dict(os.environ, PYTHONPATH=os.path.join(ROOT, 'tests')),
                              cwd=ROOT, capture_output=True, text=True, timeout=60, input=stdin)
        return done.returncode, done.stdout + done.stderr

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
        self.assertIn('FAILED: 3 ok, 2 failed, 1 failed, then passed, 1 skipped', output)
        self.assertRegex(self.flaky(), r'\A[-\d]+ [:\d]+  load [.\d]+  flaky: exit status 1: ERROR: test_it .*; subprocess\.TimeoutExpired: Command .* timed out after 1 seconds\n\Z')

    def test_runs_once_what_needs_no_runtime(self):
        runtimes = "check.Runner.pick_runtime = lambda self, version: dict(version=version, name=version, buildversion='', runtimeRoot='')"
        write('tests/two/test_two.py', 'import unittest\n' + ''.join(f'class {name}(unittest.TestCase):\n    def test(self): pass\n' for name in 'AB'))
        script = '# check: parts=classes any-runtime={}\nexec python3 -m unittest discover -s $ROOT/tests/two "$@"\n'
        write('tests/checks/two.sh', script.format('A'))
        status, output = self.check('-r', '1.0,2.0', 'left', 'right', 'doc-links', 'two', runtimes=runtimes)
        self.assertEqual(status, 0, output)
        self.assertEqual(sorted(re.findall(r'(?m)^ok +(\S+)', output)),
                         ['doc-links', 'left-1.0', 'left-2.0', 'right-1.0', 'right-2.0', 'two-A', 'two-B-1.0', 'two-B-2.0'])
        write('tests/checks/two.sh', script.format('C'))
        self.assertIn('there is no part C', self.check('-l')[1])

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


unittest.main()
