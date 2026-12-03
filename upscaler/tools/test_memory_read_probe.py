#!/usr/bin/env python3
"""Injected CLI regressions. No device, driver, DMA or FPGA execution."""
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODEL = r'''
extern "C" {
#include "client/taau_native_memory_probe.h"
}
#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>
#include <sys/mman.h>

struct taau_native_memory_probe {
    std::vector<unsigned char> window;
    unsigned char *mapping;
    unsigned reads = 0, guards = 0;
    uint64_t lease = 0;
    int error = 0;
};
static std::string defect() {
    const char *value = std::getenv("MEMORY_PROBE_TEST_DEFECT");
    return value ? value : "";
}
static void event(const std::string &text) {
    const char *path = std::getenv("MEMORY_PROBE_TEST_TRACE");
    if (path) { std::ofstream stream(path, std::ios::app); stream << text << '\n'; }
}
extern "C" int taau_native_memory_probe_create(taau_native_memory_probe **out, const char *device) {
    event("CREATE");
    *out = nullptr;
    if (std::strcmp(device, "/dev/NOT-A-DEVICE") || defect() == "open") { errno = EACCES; return -1; }
    auto *value = new taau_native_memory_probe;
    value->window.resize(TAAU_MEMORY_PROBE_WINDOW_BYTES);
    void *map = mmap(nullptr, TAAU_MEMORY_PROBE_DATA_BYTES, PROT_READ, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (map == MAP_FAILED) std::abort();
    value->mapping = static_cast<unsigned char *>(map);
    *out = value;
    return 0;
}
extern "C" int taau_native_memory_probe_write(taau_native_memory_probe *p, uint32_t offset, const void *data, size_t bytes) {
    uint64_t hash = UINT64_C(1469598103934665603);
    const auto *source = static_cast<const unsigned char *>(data);
    for (size_t i = 0; i < bytes; ++i) hash = (hash ^ source[i]) * UINT64_C(1099511628211);
    event("WRITE " + std::to_string(bytes) + " " + std::to_string(hash));
    if (defect() == "write") { errno = EIO; return -1; }
    if (offset || bytes != p->window.size()) { errno = EINVAL; return -1; }
    std::memcpy(p->window.data(), data, bytes);
    p->guards = 0;
    return 0;
}
extern "C" int taau_native_memory_probe_read_small(taau_native_memory_probe *p, uint32_t offset, void *out, size_t bytes) {
    event("GUARD " + std::to_string(offset));
    if (bytes != 64 || (offset != 0 && offset != 64 + TAAU_MEMORY_PROBE_DATA_BYTES)) { errno = EINVAL; return -1; }
    std::memcpy(out, p->window.data() + offset, bytes);
    ++p->guards;
    if ((defect() == "guard_before" && p->guards == 1) || (defect() == "guard_after" && p->guards == 3))
        static_cast<unsigned char *>(out)[63] ^= 1u;
    return 0;
}
extern "C" int taau_native_memory_probe_lease(taau_native_memory_probe *p, uint64_t id) {
    event("LEASE " + std::to_string(id));
    if (defect() == "lease") { errno = EPROTO; return -1; }
    p->lease = id;
    return 0;
}
extern "C" int taau_native_memory_probe_read_all(taau_native_memory_probe *p, taau_native_memory_probe_stats *stats) {
    event("READ_ALL " + std::to_string(p->lease));
    *stats = {};
    stats->output_bytes = TAAU_MEMORY_PROBE_DATA_BYTES;
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
    stats->stream_commands = defect() == "counts" ? 0 : 1;
    stats->reply_chunks = 1;
    stats->dma.stream_reads = 1;
    stats->dma.stream_fence_polls = 3;
    stats->dma.stream_wait_ns = 200;
#else
    stats->range_commands = 59; stats->reply_chunks = 1226;
#endif
    stats->mailbox_polls = 1300; stats->dma.ioctls = 5000; stats->dma.descriptor_submits = 2500;
    stats->dma.status_pairs = 1400; stats->dma.bar_reads = 100; stats->dma.bar_writes = 0;
    stats->timing.commands_ns = 1000; stats->timing.prep_crc_ns = 100;
    stats->timing.h2c_echo_ns = 200; stats->timing.c2h_receive_ns = 300;
    stats->timing.pause_ns = 150; stats->timing.validation_and_other_ns = 250;
    stats->timing.payload_crc_ns = 240;
    stats->timing.valid = defect() != "timing_invalid" && defect() != "timing_overflow";
    stats->timing.overflow = defect() == "timing_overflow";
    if (defect() == "read") { stats->range_commands = 1; stats->reply_chunks = 0; errno = ETIMEDOUT; return -1; }
    if (defect() == "counts") stats->range_commands = 58;
    if (defect() == "overflow") stats->dma.overflow = 1;
    if (mprotect(p->mapping, TAAU_MEMORY_PROBE_DATA_BYTES, PROT_READ | PROT_WRITE)) std::abort();
    if (defect() != "stale_second" || p->reads == 0)
        std::memcpy(p->mapping, p->window.data() + 64, TAAU_MEMORY_PROBE_DATA_BYTES);
    if (defect() == "wrong_last") p->mapping[TAAU_MEMORY_PROBE_DATA_BYTES - 1] ^= 1u;
    if (mprotect(p->mapping, TAAU_MEMORY_PROBE_DATA_BYTES, PROT_READ)) std::abort();
    ++p->reads;
    return 0;
}
extern "C" int taau_native_memory_probe_mapping(taau_native_memory_probe *p, taau_native_memory_probe_view *out) {
    event("MAPPING_READ_SYNC");
    if (defect() == "mapping") { errno = EIO; return -1; }
    *out = {};
    out->pixels = p->mapping;
    out->bytes = TAAU_MEMORY_PROBE_DATA_BYTES - (defect() == "layout" ? 32u : 0u);
    return 0;
}
extern "C" int taau_native_memory_probe_release(taau_native_memory_probe *p) {
    event("RELEASE_READ_SYNC_END " + std::to_string(p->lease));
    if (defect() == "release") { errno = EIO; return -1; }
    p->lease = 0;
    return 0;
}
extern "C" int taau_native_memory_probe_abort(taau_native_memory_probe *p, int error) {
    event("ABORT " + std::to_string(error));
    if (!p->error) p->error = error ? error : EIO;
    errno = EIO; // The CLI must retain its first error independently of errno.
    return -1;
}
extern "C" int taau_native_memory_probe_close(taau_native_memory_probe *p) {
    event("CLOSE");
    const int error = p->error;
    munmap(p->mapping, TAAU_MEMORY_PROBE_DATA_BYTES);
    delete p;
    if (error) { errno = error; return -1; }
    if (defect() == "close") { errno = EIO; return -1; }
    return 0;
}
'''


