#!/usr/bin/env python3
"""CPU-only wall-deadline checks. Does not suspend or use FPGA tools."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import signal
import shutil
import subprocess
import sys
import time
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
spec = importlib.util.spec_from_file_location('wallcap', HERE/'build_wallcap.py')
W = importlib.util.module_from_spec(spec)
spec.loader.exec_module(W)
NSEC = 1000000000


class DeadlineChecks(unittest.TestCase):
    def test_normal_and_late_boundaries(self):
        deadline, env = W.make_deadline(10, {}, (NSEC, 100*NSEC), 'boot')
        self.assertEqual(deadline, (11*NSEC, 110*NSEC))
        self.assertFalse(W.expired(deadline, (11*NSEC-1, 110*NSEC-1)))
        self.assertTrue(W.expired(deadline, (11*NSEC, 110*NSEC-1)))
        self.assertEqual(env[W.BOOT_ID], 'boot')

    def test_suspend_advance_without_monotonic_progress(self):
        deadline, _ = W.make_deadline(10, {}, (NSEC, 100*NSEC), 'boot')
        # Inject a suspended interval. No actual OS clock or power is changed.
        self.assertTrue(W.expired(deadline, (12*NSEC, 111*NSEC)))

    def test_backward_utc_cannot_extend_boottime(self):
        deadline, _ = W.make_deadline(10, {}, (NSEC, 100*NSEC), 'boot')
        self.assertTrue(W.expired(deadline, (12*NSEC, NSEC)))

    def test_original_utc_deadline_and_forward_adjustment(self):
        deadline, _ = W.make_deadline(10, {W.UTC_DEADLINE: str(103*NSEC)}, (NSEC, 100*NSEC), 'boot')
        self.assertEqual(deadline, (11*NSEC, 103*NSEC))
        self.assertTrue(W.expired(deadline, (2*NSEC, 103*NSEC)))

    def test_nested_remaining_deadline_never_restarts(self):
        first, env = W.make_deadline(10, {}, (NSEC, 100*NSEC), 'boot')
        second, _ = W.make_deadline(10, env, (6*NSEC, 105*NSEC), 'boot')
        self.assertEqual(first, second)
        shorter, _ = W.make_deadline(1, env, (6*NSEC, 105*NSEC), 'boot')
        self.assertEqual(shorter, (7*NSEC, 106*NSEC))

    def test_invalid_or_cross_boot_deadlines_fail_closed(self):
        for env in ({W.BOOT_ID:'boot'}, {W.BOOT_DEADLINE:'123'},
                    {W.BOOT_DEADLINE:'0', W.BOOT_ID:'boot'},
                    {W.BOOT_DEADLINE:'123', W.BOOT_ID:'other'},
                    {W.UTC_DEADLINE:'bad'}):
            with self.assertRaises(ValueError):
                W.make_deadline(10, env, (NSEC, 100*NSEC), 'boot')
        for seconds in (10801, -1):
            with self.assertRaises(ValueError):
                W.make_deadline(seconds, {}, (NSEC, 100*NSEC), 'boot')

    def test_unlimited_mode_accepts_a_shorter_nested_deadline(self):
        deadline, env = W.make_deadline(0, {}, (NSEC, 100*NSEC), 'boot')
        self.assertIsNone(deadline)
        self.assertFalse(W.expired(deadline, (100*NSEC, 200*NSEC)))
        nested, nested_env = W.make_deadline(0, env, (2*NSEC, 101*NSEC), 'boot')
        self.assertIsNone(nested)
        self.assertEqual(env, nested_env)
        shortened, _ = W.make_deadline(5, env, (2*NSEC, 101*NSEC), 'boot')
        self.assertEqual(shortened, (7*NSEC, 106*NSEC))

    def test_unlimited_mode_preserves_inherited_deadlines(self):
        first, env = W.make_deadline(10, {}, (NSEC, 100*NSEC), 'boot')
        inherited, _ = W.make_deadline(0, env, (2*NSEC, 101*NSEC), 'boot')
        self.assertEqual(first, inherited)
        utc_only, _ = W.make_deadline(0, {W.UTC_DEADLINE: str(103*NSEC)},
                                      (2*NSEC, 101*NSEC), 'boot')
        self.assertEqual(utc_only, (4*NSEC, 103*NSEC))

    def test_late_exit_zero_loses_completion_race(self):
        ticks = iter([(1,1), (12,12)])
        class Process:
            def poll(self): return 0
        self.assertEqual(W.monitor(Process(), (10,10), lambda: None, clock=lambda: next(ticks)), (124,'deadline'))

    def test_fake_pause_returns_timeout_before_accepting_child(self):
        now = [1,1]
        class Process:
            def poll(self): return None
        def pause(): now[:] = [12,12]
        self.assertEqual(W.monitor(Process(), (10,10), pause, clock=lambda: tuple(now)), (124,'deadline'))

    def test_child_status_and_cancel_are_preserved(self):
        class Process:
            def poll(self): return -15
        self.assertEqual(W.monitor(Process(), (10,10), lambda: None, clock=lambda:(1,1)), (143,'exit'))
        self.assertEqual(W.monitor(Process(), (10,10), lambda: None, clock=lambda:(1,1), cancelled=lambda:2), (130,'signal'))
        self.assertEqual(W.monitor(Process(), None, lambda: None, cancelled=lambda: 2), (130, 'signal'))

    def test_timerfd_uses_real_absolute_boottime(self):
        now = time.clock_gettime_ns(time.CLOCK_BOOTTIME)
        fd = W.open_boottime_timer(now+20_000_000)
        try:
            ready, _, _ = W.select.select([fd], [], [], 1)
            self.assertEqual(ready, [fd])
            self.assertGreaterEqual(time.clock_gettime_ns(time.CLOCK_BOOTTIME), now+20_000_000)
        finally:
            os.close(fd)

    def test_deadline_during_setup_prevents_command_launch(self):
        fd=os.open('/dev/null',os.O_RDONLY)
        with mock.patch.dict(os.environ,{},clear=True), \
             mock.patch.object(sys,'argv',['wallcap','--seconds','1','--unit','groadgpu-build-'+str(os.getpid())+'.scope','--','true']), \
             mock.patch.object(W,'read_clocks',side_effect=[(0,0),(0,0),(2*NSEC,2*NSEC)]), \
             mock.patch.object(W,'open_boottime_timer',return_value=fd), \
             mock.patch.object(W,'require_unused_scope'), \
             mock.patch.object(W.subprocess,'Popen')as spawn:
            self.assertEqual(W.main(),124)
            spawn.assert_not_called()

    def test_existing_scope_or_unavailable_bus_prevents_launch(self):
        for state in('loaded',''):
            reply=subprocess.CompletedProcess([],1,state,'bus or collision')
            with mock.patch.object(W.subprocess,'run',return_value=reply):
                with self.assertRaises(RuntimeError):W.require_unused_scope('groadgpu-build-123.scope')
        reply=subprocess.CompletedProcess([],0,'not-found','')
        with mock.patch.object(W.subprocess,'run',return_value=reply):
            W.require_unused_scope('groadgpu-build-123.scope')

    def test_cleanup_bus_failure_is_reported(self):
        failed=subprocess.CompletedProcess([],1,'','bus unavailable')
        with mock.patch.object(W.subprocess,'run',return_value=failed):
            with self.assertRaises(RuntimeError):W.kill_scope('groadgpu-build-123.scope')
        absent=subprocess.CompletedProcess([],4,'not-found','')
        with mock.patch.object(W.subprocess,'run',side_effect=[failed,absent]):
            W.kill_scope('groadgpu-build-123.scope')


class IntegrationChecks(unittest.TestCase):
    output = None

    @classmethod
    def setUpClass(cls):
        if cls.output is None:
            raise unittest.SkipTest('Run with --integration and an exclusive output directory')
    def run_wrapper(self, label, directory, command, seconds=2):
        out = self.output/label
        out.mkdir()
        env = dict(os.environ, GROAD_BUILD_TIMEOUT_SECONDS=str(seconds))
        for key in (W.BOOT_ID,W.BOOT_DEADLINE,W.UTC_DEADLINE,W.SCOPE_UNIT,'GROAD_BUILD_LIMITED'):
            env.pop(key,None)
        started = time.clock_gettime_ns(time.CLOCK_BOOTTIME)
        result = subprocess.run(['bash',str(HERE/'limit_build_resources.sh'),*command],
                                cwd=ROOT/directory, env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=15)
        (out/'stdout.log').write_text(result.stdout)
        (out/'stderr.log').write_text(result.stderr)
        (out/'status.json').write_text(json.dumps(dict(returncode=result.returncode,
             elapsed_boottime_seconds=(time.clock_gettime_ns(time.CLOCK_BOOTTIME)-started)/NSEC))+'\n')
        return result

    def assert_stopped(self, pid):
        for _ in range(50):
            stat = Path('/proc')/str(pid)/'stat'
            if not stat.exists() or stat.read_text().split()[2]=='Z': return
            time.sleep(.02)
        self.fail('Child still running: '+str(pid))

    def test_success_from_both_directories(self):
        code = """
