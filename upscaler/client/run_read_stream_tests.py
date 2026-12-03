#!/usr/bin/env python3
"""Exercise v6 full-frame client semantics using an explicit independent peer."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

from run_memory_probe_tests import replace_once


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',type=Path)
    parser.add_argument('--sanitize',action='store_true')
    parser.add_argument('--presentation',action='store_true',
        help='Exercise the game client with OPEN capability 11 and a real frame lease')
    args=parser.parse_args()
    root=Path(__file__).resolve().parent
    output=(args.output or Path(tempfile.mkdtemp(prefix='taau-read-stream-'))).resolve()
    output.mkdir(parents=True,exist_ok=True)
    if (output/'result.json').exists():
        raise RuntimeError('Use a fresh output directory')
    native=(root/'test_taau_native_live.c').read_text()
    native=replace_once(native,'#define _DEFAULT_SOURCE\n','')
    if not args.presentation:
        native=replace_once(native,'memory[32u*1024u*1024u]','memory[72u*1024u*1024u]')
    (output/'test_taau_native_live.c').write_text(native)
    frame=(root/'test_taau_dmabuf_live.c').read_text()
    dispatch='    } else if (opcode == TAAU_MB_READ_STREAM) {\n        stream_peer_reply(m);\n'
    if not args.presentation:
        dispatch='    } else if (opcode == 11u) {\n        probe_peer_lease(m);\n'+dispatch
    frame=replace_once(frame,'    } else {\n        make_reply(peer);',
        dispatch+'    } else {\n        make_reply(peer);')
    frame=replace_once(frame,
        '            taau_mb_put(peer->reply, 10,\n'
        '                m->defect == FRAME_UNSUPPORTED_CAPABILITY ? 0u :\n'
        '                TAAU_MAILBOX_VERSION == 5u && m->range_mutation != 9u ? 3u : 1u);',
        '            taau_mb_put(peer->reply, 10, stream_open_capability);')
    frame=replace_once(frame,'int main(void)','int retained_dmabuf_peer_main(void)')
    (output/'memory_probe_frame_peer.c').write_text(frame)
    if not args.presentation:
        probe=(root/'test_taau_native_memory_probe.c').read_text()
        probe=replace_once(probe,'#define _DEFAULT_SOURCE\n','')
        probe=replace_once(probe,'int main(void)','int retained_probe_semantics_main(void)')
        probe=replace_once(probe,'probe_peer_capability=7u;','probe_peer_capability=15u;')
        probe=replace_once(probe,'\n    m->io=(struct taau_native_dma_io){m,nopen,frame_close,nstat,probe_ioctl,',
            '\n    m->io=(struct taau_native_dma_io){m,nopen,frame_close,nstat,stream_test_ioctl,')
        (output/'stream_probe_peer.c').write_text(probe)
    sources=[root/name for name in ('taau_live.c','taau_native_dma.c',
        'taau_native_live.c','test_taau_native_read_stream.c')]
    command=[*shlex.split(os.environ.get('CC','cc')),'-std=c11','-g',
        '-Wall','-Wextra','-Wpedantic','-Wconversion','-Wshadow','-Werror',
        '-DTAAU_NATIVE_DMABUF=1','-DTAAU_NATIVE_READ_STREAM=1',
        '-I'+str(output),'-I'+str(root)]
    if not args.presentation:
        command+=['-DTAAU_NATIVE_MEMORY_PROBE=1','-DTAAU_NATIVE_MEMORY_PROBE_TESTING=1']
    command+=['-O1','-fsanitize=address,undefined','-fno-omit-frame-pointer'] if args.sanitize else ['-O2']
    binary=output/'test-read-stream'
    command += [str(path) for path in sources]+['-o',str(binary)]
    build=subprocess.run(command,capture_output=True,text=True,timeout=60)
    (output/'compile.log').write_text(build.stdout+build.stderr)
    build.check_returncode()
    environment=dict(os.environ,GROAD_TANG_PROFILE='1' if args.presentation else '0',GROAD_TANG_HW_PROFILE='0',
                     GROAD_TANG_NATIVE_DIAGNOSTICS='0',
                     ASAN_OPTIONS='detect_leaks=1:halt_on_error=1',
                     UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')
    run=subprocess.run([str(binary)],capture_output=True,text=True,env=environment,timeout=300)
    (output/'run.log').write_text(run.stdout+run.stderr)
    run.check_returncode()
    result=json.loads(run.stdout.splitlines()[-1])
    assert result['result']=='pass' and result['hardware_executed'] is False
    if args.presentation:
        native_profiles=[]
        software_profiles=[]
        for line in run.stderr.splitlines(keepends=True):
            if not line.startswith('TAAU_PROFILE '):
                continue
            assert line.endswith('\n') and len(line.encode()) < 3072
            profile=json.loads(line.removeprefix('TAAU_PROFILE '))
            if profile['schema']=='groad-taau-native-commands-profile-v1':
                native_profiles.append(profile)
            if profile['schema']=='groad-taau-software-profile-v1':
                software_profiles.append(profile)
        successful=[profile for profile in native_profiles if profile['result']=='success']
        assert len(successful)==3
        software_successful=[profile for profile in software_profiles
                             if profile['result']=='success']
        uploads={profile['frame_id']:profile['source_upload']
                 for profile in software_successful}
        assert len(software_successful)==len(uploads)==len(successful)
        full_chunks=307
        first_upload=uploads[successful[0]['frame_id']]
        assert first_upload==dict(sent_chunks=full_chunks,reused_chunks=0,
                                  sent_bytes=921600,reused_bytes=0)
        for profile in successful:
            assert profile['timing_valid'] and not profile['overflow']
            upload=uploads[profile['frame_id']]
            assert set(upload)=={'sent_chunks','reused_chunks','sent_bytes','reused_bytes'}
            assert all(type(value) is int and value>=0 for value in upload.values())
            assert upload['sent_chunks']+upload['reused_chunks']==full_chunks
            assert upload['sent_bytes']+upload['reused_bytes']==921600
            write=next(command for command in profile['commands'] if command['opcode']==3)
            assert type(profile['write_echo_wait_replies']) is int
            assert 0 <= profile['write_echo_wait_replies'] <= write['polls'] - write['count']
            assert write['count']==upload['sent_chunks']
            if write['count']:
                assert 0 < profile['write_prep_crc_ns'] <= profile['prep_crc_ns']
                assert 0 < profile['write_h2c_echo_ns'] <= profile['h2c_echo_ns']
            else:
                assert profile['write_prep_crc_ns']==profile['write_h2c_echo_ns']==0
                assert write['polls']==write['total_ns']==write['c2h_receive_ns']==write['pause_call_ns']==0
            assert (profile['write_prep_crc_ns'] + profile['write_h2c_echo_ns'] +
                    write['c2h_receive_ns'] + write['pause_call_ns'] <= write['total_ns'])
        result['successful_WRITE_profile_partitions_checked']=len(successful)
    result.update(sanitized=args.sanitize,presentation=args.presentation,
        compile_command=command,
        source_sha256={str(path):hashlib.sha256(path.read_bytes()).hexdigest() for path in sources},
        limitation='Injected CPU peer checks one logical stream ioctl, whole data CRC and failure handling. Physical DDR/PCIe, timing and throughput require hardware validation.')
    with (output/'result.json').open('x') as stream:
        json.dump(result,stream,indent=2)
        stream.write('\n')
    print(json.dumps(result,indent=2))


if __name__=='__main__':
    main()
