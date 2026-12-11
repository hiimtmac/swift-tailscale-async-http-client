# Fetch the Hummingbird example over a tailnet

This package contains one public-API executable, `fetch`, and proxy/adapter/Go-peer checks. It has no Hummingbird dependency. The server is built independently from its own package; shared client/server probes and measurements live in [`Benchmarks`](../../Benchmarks). No external validation package is required.

First start the server from this package's root:

```sh
swift run --package-path ../swift-tailscale-hummingbird/Validation/HummingbirdHello Hello
```

Then, in another terminal, run the client:

```sh
swift run --package-path Validation/AsyncHTTPClientFetch fetch tailnet \
  http://hummingbird-example:8080/index.html
```

Follow the login URL printed by each example. Each process has its own ephemeral node identity on the same tailnet. For unattended client enrollment, pass `--auth-key-file /path/to/key.txt` or `--auth-key <key>` to `fetch tailnet`. Use `--control-url https://headscale.example/` for a trusted Headscale service and `--hostname my-client` to select the client node's name. The Fetch executable does not read `TS_AUTHKEY` or `TS_CONTROL_URL`. Hello retains its existing server configuration; see its [guide](../../../swift-tailscale-hummingbird/Validation/HummingbirdHello).

Tailnet policy must allow TCP 8080. Use the server's printed numeric address or full MagicDNS name if a short name is unavailable or ambiguous. See the [shared command reference](../../../swift-tailscale/Validation/HTTP/README.md#client-commands) for defaults and limits.

The application group owns a node and loopback CONNECT proxy. After authorization and address readiness, `TailnetRequests` injects the bound endpoint into an ordinary HTTPClient configuration and constructs the client. `HTTPRequests` uses ordinary AHC methods to fetch the original URL and print up to 1 MiB. An optional service owns pool shutdown; request work and the pool finish before the outer group closes the proxy/event loops and node. The server keeps serving. Neither example requires an installed Tailscale daemon or changes host routing/DNS. Service Lifecycle is an example composition choice, not an adapter requirement; see [ordinary client configuration](../../../swift-tailscale-service-lifecycle/Sources/TailscaleServiceLifecycle/TailscaleServiceLifecycle.docc/ServiceLifecycleGettingStarted.md#configure-ordinary-clients).

## Reproducible checks

From this package's root, run one build or test at a time:

```sh
swift test --package-path Validation/AsyncHTTPClientFetch \
  --no-parallel --disable-xctest
python3 ../swift-tailscale/scripts/test-tsan.py --package-path Validation/AsyncHTTPClientFetch
```

The core proxy suite runs as an external consumer in the core package's [`Validation/ProxyConsumer`](../../../swift-tailscale/Validation/ProxyConsumer/README.md); this package keeps its own `ProxyFixture` copy for `ProxyNativeTests`. The externally enabled `ProxyNativeTests` runs against the pinned Go peer through the existing disposable Headscale fixture using the swift-tailscale monorepo's `scripts/interop.py run managed-proxy`, run from the workspace root.

Build Hello from `../swift-tailscale-hummingbird/Validation/HummingbirdHello` and Fetch from this package. Run those independent executables against disposable identities from the swift-tailscale monorepo workspace, where both adapters sit beside the core:

```sh
python3 scripts/interop.py run http-examples \
  --server <hello-binary-directory>/Hello --client <fetch-binary-directory>/fetch \
  --output .build/http-examples-new-capture
```

This Linux fixture uses the repository's existing private trust-store mount helper and drops root before executing either example. It leaves host trust, routing and DNS unchanged. The runner requires an empty output directory and retains hashes, logs and results. It checks numeric and MagicDNS requests plus normal client exit, plus a deliberate 404 whose original error survives joined ServiceGroup shutdown. The server must exit normally after SIGTERM and joined listener/node cleanup. Direct/DERP path classification belongs to the separate Go-peer acceptance run.

Native URLSession and WebKit probes live in the [benchmark package](../../Benchmarks) and need a macOS host; Linux FoundationNetworking cannot install the native session proxy.

For ordinary OS networking, run `Hello --socket` and `fetch direct http://127.0.0.1:8080/index.html`. Both executables stay independent.

Bounded workload options are `--requests N` (1–10,000), `--concurrency N` (1–64), `--fresh` (one use per connection), and `--bytes N` (1–1,048,576). For example:

```sh
swift run --package-path Validation/AsyncHTTPClientFetch fetch tailnet \
  --requests 8 --concurrency 4 --bytes 1048576 \
  http://hummingbird-example:8080/bytes/1048576
```

The client streams and validates every byte, warms connections before timing, and prints batch time and request p50/p95. `interop.py run http-examples --workloads` alternates ordinary socket and embedded-node measurements using these same executables. It records the embedded path as unclassified; observed direct/DERP acceptance remains in the Go-peer runner. Allocator and sampled CPU work belongs in the separate [benchmark package](../../Benchmarks).