import os
from pathlib import Path

membership = Path('/proc/self/cgroup').read_text().splitlines()
scope = next(line[3:] for line in membership if line.startswith('0::'))
group = Path('/sys/fs/cgroup') / scope.lstrip('/')
assert os.getxattr(group, 'user.oomd_omit') == b'1'
print('OK', os.environ['GROAD_BUILD_SCOPE_UNIT'], os.environ['GROAD_BUILD_DEADLINE_BOOTTIME_NS'])
"""
        for index, directory in enumerate(('.', 'upscaler')):
            result = self.run_wrapper('success-'+str(index), directory, [sys.executable, '-B', '-c', code])
            self.assertEqual(result.returncode,0,result.stderr)
            self.assertIn('OK groadgpu-build-',result.stdout)
            self.assertIn('max 24 GiB',result.stdout)

    def test_unlimited_scope_preserves_resource_limits(self):
        code = """
import os
from pathlib import Path
import subprocess

assert os.environ['GROAD_BUILD_DEADLINE_BOOTTIME_NS'] == 'none'
assert os.environ['GROAD_BUILD_DEADLINE_UTC_NS'] == 'none'
scope = os.environ['GROAD_BUILD_SCOPE_UNIT']
runtime = subprocess.check_output(
    ['systemctl', '--user', 'show', scope, '-p', 'RuntimeMaxUSec', '--value'], text=True)
