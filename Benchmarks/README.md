# AHC HTTP measurements

This standalone example package measures ordinary AHC HTTP requests through the public adapter, authenticated proxy, userspace TCP and Hummingbird. It compares connection reuse with one connection per request. Each sample warms once and then streams four exact 1 MiB responses, checking every byte. It alternates mode order and records whole-process allocation counters with a positive control.

This is a local userspace fixture. It does not measure real WireGuard, NAT or DERP costs, isolate proxy overhead from the rest of the stack, or establish Rust/Go parity. The core node's throughput over real WireGuard paths is summarized in the core [performance notes](../../swift-tailscale/docs/PERFORMANCE.md). Timing includes payload checks.

The production adapter target has no benchmark dependency. This example selects the reviewed Benchmark 1.39.1 framework independently of the separate `Benchmarks/` component package. From this package's root, run one build or test at a time (`--jobs N` limits build memory):

```sh
SWIFT_TAILSCALE_AHC_VALIDATE=1 swift test \
  --package-path Benchmarks \
  --no-parallel --configuration release --disable-xctest
```

For allocation measurements, run the built `swift-tailscale-async-http-client-benchmarksPackageTests.xctest` with its adjacent `libMallocInterposerSwift.so` in `LD_PRELOAD`, and set `SWIFT_TAILSCALE_AHC_MEASURE=1`. `SWIFT_TAILSCALE_AHC_SAMPLES` defaults to three and accepts 1–30. Pass `--testing-library swift-testing --no-parallel --filter HTTPPerformanceTests`. The allocator control must pass. Never preload the interposer during sanitizer validation. Ordinary runs skip the diagnostic unless explicitly enabled.

On Linux arm64 with a Swift 6.4.1 release build, three samples per mode gave:

| Connection policy | Median time (range), ms | Median allocations (range) | Median cumulative allocated bytes |
| --- | ---: | ---: | ---: |
| Pooled | 120.004 (119.634–129.759) | 39,896 (39,091–40,863) | 21,653,559 |
| One request per connection | 125.035 (124.387–125.160) | 50,492 (49,036–50,585) | 24,394,069 |

Pooling uses fewer allocations; the overlapping time ranges do not establish a repeatable speed advantage. Allocated bytes are cumulative allocation traffic, not peak resident memory. There is no matching Rust managed-proxy workload, so these are neither a Rust/Go comparison nor an isolated proxy baseline.

## Matched OS control and profiling

`HTTPComparisonTests` compares ordinary Hummingbird OS-loopback HTTP against Hummingbird over userspace TCP, the managed proxy and AHC. Both use the same route body, sizes (256 B and 1 MiB), pooling policy and concurrency (1 and 4), with warmup excluded and every byte validated. The ordinary Application also supplies its normal headers/hooks. This is a comparison of complete paths, not an isolated measurement of proxy cost. Per-request p50/p95 and batch elapsed time are separate.

Build with `SWIFT_TAILSCALE_HTTP_COMPARISON=1`, `--configuration release`, and `--filter HTTPComparisonTests`. Then on Linux capture five timing and allocation samples and fifteen large-response CPU-profile samples:

```sh
python3 Benchmarks/profile.py \
  --products <release-product-directory> --output .build/http-capture-new
```

The helper freezes its runner/library, records commands and process CPU/RSS, checks the allocator positive control, and attributes sampled CPU stacks only to the recorded request windows. Allocation hooks are off during CPU profiling. `--baseline <earlier-capture>` reports differences without changing guards; `--analyze-only` reprocesses existing evidence. CPU profile percentages are inclusive and overlap. Short OS requests are underrepresented at 999 Hz.

`ClientIntegrationTests` retains real HTTP/TLS, pooling, cancellation and native Apple probes. This package owns their Hummingbird and benchmark dependencies. Neither production client library nor either Fetch example gains a Hummingbird or benchmark dependency.

The native URLSession probes need a macOS host; Linux FoundationNetworking cannot install the native session proxy, so a Linux URLSession result is not tailnet acceptance. The WebKit probe needs a logged-in macOS GUI session.
