#!/usr/bin/env python3
"""Compare two public-API implementations using CPU-only injected RAM peers."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import statistics
import subprocess


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline-source',type=Path,required=True)
    parser.add_argument('--candidate-source',type=Path)
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--iterations',type=int,default=2000)
    parser.add_argument('--trials',type=int,default=3)
    args=parser.parse_args()
    root=Path(__file__).resolve().parent
    candidate=args.candidate_source or root/'taau_native_dma.c'
    args.output.mkdir(exist_ok=False)
    results={}
    for name,source in [('baseline',args.baseline_source),('candidate',candidate)]:
        binary=args.output/name
        subprocess.run([*shlex.split(os.environ.get('CC','cc')),'-std=c11','-O2',
                        '-fstrict-aliasing','-Wall','-Wextra','-Wpedantic','-Wconversion',
                        '-Wshadow','-Werror','-I',str(root),str(source),
                        str(root/'bench_native_dma.c'),'-o',str(binary)],check=True)
        runs=[]
        for size in [32,128,960,1024]:
            for alignment in [0,1]:
                for trial in range(args.trials):
                    run=subprocess.run([str(binary.resolve()),str(size),str(alignment),
                                        str(args.iterations)],capture_output=True,text=True,
                                       check=True,timeout=30)
                    item=json.loads(run.stdout);item['trial']=trial
                    assert item['result']=='pass'and item['hardware_executed']is False
                    runs.append(item)
        results[name]=dict(source=str(source),sha256=hashlib.sha256(source.read_bytes()).hexdigest(),
                           runs=runs)
    summaries=[]
    for size in [32,128,960,1024]:
        for alignment in [0,1]:
            a=[r for r in results['baseline']['runs']if r['bytes']==size and r['alignment']==alignment]
            b=[r for r in results['candidate']['runs']if r['bytes']==size and r['alignment']==alignment]
            keys=['BAR_reads','BAR_writes','pauses','aborts','quiesces','releases','ordered_IO_hash','checksum']
            for old,new in zip(a,b):
                assert all(old[k]==new[k]for k in keys),(old,new)
            old=statistics.median(r['ns_per_echo_receive_pair']for r in a)
            new=statistics.median(r['ns_per_echo_receive_pair']for r in b)
            summaries.append(dict(bytes=size,alignment=alignment,baseline_ns=old,candidate_ns=new,
                                  CPU_only_speedup=old/new))
    report=dict(result='pass',hardware_executed=False,results=results,summaries=summaries,
                scope='Cached ordinary RAM and injected syscalls only; not PCIe bandwidth, Quake FPS or hardware qualification')
    (args.output/'result.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps(summaries,indent=2))


if __name__=='__main__':
    main()
