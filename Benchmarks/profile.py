#!/usr/bin/env python3
"""Capture matched HTTP timing, allocation and sampled CPU evidence from a built runner.

Run serially inside the repository's bounded validation scope. --baseline reads
an earlier capture; it never changes benchmark guard thresholds or baselines.
"""
import argparse
from bisect import bisect_right
from collections import Counter, defaultdict
import json
import os
from pathlib import Path
import re
import shutil
from statistics import median
import subprocess
import sys

# Monorepo-only: the core package's shared process sampler.
ROOT = Path(__file__).resolve().parents[2] / 'swift-tailscale'
sys.path.insert(0, str(ROOT / 'scripts'))
from process_observation import run_observed  # noqa: E402


def rows(path):
    result = []
    for line in path.read_text().splitlines():
        if line.startswith('HTTP_COMPARE '):
            result.append(dict(field.split('=', 1) for field in line.split()[1:]))
    if not result:
        raise ValueError(f'No HTTP measurements in {path}')
    return result


def summarize(directory):
    cells = defaultdict(lambda: defaultdict(list))
    for kind in ['timing', 'allocations']:
        for row in rows(directory / (kind + '.log')):
            key = '/'.join(row[x] for x in ['socket', 'size', 'concurrency', 'pooled'])
            for field in (['seconds', 'p50', 'p95'] if kind == 'timing' else ['count', 'bytes']):
                cells[key][field].append(float(row[field]))
    return {key: {field: {'median': median(values), 'min': min(values), 'max': max(values), 'samples': len(values)}
                  for field, values in fields.items()} for key, fields in cells.items()}


def attribute_profile(directory):
    """perf uses CLOCK_REALTIME; compare with the recorded request-only windows."""
    windows = sorted(rows(directory / 'profile.log'), key=lambda row: float(row['start']))
    starts = [float(row['start']) for row in windows]
    leaf = defaultdict(Counter)
    inclusive = defaultdict(Counter)
    total = Counter()
    command = ['perf', 'script', '--ns', '-F', 'time,period,ip,sym,dso', '-i', str(directory / 'profile-process.perf.data')]
    stack = []
    current = None

    def finish():
        if current is None or not stack:
            return
        timestamp, period = current
        index = bisect_right(starts, timestamp) - 1
        if index < 0 or timestamp > float(windows[index]['end']):
            return
        mode = 'socket' if windows[index]['socket'] == 'true' else 'userspace'
        total[mode] += period
        leaf[mode][stack[0]] += period
        for symbol in set(stack):
            inclusive[mode][symbol] += period

    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    for line in process.stdout:
        match = re.match(r'^(\d+\.\d+):\s+(\d+)', line)
        if match:
            finish()
            current = (float(match[1]), int(match[2]))
            stack = []
        elif line.startswith('\t'):
            fields = line.strip().split(' ', 1)
            if len(fields) == 2:
                stack.append(fields[1].rsplit(' (', 1)[0])
    finish()
    error = process.stderr.read()
    if process.wait():
        raise RuntimeError(error)
    report = {}
    for mode, count in total.items():
        report[mode] = {'sampled_cpu_seconds': count / 1e9}
        for name, values in [('leaf', leaf[mode]), ('inclusive', inclusive[mode])]:
            selected = values.most_common(60)
            names = subprocess.check_output(['swift-demangle', '--compact'], input='\n'.join(symbol for symbol, _ in selected) + '\n', text=True).splitlines()
            report[mode][name] = [{'symbol': symbol, 'percent': value * 100 / count}
                                  for symbol, (_, value) in zip(names, selected)]
    if 'userspace' not in report:
        raise ValueError('No request-window CPU samples')
    (directory / 'profile-request-windows.json').write_text(json.dumps(report, indent=2) + '\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--products', type=Path, help='Built release product directory')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--baseline', type=Path)
    parser.add_argument('--analyze-only', action='store_true')
    parser.add_argument('--skip-profile', action='store_true')
    args = parser.parse_args()
    directory = args.output.resolve()
    if not args.analyze_only:
        directory.mkdir(parents=True, exist_ok=False)
        if args.products is None:
            parser.error('--products is required for capture')
        native = args.products / 'swift-tailscale-async-http-client-benchmarksPackageTests.xctest'
        runner = native if native.is_file() else args.products / 'HTTPPerformanceTests-test-runner'
        # Keep the capture's historical executable name and support retained
        # swiftbuild products as well as the current native SwiftPM runner.
        shutil.copy2(runner, directory / 'HTTPPerformanceTests-test-runner')
        if runner != native:
            shutil.copy2(args.products / 'HTTPPerformanceTests.so', directory / 'HTTPPerformanceTests.so')
        shutil.copy2(args.products / 'libMallocInterposerSwift.so', directory / 'libMallocInterposerSwift.so')
        shutil.copy2(Path(__file__).parent / 'Benchmarks/HTTPPerformanceTests/HTTPComparisonTests.swift', directory / 'HTTPComparisonTests.swift')
        command = [str(directory / 'HTTPPerformanceTests-test-runner'), '--testing-library', 'swift-testing', '--no-parallel', '--filter', 'HTTPComparisonTests']
        base = dict(os.environ, LD_LIBRARY_PATH=str(directory), SWIFT_TAILSCALE_HTTP_COMPARISON='1', SWIFT_TAILSCALE_HTTP_SAMPLES='5')
        modes = [('timing', {}), ('allocations', {'SWIFT_TAILSCALE_HTTP_ALLOCATIONS': '1', 'LD_PRELOAD': str(directory / 'libMallocInterposerSwift.so')})]
        if not args.skip_profile:
            modes.append(('profile', {'SWIFT_TAILSCALE_HTTP_SAMPLES': '15', 'SWIFT_TAILSCALE_BRIDGE_PROFILE': '1', 'SWIFT_TAILSCALE_HTTP_BYTES': '1048576'}))
        records = []
        for name, extra in modes:
            environment = dict(base, **extra)
            with (directory / (name + '.log')).open('w') as log:
                run_observed(command, environment, log, directory / (name + '-process.json'))
            records.append({'name': name, 'command': command, 'settings': {k: v for k, v in environment.items() if k.startswith(('SWIFT_TAILSCALE_', 'LD_'))}})
            (directory / 'commands.json').write_text(json.dumps(records, indent=2) + '\n')
            print(name + ': pass', flush=True)
    result = {'measurements': summarize(directory)}
    if args.baseline:
        baseline = summarize(args.baseline)
        result['baseline'] = str(args.baseline)
        result['change_percent'] = {key: {field: (value['median'] / baseline[key][field]['median'] - 1) * 100
                                        for field, value in fields.items()}
                                    for key, fields in result['measurements'].items()}
    (directory / 'summary.json').write_text(json.dumps(result, indent=2) + '\n')
    if not args.skip_profile and (directory / 'profile-process.perf.data').exists():
        attribute_profile(directory)


if __name__ == '__main__':
    main()