class MemoryReadProbeCLI(unittest.TestCase):
    stream = False

    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix='memory-read-probe-cli-')
        cls.root = Path(cls.temporary.name)
        model = cls.root / 'software_api_fixture.cpp'
        model.write_text(MODEL)
        cls.fixture = cls.root / 'software-fixture-probe'
        cls.normal = cls.root / 'normal-flags-help-only'
        flags = ['-std=c++17', '-O2', '-g', '-Wall', '-Wextra', '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror']
        if cls.stream:
            flags += ['-DTAAU_NATIVE_READ_STREAM=1', '-DTAAU_NATIVE_DMABUF=1']
        sources = [str(ROOT / 'tools/taau_memory_read_probe.cpp'), str(model), '-I' + str(ROOT)]
        for binary, defines in [(cls.fixture, ['-DTAAU_MEMORY_PROBE_SOFTWARE_FIXTURE=1']), (cls.normal, [])]:
            subprocess.run(['c++', *flags, *defines, *sources, '-o', str(binary)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.temporary.cleanup()

    def invoke(self, defect='', iterations=1, seed=1):
        directory = Path(tempfile.mkdtemp(prefix=self._testMethodName, dir=self.root))
        output = directory / 'report'
        trace = directory / 'trace'
        environment = dict(os.environ, MEMORY_PROBE_TEST_DEFECT=defect, MEMORY_PROBE_TEST_TRACE=str(trace))
        result = subprocess.run([str(self.fixture), '--device', '/dev/NOT-A-DEVICE', '--output', str(output),
                                 '--iterations', str(iterations), '--seed', str(seed)],
                                env=environment, text=True, capture_output=True, timeout=20)
        report = json.loads((output / 'result.json').read_text())
        events = trace.read_text().splitlines()
        self.assertTrue(report['software_only'])
        self.assertFalse(report['hardware_executed'])
        self.assertFalse(report['CPU_writes_to_exported_mapping'])
        return result, report, events

    def test_help_and_invalid_options_do_not_call_device_api(self):
        trace = self.root / 'help-trace'
        env = dict(os.environ, MEMORY_PROBE_TEST_TRACE=str(trace))
        for options in [['--help'], ['--iterations', '0'], ['--iterations', '17'],
                        ['--width', '640'], ['--seed', '-1'], ['--seed', '18446744073709551616']]:
            completed = subprocess.run([str(self.normal), *options], env=env, text=True, capture_output=True)
            self.assertEqual(completed.returncode, 0 if options == ['--help'] else 2)
            self.assertFalse(trace.exists())

    def test_unknown_hardware_execution_after_failed_create(self):
        source = (ROOT / 'tools/taau_memory_read_probe.cpp').read_text()
        function = re.search(r'static const char \*hardware_execution_json\(bool attempted, bool opened\)\n\{.*?\n\}',
                             source, re.S)
        self.assertIsNotNone(function)
        for fixture in [False, True]:
            path = self.root / ('hardware-report-fixture.cpp' if fixture else 'hardware-report-production.cpp')
            path.write_text('#include <cassert>\n#include <cstring>\nstatic constexpr bool software_only = '
                            + ('true' if fixture else 'false') + ';\n' + function.group(0)
                            + '\nint main() {\n'
                            + 'assert(!strcmp(hardware_execution_json(false, false), "false"));\n'
                            + 'assert(!strcmp(hardware_execution_json(true, false), "'
                            + ('false' if fixture else 'null') + '"));\n'
                            + 'assert(!strcmp(hardware_execution_json(true, true), "'
                            + ('false' if fixture else 'true') + '"));\n}\n')
            binary = path.with_suffix('')
            subprocess.run(['c++', '-std=c++17', '-Wall', '-Wextra', '-Werror', str(path), '-o', str(binary)], check=True)
            subprocess.run([str(binary)], check=True, timeout=5)

    def test_complete_read_only_mapping_and_stats(self):
        result, report, events = self.invoke()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report['result'], 'software-fixture-complete')
        self.assertTrue(report['close_succeeded'])
        self.assertFalse(report['abort_attempted'])
        trial = report['iterations'][0]
        self.assertEqual(trial['compared_bytes'], 3686400)
        self.assertEqual(trial['mismatch_bytes'], 0)
        self.assertIsNone(trial['first_mismatch_offset'])
        self.assertTrue(trial['guards_before_ok'] and trial['guards_after_ok'] and trial['release_succeeded'])
        self.assertEqual(trial['counters']['range_commands'], 0 if self.stream else 59)
        self.assertEqual(trial['counters']['stream_commands'], 1 if self.stream else 0)
        self.assertEqual(trial['counters']['reply_chunks'], 1 if self.stream else 1226)
        self.assertEqual(report['wire_protocol_version'], 6 if self.stream else 5)
        self.assertEqual(report['required_OPEN_capability'], 15 if self.stream else 7)
        if self.stream:
            self.assertEqual(trial['counters']['stream_ioctls'], 1)
            self.assertEqual(trial['counters']['kernel_fence_polls'], 3)
            self.assertEqual(trial['counters']['kernel_stream_wait_ns'], 200)
        self.assertEqual(trial['counters']['EXEC_commands'], 0)
        self.assertEqual(trial['counters']['raw_read_commands'], 0)
        timing = trial['native_commands_timing']
        self.assertTrue(timing['timing_valid'])
        self.assertFalse(timing['overflow'])
        self.assertEqual(timing['commands_total_ns'], 1000)
        self.assertEqual(timing['payload_crc_ns'], 240)
        self.assertLessEqual(timing['payload_crc_ns'], timing['validation_and_other_ns'])
        self.assertEqual(sum(timing[field] for field in ('prep_crc_ns', 'h2c_echo_ns', 'c2h_receive_ns',
                                                       'pause_call_ns', 'validation_and_other_ns')), 1000)
        self.assertGreater(trial['read_MiB_per_second'], 0)
        self.assertEqual(events[-3:], ['MAPPING_READ_SYNC', 'RELEASE_READ_SYNC_END 1', 'CLOSE'])

    def test_invalid_profile_is_reported_without_changing_transfer_policy(self):
        for defect in ['timing_invalid', 'timing_overflow']:
            process, report, events = self.invoke(defect)
            self.assertEqual(process.returncode, 0, process.stderr)
            timing = report['iterations'][0]['native_commands_timing']
            self.assertFalse(timing['timing_valid'])
            self.assertEqual(timing['overflow'], defect == 'timing_overflow')
            self.assertFalse(report['abort_attempted'])
            self.assertEqual(events[-2:], ['RELEASE_READ_SYNC_END 1', 'CLOSE'])

    def test_native_profile_component_accounting(self):
        source = (ROOT / 'client/taau_native_live.c').read_text()
        function = re.search(r'static void probe_profile_finish\(struct native_client \*c,\n'
                             r'    struct taau_native_memory_probe_stats \*stats\)\n\{.*?\n\}', source, re.S)
        self.assertIsNotNone(function)
        path = self.root / 'native-profile-accounting.c'
        path.write_text(r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include "client/taau_native_memory_probe.h"
#include "client/taau_profile_support.h"
struct native_measure {
    bool active, valid, overflow;
    uint64_t commands_ns, prep_crc_ns, h2c_echo_ns, c2h_receive_ns, pause_ns;
    uint64_t payload_crc_ns;
};
struct native_client { struct native_measure profile; };
''' + function.group(0) + r'''
int main(void) {
    struct native_client c = {.profile = {.active=true, .valid=true, .commands_ns=1000,
        .prep_crc_ns=100, .h2c_echo_ns=200, .c2h_receive_ns=300, .pause_ns=150,
        .payload_crc_ns=240}};
    struct taau_native_memory_probe_stats stats = {0};
    probe_profile_finish(&c, &stats);
    assert(!c.profile.active && stats.timing.valid && !stats.timing.overflow);
    assert(stats.timing.commands_ns == 1000 && stats.timing.prep_crc_ns == 100);
    assert(stats.timing.h2c_echo_ns == 200 && stats.timing.c2h_receive_ns == 300);
    assert(stats.timing.pause_ns == 150 && stats.timing.validation_and_other_ns == 250);
    assert(stats.timing.payload_crc_ns == 240);
    c.profile.commands_ns = 749;
    probe_profile_finish(&c, &stats);
    assert(!stats.timing.valid && !stats.timing.overflow && !stats.timing.validation_and_other_ns);
    c.profile.commands_ns = UINT64_MAX;
    c.profile.prep_crc_ns = UINT64_MAX;
    probe_profile_finish(&c, &stats);
    assert(!stats.timing.valid && stats.timing.overflow && !stats.timing.validation_and_other_ns);
    c.profile = (struct native_measure){.valid=false};
    probe_profile_finish(&c, &stats);
    assert(!stats.timing.valid && !stats.timing.overflow && !stats.timing.validation_and_other_ns);
    c.profile.valid = true;
    stats.dma.overflow = 1;
    probe_profile_finish(&c, &stats);
    assert(!stats.timing.valid && stats.timing.overflow);
    stats.dma.overflow = 0;
    c.profile.overflow = true;
    probe_profile_finish(&c, &stats);
    assert(!stats.timing.valid && stats.timing.overflow);
}
''')
        binary = path.with_suffix('')
        subprocess.run(['cc', '-D_POSIX_C_SOURCE=200809L', '-std=c11', '-Wall', '-Wextra', '-Werror',
                        '-I' + str(ROOT), str(path), '-o', str(binary)], check=True)
        subprocess.run([str(binary)], check=True, timeout=5)

    def test_pattern_changes_between_trials_and_seed(self):
        process, report, events = self.invoke(iterations=2, seed=123)
        self.assertEqual(process.returncode, 0, process.stderr)
        writes = [line for line in events if line.startswith('WRITE ')]
        self.assertEqual(len(set(writes)), 2)
        other_process, _, other_events = self.invoke(seed=124)
        self.assertEqual(other_process.returncode, 0, other_process.stderr)
        self.assertNotEqual(writes[0], next(line for line in other_events if line.startswith('WRITE ')))
        self.assertEqual(len(report['iterations']), 2)

    def test_last_byte_corruption_is_counted(self):
        process, report, events = self.invoke('wrong_last', iterations=3)
        self.assertEqual(process.returncode, 1)
        self.assertEqual(len(report['iterations']), 1)
        self.assertEqual(report['iterations'][0]['mismatch_bytes'], 1)
        self.assertEqual(report['iterations'][0]['first_mismatch_offset'], 3686399)
        self.assertEqual(report['errno'], 71)
        self.assertTrue(report['abort_attempted'])
        self.assertEqual([event for event in events if event.startswith('ABORT ')], ['ABORT 71'])
        self.assertFalse(any(event.startswith('RELEASE_') for event in events))
        self.assertEqual(events[-1], 'CLOSE')

    def test_previous_trial_stale_data_is_rejected(self):
        process, report, events = self.invoke('stale_second', iterations=3)
        self.assertEqual(process.returncode, 1)
        self.assertEqual(len(report['iterations']), 2)
        self.assertEqual(report['iterations'][0]['mismatch_bytes'], 0)
        self.assertGreater(report['iterations'][1]['mismatch_bytes'], 0)
        self.assertNotIn('LEASE 3', events)
        self.assertEqual(sum(event.startswith('ABORT ') for event in events), 1)
        self.assertNotIn('RELEASE_READ_SYNC_END 2', events)

    def test_guard_corruption_stops_before_next_stage(self):
        for defect in ['guard_before', 'guard_after']:
            with self.subTest(defect=defect):
                process, report, events = self.invoke(defect, iterations=2)
                self.assertEqual(process.returncode, 1)
                self.assertEqual(len(report['iterations']), 1)
                self.assertNotIn('MAPPING_READ_SYNC', events)
                self.assertTrue(report['abort_attempted'])
                self.assertEqual(report['errno'], 71)
                self.assertEqual([event for event in events if event.startswith('ABORT ')], ['ABORT 71'])
                self.assertFalse(any(event.startswith('RELEASE_') for event in events))
                if defect == 'guard_before':
                    self.assertNotIn('LEASE 1', events)
                self.assertEqual(events[-1], 'CLOSE')

    def test_api_errors_do_not_retry_or_continue_trials(self):
        for defect in ['open', 'write', 'lease', 'read', 'mapping', 'layout', 'counts', 'overflow', 'release', 'close']:
            with self.subTest(defect=defect):
                process, report, events = self.invoke(defect, iterations=2)
                self.assertEqual(process.returncode, 1)
                self.assertEqual(report['result'], 'error')
                self.assertNotEqual(report['errno'], 0)
                self.assertEqual(events.count('CREATE'), 1)
                self.assertLessEqual(events.count('READ_ALL 1'), 1)
                if defect == 'close':
                    self.assertIn('LEASE 2', events)
                else:
                    self.assertNotIn('LEASE 2', events)
                if defect == 'open':
                    self.assertFalse(report['close_attempted'])
                    self.assertFalse(report['abort_attempted'])
                else:
                    self.assertEqual(events.count('CLOSE'), 1)
                    self.assertEqual(sum(event.startswith('ABORT ') for event in events), 0 if defect == 'close' else 1)


class MemoryReadStreamProbeCLI(MemoryReadProbeCLI):
    stream = True


if __name__ == '__main__':
    unittest.main(verbosity=2)