assert runtime.strip() == 'infinity', runtime
membership = Path('/proc/self/cgroup').read_text().splitlines()
cgroup = next(line[3:] for line in membership if line.startswith('0::'))
group = Path('/sys/fs/cgroup') / cgroup.lstrip('/')
assert (group / 'memory.max').read_text().strip() == str(24 * 1024**3)
assert (group / 'memory.swap.max').read_text().strip() == str(1024**3)
assert os.getxattr(group, 'user.oomd_omit') == b'1'
"""
        for index, directory in enumerate(('.', 'upscaler')):
            result = self.run_wrapper('unlimited-'+str(index), directory,
                                      [sys.executable, '-B', '-c', code], seconds=0)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('CPU 75%', result.stdout)

    def test_timeout_kills_detached_grandchild_from_both_directories(self):
        for index, directory in enumerate(('.', 'upscaler')):
            marker = self.output/('pids-'+str(index)+'.json')
            code = ('import os,signal,time,json;from pathlib import Path;'
                    'signal.signal(signal.SIGTERM,signal.SIG_IGN);'
                    'child=os.fork();'
                    'os.setsid() if child==0 else None;'
                    'Path('+repr(str(marker))+').write_text(json.dumps([os.getppid(),os.getpid()])) if child==0 else None;'
                    'time.sleep(60)')
            result=self.run_wrapper('timeout-'+str(index),directory,[sys.executable,'-B','-c',code],seconds=1)
            self.assertEqual(result.returncode,124,result.stderr)
            self.assertTrue(marker.exists())
            for pid in json.loads(marker.read_text()):self.assert_stopped(pid)

    def test_nested_wrappers_share_scope_and_deadline(self):
        marker=self.output/'nested.json'
        nested=HERE/'limit_build_resources.sh'
        code=('import json,os,subprocess,sys;from pathlib import Path;'
              'outer=[os.environ["GROAD_BUILD_SCOPE_UNIT"],os.environ["GROAD_BUILD_DEADLINE_BOOTTIME_NS"]];'
              'inner=subprocess.check_output(["bash",'+repr(str(nested))+',sys.executable,"-B","-c",'
              '"import os,json;print(json.dumps([os.environ[\\\"GROAD_BUILD_SCOPE_UNIT\\\"],os.environ[\\\"GROAD_BUILD_DEADLINE_BOOTTIME_NS\\\"]]))"],text=True);'
              'Path('+repr(str(marker))+').write_text(json.dumps([outer,json.loads(inner.splitlines()[-1])]))')
        for seconds in (4, 0):
            result = self.run_wrapper(f'nested-{seconds}', '.',
                                      [sys.executable, '-B', '-c', code], seconds=seconds)
            self.assertEqual(result.returncode, 0, result.stderr)
            outer, inner = json.loads(marker.read_text())
            self.assertEqual(outer, inner)


    def test_original_expired_session_does_not_start_command(self):
        marker=self.output/'must-not-run'
        env=dict(os.environ,GROAD_BUILD_TIMEOUT_SECONDS='2',GROAD_BUILD_DEADLINE_UTC_NS='1')
        for key in(W.BOOT_ID,W.BOOT_DEADLINE,W.SCOPE_UNIT,'GROAD_BUILD_LIMITED'):
            env.pop(key,None)
        result=subprocess.run(['bash',str(HERE/'limit_build_resources.sh'),
            sys.executable,'-B','-c','from pathlib import Path;Path('+repr(str(marker))+').touch()'],
            env=env,capture_output=True,text=True,timeout=10)
        self.assertEqual(result.returncode,124,result.stderr)
        self.assertFalse(marker.exists())

    def test_normal_exit_cleans_detached_descendant(self):
        marker=self.output/'normal-detached.pid'
        code=('import os,time;from pathlib import Path;child=os.fork();'
              'os.setsid() if child==0 else None;'
              'Path('+repr(str(marker))+').write_text(str(os.getpid())) if child==0 else None;'
              'time.sleep(60) if child==0 else time.sleep(.1)')
        result=self.run_wrapper('normal-detached','.',[sys.executable,'-B','-c',code],seconds=3)
        self.assertEqual(result.returncode,0,result.stderr)
        self.assert_stopped(int(marker.read_text()))

    def test_nested_timeout_cleans_shared_scope(self):
        marker=self.output/'nested-timeout.pid'
        inner=HERE/'limit_build_resources.sh'
        code=('import os,time;from pathlib import Path;child=os.fork();'
              'os.setsid() if child==0 else None;'
              'Path('+repr(str(marker))+').write_text(str(os.getpid())) if child==0 else None;'
              'time.sleep(60)')
        result=self.run_wrapper('nested-timeout','.',
            ['/usr/bin/env','GROAD_BUILD_TIMEOUT_SECONDS=1','bash',str(inner),sys.executable,'-B','-c',code],seconds=4)
        self.assertNotEqual(result.returncode,0,result.stderr)
        self.assert_stopped(int(marker.read_text()))

    def test_SIGTERM_cleans_scope_and_detached_descendant(self):
        marker=self.output/'cancel-detached.pid'
        env=dict(os.environ,GROAD_BUILD_TIMEOUT_SECONDS='5')
        for key in(W.BOOT_ID,W.BOOT_DEADLINE,W.UTC_DEADLINE,W.SCOPE_UNIT,'GROAD_BUILD_LIMITED'):
            env.pop(key,None)
        code=('import os,signal,time;from pathlib import Path;'
              'signal.signal(signal.SIGTERM,signal.SIG_IGN);child=os.fork();'
              'os.setsid() if child==0 else None;'
              'Path('+repr(str(marker))+').write_text(str(os.getpid())) if child==0 else None;'
              'time.sleep(60)')
        process=subprocess.Popen(['bash',str(HERE/'limit_build_resources.sh'),
            sys.executable,'-B','-c',code],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        try:
            deadline=time.monotonic()+3
            while not marker.exists()and time.monotonic()<deadline:time.sleep(.01)
            self.assertTrue(marker.exists())
            process.send_signal(signal.SIGTERM)
            stdout,stderr=process.communicate(timeout=5)
            self.assertEqual(process.returncode,143,stderr)
            self.assert_stopped(int(marker.read_text()))
            (self.output/'cancel.stdout.log').write_text(stdout)
            (self.output/'cancel.stderr.log').write_text(stderr)
        finally:
            if process.poll()is None:process.kill();process.wait(timeout=3)


    def test_symlink_entrypoint_finds_its_matching_helper(self):
        link=self.output/'linked-wrapper'
        link.symlink_to(HERE/'limit_build_resources.sh')
        env=dict(os.environ,GROAD_BUILD_TIMEOUT_SECONDS='2')
        for key in(W.BOOT_ID,W.BOOT_DEADLINE,W.UTC_DEADLINE,W.SCOPE_UNIT,'GROAD_BUILD_LIMITED'):
            env.pop(key,None)
        result=subprocess.run(['bash',str(link),'/usr/bin/true'],env=env,
                              capture_output=True,text=True,timeout=10)
        self.assertEqual(result.returncode,0,result.stderr)


    def test_wrapper_pair_works_without_parent_repository(self):
        isolated=self.output/'standalone package/scripts'
        isolated.mkdir(parents=True)
        for name in('limit_build_resources.sh','build_wallcap.py'):
            shutil.copyfile(HERE/name,isolated/name)
        env=dict(os.environ,GROAD_BUILD_TIMEOUT_SECONDS='2')
        for key in(W.BOOT_ID,W.BOOT_DEADLINE,W.UTC_DEADLINE,W.SCOPE_UNIT,'GROAD_BUILD_LIMITED'):
            env.pop(key,None)
        result=subprocess.run(['bash',str(isolated/'limit_build_resources.sh'),'/usr/bin/true'],
                              cwd=isolated.parent,env=env,capture_output=True,text=True,timeout=10)
        self.assertEqual(result.returncode,0,result.stderr)


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--integration',action='store_true')
    args=parser.parse_args()
    args.output=args.output.resolve()
    args.output.mkdir(parents=True,exist_ok=False)
    IntegrationChecks.output=args.output
    tracked=[HERE/'build_wallcap.py',HERE/'limit_build_resources.sh',
             ROOT/'upscaler/Makefile',ROOT/'Makefile',Path(__file__).resolve()]
    before={str(p):hashlib.sha256(p.read_bytes()).hexdigest()for p in tracked}
    suite=unittest.defaultTestLoader.loadTestsFromTestCase(DeadlineChecks)
    if args.integration:suite.addTests(unittest.defaultTestLoader.loadTestsFromTestCase(IntegrationChecks))
    result=unittest.TextTestRunner(verbosity=2).run(suite)
    changed=[str(p)for p in tracked if hashlib.sha256(p.read_bytes()).hexdigest()!=before[str(p)]]
    receipt=dict(result='pass'if result.wasSuccessful()and not changed else'fail',tests_run=result.testsRun,
                 failures=len(result.failures),errors=len(result.errors),integration=args.integration,
                 FPGA_tools_executed=False,hardware_executed=False,OS_suspend_executed=False,
                 source_sha256=before,changed_sources=changed)
    (args.output/'result.json').write_text(json.dumps(receipt,indent=2)+'\n')
    raise SystemExit(0 if receipt['result']=='pass'else 1)
