#!/usr/bin/env python3
"""Build and run only injected native mailbox transport peers; no hardware."""
import argparse
import errno
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    output = args.output or Path(tempfile.mkdtemp(prefix='taau-native-client-test-'))
    output.mkdir(parents=True, exist_ok=True)
    logs = output / 'injected-diagnostics'
    logs.mkdir(exist_ok=False)
    environment = dict(os.environ, TAAU_NATIVE_TEST_LOG_DIR=str(logs.resolve()))
    for test, sources in [
        ('test_taau_profile_log', ['test_taau_profile_log.c']),
        ('test_taau_native_mailbox', ['test_taau_native_mailbox.c']),
        ('test_taau_native_dma', ['taau_native_dma.c', 'test_taau_native_dma.c']),
        ('test_taau_native_h2c_pacing', ['test_taau_native_h2c_pacing.c']),
        ('test_taau_native_live', ['taau_live.c', 'taau_native_dma.c',
                                 'taau_native_live.c', 'test_taau_native_live.c']),
    ]:
        binary = output / test
        test_flags = ['-DTAAU_NATIVE_ECHO_COMPARE_TEST=1'] if test == 'test_taau_native_live' else []
        subprocess.run([*shlex.split(os.environ.get('CC', 'cc')), '-std=c11', '-O2', '-g',
                        '-Wall', '-Wextra', '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror',
                        *test_flags, *[str(root / s) for s in sources], '-o', str(binary)], check=True)
        subprocess.run([str(binary.resolve())], env=environment, check=True)
    ordering_output = output / 'independent-ordering'
    subprocess.run([sys.executable, '-B', str(root / 'test_taau_native_write_wait.py'),
                    '--output', str((output / 'write-wait-pacing').resolve())], check=True)
    subprocess.run([sys.executable, '-B', str(root / 'test_taau_native_c2h_joint.py'),
                    '--output', str((output / 'c2h-submit-status').resolve())], check=True)
    subprocess.run([sys.executable, '-B', str(root / 'test_taau_native_dma_ordering.py'),
                    '--output-dir', str(ordering_output.resolve())], check=True)
    ordering_batch_output = output / 'independent-ordering-batch'
    subprocess.run([sys.executable, '-B', str(root / 'test_taau_native_dma_ordering.py'),
                    '--batch', '--output-dir', str(ordering_batch_output.resolve())], check=True)
    counts = {}
    for path in sorted(p for p in logs.glob('*.jsonl') if p.name.startswith(('live-', 'dma-'))):
        records = []
        for line in path.read_text().splitlines():
            prefix = 'TAAU_NATIVE_DIAGNOSTIC '
            if not line.startswith(prefix):
                raise AssertionError(f'Unexpected diagnostic line: {path}')
            record = json.loads(line[len(prefix):])
            assert record['schema'] == 'groad-native-operation-v1'
            for direction in ('tx', 'rx'):
                size, data = record[direction + '_snapshot_bytes'], record[direction + '_hex']
                assert 0 <= size <= 1024
                assert (size == 0 and data is None) or len(bytes.fromhex(data)) == size
            for channel in ('h2c', 'c2h'):
                expected = (record[channel + '_status_observed'] and
                            int(record[channel + '_status'], 16) != 0xffffffff)
                assert record[channel + '_status_valid'] == expected
            records.append(record)
        faults = [r for r in records if r['event'] == 'first-failure-before-abort']
        assert len(faults) == 1
        assert len(records) <= 65
        counts[path.name] = len(records)
    assert len(counts) == 13
    profiles = {}
    for path in sorted(logs.glob('profile-*.jsonl')):
        records = []
        for line in path.read_text().splitlines(keepends=True):
            prefix = 'TAAU_PROFILE '
            assert line.startswith(prefix) and line.endswith('\n') and len(line.encode()) < 3072
            record = json.loads(line[len(prefix):])
            assert record['frame_id'] == '0x0000000100000001'
            records.append(record)
        kinds = {r['schema']: r for r in records}
        assert len(kinds) == len(records)
        sw = kinds['groad-taau-software-profile-v1']
        native = kinds['groad-taau-native-commands-profile-v1']
        assert sw['result'] == native['result'] == 'success'
        assert sw['timing_valid'] and native['timing_valid'] and not sw['overflow'] and not native['overflow']
        assert set(sw['phases_ns']) == {'overhead', 'upload', 'execute_call', 'readback', 'guards', 'profile_query', 'release', 'copy'}
        assert sum(sw['phases_ns'].values()) == sw['total_ns'] > 0
        source_upload = sw['source_upload']
        assert source_upload == dict(sent_chunks=960, reused_chunks=0,
                                     sent_bytes=921600, reused_bytes=0)
        assert native['commands_total_ns'] == sum(c['total_ns'] for c in native['commands'])
        assert native['commands_total_ns'] == sum(native[n] for n in (
            'prep_crc_ns', 'h2c_echo_ns', 'c2h_receive_ns', 'pause_call_ns', 'validation_and_other_ns'))
        for field in ('polls', 'c2h_receive_ns', 'pause_call_ns'):
            assert all(type(c[field]) is int and c[field] >= 0 for c in native['commands'])
            assert sum(c[field] for c in native['commands']) == native[field]
        assert all(c['c2h_receive_ns'] + c['pause_call_ns'] <= c['total_ns'] for c in native['commands'])
        write = next(c for c in native['commands'] if c['opcode'] == 3)
        assert native['write_echo_wait_replies'] == 2 * write['count']
        assert 0 < native['write_prep_crc_ns'] <= native['prep_crc_ns']
        assert 0 < native['write_h2c_echo_ns'] <= native['h2c_echo_ns']
        assert (native['write_prep_crc_ns'] + native['write_h2c_echo_ns'] +
                write['c2h_receive_ns'] + write['pause_call_ns'] <= write['total_ns'])
        assert all(c['failed'] == 0 for c in native['commands'])
        assert native['polls'] == 3 * sum(c['count'] for c in native['commands'])
        operations = {c['opcode']: c['count'] for c in native['commands']}
        assert operations[1] == operations[2] == operations[5] == 0
        assert operations[3] == 960 and operations[4] == 3854 and operations[6] == operations[7] == 1
        assert native['nonce'] == '0x12345678abcdef01'
        if path.name == 'profile-software.jsonl':
            assert len(records) == 2 and operations[8] == sw['phases_ns']['profile_query'] == 0
        else:
            assert len(records) == 3 and operations[8] == 1 and sw['phases_ns']['profile_query'] > 0
            hw = kinds['groad-taau-hardware-profile-v1']
            assert hw['frame_sequence'] == 1 and hw['nominal_clock_hz'] == 50000000 and hw['counter_count'] == 12
            assert len(hw['counters']) == 12
            if path.name == 'profile-overflow.jsonl':
                assert hw['flags'] == 19 and not hw['ratios_valid']
                assert set(hw['counters'].values()) == {0xffffffff}
            elif path.name in ('profile-row-stream-INJECTED.jsonl', 'profile-packed-INJECTED.jsonl'):
                assert hw['flags'] == 35 and hw['ratios_valid']
                assert hw['counters']['engine_reads'] == hw['counters']['backend_reads'] == 115200
                assert hw['counters']['engine_writes'] == hw['counters']['backend_writes'] == 1382400
                assert hw['counters']['cache_clear_wait_cycles'] == 0
                if path.name == 'profile-packed-INJECTED.jsonl':
                    counters = hw['counters']
                    assert counters['engine_cycles'] == counters['frame_cycles'] == 374400
                    assert counters['engine_reads'] + counters['engine_writes'] == 4 * counters['engine_cycles']
            else:
                assert hw['flags'] == 3 and hw['ratios_valid']
                assert hw['counters']['engine_writes'] == hw['counters']['backend_writes'] == 1843200
                assert hw['counters']['engine_cycles'] == 10000000
        profiles[path.name] = len(records)
    assert len(profiles) == 5
    rejected_profiles = {}
    for path in sorted(logs.glob('rejected-profile-*-INJECTED.jsonl')):
        rejected, profiles_for_failure = [], []
        for line in path.read_text().splitlines(keepends=True):
            assert line.endswith('\n') and len(line.encode()) < 3072
            if line.startswith('TAAU_PROFILE_REJECT '):
                rejected.append(json.loads(line.removeprefix('TAAU_PROFILE_REJECT ')))
            else:
                assert line.startswith('TAAU_PROFILE ')
                profiles_for_failure.append(json.loads(line.removeprefix('TAAU_PROFILE ')))
        assert len(rejected) == 1
        record = rejected[0]
        assert record['schema'] == 'groad-taau-profile-rejection-v1'
        assert record['expected_frame_id'] == '0x0000000100000001'
        assert record['expected_frame_sequence'] == 1
        assert len(record['raw_payload_hex']) == 160
        assert len(bytes.fromhex(record['raw_payload_hex'])) == 80
        assert record['mailbox_payload_bytes'] in (76, 80)
        assert record['mailbox_arg0'] in (0, 1)
        primary = [r for r in profiles_for_failure if r['frame_id'] == record['expected_frame_id']]
        failures = {r['schema']: r for r in primary}
        assert len(profiles_for_failure) == 4 and len(primary) == len(failures) == 2
        software = failures['groad-taau-software-profile-v1']
        native = failures['groad-taau-native-commands-profile-v1']
        assert software['result'] == native['result'] == 'error'
        assert software['errno'] == native['errno'] == errno.EPROTO
        assert software['failed_phase'] == 'profile_query'
        commands = {c['opcode']: c for c in native['commands']}
        assert commands[8]['count'] == 1 and commands[8]['failed'] == 0
        followup = [r for r in profiles_for_failure if r['frame_id'] == '0x0000000000000002']
        assert len(followup) == 2
        for followup_record in followup:
            assert followup_record['result'] == 'error' and followup_record['errno'] == errno.EPROTO
            if 'commands' in followup_record:
                assert all(c['count'] == 0 for c in followup_record['commands'])
                assert followup_record['write_prep_crc_ns'] == followup_record['write_h2c_echo_ns'] == 0
        rejected_profiles[path.name] = record['reason']
    assert len(rejected_profiles) == 28
    assert set(rejected_profiles.values()) == {
        'metadata', 'identity', 'cycle_partition', 'engine_cycle_bounds',
        'engine_word_rate', 'backend_word_rate', 'wait_cycle_bounds', 'memory_totals'}
    two_frames = {}
    for path in sorted(logs.glob('two-frame-*.jsonl')):
        records = [json.loads(line.removeprefix('TAAU_PROFILE ')) for line in path.read_text().splitlines()]
        frames = {}
        for record in records:
            assert record['frame_id'] in ('0x0000000100000001', '0x0000000100000002')
            frames.setdefault(record['frame_id'], []).append(record['schema'])
        assert len(frames) == 2
        expected = 3 if 'hardware' in path.name else 2
        assert all(len(kinds) == expected and len(set(kinds)) == expected for kinds in frames.values())
        for index, frame_id in enumerate(sorted(frames)):
            current = {record['schema']: record for record in records if record['frame_id'] == frame_id}
            software = current['groad-taau-software-profile-v1']
            native = current['groad-taau-native-commands-profile-v1']
            upload = software['source_upload']
            sent = 960 if index == 0 else 0
            assert upload == dict(sent_chunks=sent, reused_chunks=960 - sent,
                                  sent_bytes=921600 if sent else 0,
                                  reused_bytes=0 if sent else 921600)
            commands = {command['opcode']: command for command in native['commands']}
            assert commands[3]['count'] == sent
        two_frames[path.name] = {'frames': len(frames), 'records': len(records), 'injected_transport_only': True}
    assert len(two_frames) == 2
    (output / 'diagnostic-validation.json').write_text(json.dumps({
        'result': 'pass', 'injected_logs': counts,
        'profile_logs': profiles,
        'rejected_profiles': rejected_profiles,
        'two_frame_profiles': two_frames,
        'independent_ordering': json.loads((ordering_output / 'result.json').read_text()),
        'independent_ordering_batch': json.loads((ordering_batch_output / 'result.json').read_text()),
        'hardware_executed': False,
        'scope': 'Injected protocol, observational CPU timings, optional PROFILE validation and safe logging only; no hardware performance measurement'
    }, indent=2) + '\n')


if __name__ == '__main__':
    main()
