"""The managed-proxy live interop scenario: this adapter's AsyncHTTPClient Fetch tests through the core's
managed proxy against a pinned Go HTTP/HTTPS peer, over direct and forced-DERP paths.

It uses the core's Headscale fixture and harness (swift-tailscale/scripts/interop). The core's live.py
registers it when SWIFT_TAILSCALE_INTEROP_SCENARIOS lists this file, as `make interop` does:

    make interop SCENARIO=managed-proxy ARGS='--runner <ClientExampleTests runner> --output <new directory>'

Build the runner with `swift build --package-path Validation/AsyncHTTPClientFetch --build-tests`.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess

from harness import ROOT, callback, free_port, hash_runner_libraries, one_test_passed, option, scenario
import gvisor_reference
import scenarios_tailnet
from scenarios_tailnet import go_build_info, sha256
import tailnet_fixture as fixture

ADAPTER = Path(__file__).resolve().parents[1]


@scenario('managed-proxy', 'Managed proxy with AsyncHTTPClient (ProxyNativeTests) against a Go HTTP/HTTPS peer',
          replaces='interop-managed-proxy.py', requires=('docker or sudo -n docker', 'openssl', 'curl'),
          options=[option('--runner', type=Path, required=True, help='the built ClientExampleTests runner'),
                   option('--output', type=Path, help='a new or empty directory inside .build'),
                   option('--scenario', action='append', choices=['direct', 'relay'],
                          help='repeatable; default: direct, relay')],
          check=lambda args, error: (args.runner.is_file() or
                                     error('--runner must name the built ClientExampleTests runner')))
def managed_proxy(run):
    args = run.args
    output = run.output(args.output, 'managed-proxy-')
    print(f'Proxy artifacts: {output}', flush=True)
    go = run.go()
    env = fixture.go_build_environment()
    run.peer_and_relay(go, output, 'proxy-http', 'proxy-http', env)
    run.live()
    runner = args.runner.resolve()
    artifacts = [runner, output / 'proxy-http', output / 'derper', *hash_runner_libraries(args.runner)]
    (output / 'provenance.json').write_text(json.dumps({
        'sha256': {str(path): sha256(path) for path in artifacts},
        'swift_toolchain': subprocess.check_output(['swift', '--version'], text=True),
        'resolved_sha256': {os.path.relpath(path, ROOT): sha256(path) for path in [
            ROOT / 'Package.resolved', ADAPTER / 'Validation/AsyncHTTPClientFetch/Package.resolved']},
        'gvisor_recovery': gvisor_reference.provenance(go),
        'go_build_info': go_build_info(go, output, ['proxy-http', 'derper'], env),
    }, indent=2) + '\n')
    for name in args.scenario or ['direct', 'relay']:
        environment = scenarios_tailnet.fixture_environment(env, 'managed-proxy', SWIFT_TAILSCALE_PROXY_RUNNER=str(runner),
                                          SWIFT_TAILSCALE_PROXY_OUTPUT=str(output),
                                          SWIFT_TAILSCALE_PROXY_SCENARIO=name,
                                          SWIFT_TAILSCALE_CORE_API_RELAY_PORT=str(free_port()))
        with (output / f'{name}-fixture.log').open('w') as log:
            fixture.run_control_map(environment, log)
        print((output / f'{name}-result.json').read_text(), flush=True)


@callback('managed-proxy')
def managed_proxy_fixture(fixture_path, control_port):
    work = fixture.fixture_directory(fixture_path)
    output = Path(os.environ['SWIFT_TAILSCALE_PROXY_OUTPUT'])
    name = os.environ['SWIFT_TAILSCALE_PROXY_SCENARIO']
    port = os.environ['SWIFT_TAILSCALE_CORE_API_RELAY_PORT']
    directory = work / 'proxy'
    directory.mkdir()
    fixture.install_relay_certificate(work)
    with (output / f'{name}-certificate.log').open('w') as log:
        fixture.issue_certificate(work, directory, 'go-proxy.registration.test', log)
    env = fixture.relay_environment(work, name)
    processes = []
    try:
        with (output / f'{name}-relay.log').open('w') as relay_log, (output / f'{name}-go.log').open('w') as go_log:
            relay = subprocess.Popen(fixture.derper_command(output / 'derper', f'127.0.0.1:{port}', work,
                                                            directory / 'derper.json'),
                                     env=env, stdout=relay_log, stderr=relay_log)
            processes.append(relay)
            peer = subprocess.Popen([str(output / 'proxy-http'), str(directory), f'https://localhost:{control_port}/',
                                     str(work / 'auth.key'), name], env=env, stdout=go_log, stderr=go_log)
            processes.append(peer)
            fixture.wait_for(lambda: (directory / 'go-ready.json').exists(), processes)
            env.update(SWIFT_TAILSCALE_PROXY_DIR=str(directory),
                       SWIFT_TAILSCALE_PROXY_CONTROL=f'https://localhost:{control_port}/',
                       SWIFT_TAILSCALE_PROXY_CA=str(work / 'ca.pem'), SWIFT_TAILSCALE_PROXY_AUTH=str(work / 'auth.key'))
            with (output / f'{name}-swift.log').open('w') as log:
                subprocess.run([os.environ['SWIFT_TAILSCALE_PROXY_RUNNER'], '--testing-library', 'swift-testing',
                                '--filter', 'ProxyNativeTests', '--no-parallel'],
                               env=env, stdout=log, stderr=log, check=True, timeout=175)
            if not one_test_passed((output / f'{name}-swift.log').read_text()):
                raise RuntimeError('Expected one enabled passing native proxy test')
            peer.wait(timeout=10)
            if peer.returncode:
                raise RuntimeError(f'Go peer exited {peer.returncode}')
            result = json.loads((directory / 'go-result.json').read_text())
            if result != {'path': name, 'families': 2, 'http': True, 'https': True}:
                raise RuntimeError(f'Incomplete acceptance: {result}')
            (output / f'{name}-result.json').write_text(json.dumps(result, indent=2) + '\n')
    finally:
        for process in reversed(processes):
            fixture.stop(process)
        shutil.rmtree(directory / 'go-state', ignore_errors=True)
        for secret in [directory / 'proxy.key', directory / 'derper.json', work / 'localhost.key']:
            secret.unlink(missing_ok=True)
