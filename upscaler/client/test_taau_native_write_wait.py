#!/usr/bin/env python3
"""Check exact-WAIT counting and retained polling with private packets."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',type=Path)
    parser.add_argument('--source',type=Path)
    parser.add_argument('--versions',type=int,nargs='+',default=[1,3,4,5,6])
    parser.add_argument('--sanitize',action='store_true')
    args=parser.parse_args()
    root=Path(__file__).resolve().parent
    source=(args.source or root/'taau_native_live.c').resolve()
    output=(args.output or Path(tempfile.mkdtemp(prefix='native-write-wait-'))).resolve()
    output.mkdir(parents=True,exist_ok=True)
    if (output/'RESULT.json').exists():
        raise RuntimeError('Use a fresh output directory')
    definitions={
        1:[],
        3:['-DTAAU_NATIVE_READ_BATCH=1'],
        4:['-DTAAU_NATIVE_DMABUF=1'],
        5:['-DTAAU_NATIVE_DMABUF=1','-DTAAU_NATIVE_READ_RANGE=1'],
        6:['-DTAAU_NATIVE_DMABUF=1','-DTAAU_NATIVE_READ_STREAM=1'],
    }
    runs=[]
    for version in args.versions:
        if version not in definitions:
            raise RuntimeError('Unsupported test wire version')
        binary=output/('write-wait-v'+str(version))
        command=[*shlex.split(os.environ.get('CC','cc')),'-std=c11','-g',
                 '-Wall','-Wextra','-Wpedantic','-Wconversion','-Wshadow','-Werror',
                 '-ffunction-sections','-fdata-sections','-Wl,--gc-sections',
                 '-DNATIVE_LIVE_SOURCE='+json.dumps(str(source)),*definitions[version],
                 '-I'+str(root)]
        command+=['-O1','-fsanitize=address,undefined','-fno-omit-frame-pointer'] \
                 if args.sanitize else ['-O2']
        command+=[str(root/'test_taau_native_write_wait.c'),'-o',str(binary)]
        compiled=subprocess.run(command,capture_output=True,text=True,timeout=60)
        (output/('compile-v'+str(version)+'.log')).write_text(compiled.stdout+compiled.stderr)
        compiled.check_returncode()
        environment=dict(os.environ,ASAN_OPTIONS='detect_leaks=1:halt_on_error=1',
                         UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')
        ran=subprocess.run([str(binary)],capture_output=True,text=True,
                           env=environment,timeout=60)
        (output/('run-v'+str(version)+'.log')).write_text(ran.stdout+ran.stderr)
        ran.check_returncode()
        result=json.loads(ran.stdout)
        assert result['result']=='pass' and result['wire_version']==version
        assert result['hardware_executed'] is False
        runs.append(dict(result,compile_command=command))
    result={
        'result':'pass',
        'source':str(source),
        'source_sha256':hashlib.sha256(source.read_bytes()).hexdigest(),
        'fixture_sha256':hashlib.sha256((root/'test_taau_native_write_wait.c').read_bytes()).hexdigest(),
        'sanitized':args.sanitize,
        'runs':runs,
        'hardware_executed':False,
        'real_sleeps':False,
        'scope':'Actual command_impl with private immutable DMA packet stubs. Exact WAIT counter, retained hot/slow polling, BUSY, unmatched, DONE, corrupt/error, clock limits, sticky abort and one H2C are checked. Full native transport regressions cover actual injected DMA guards and ordering.',
    }
    with (output/'RESULT.json').open('x') as stream:
        json.dump(result,stream,indent=2)
        stream.write('\n')
    print(json.dumps(result,indent=2))


if __name__=='__main__':
    main()
