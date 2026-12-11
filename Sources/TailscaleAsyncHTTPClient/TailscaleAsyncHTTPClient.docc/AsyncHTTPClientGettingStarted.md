# Getting started with AsyncHTTPClient

Point an ordinary `HTTPClient` at the local proxy and keep using AsyncHTTPClient's own API for everything else.

## Overview

AsyncHTTPClient (AHC) supports authenticated HTTP CONNECT proxies but has no supported hook for a custom TCP dialer. This product turns a running `TailscaleProxy` `LocalProxy` endpoint into AHC's own `HTTPClient.Configuration.Proxy`. AHC then opens a loopback connection to the proxy, which forwards opaque bytes through the node's userspace TCP. `http://` and `https://` requests keep their original URL, Host header, TLS SNI and certificate validation; TLS runs between AHC and the destination server.

Select the `TailscaleAsyncHTTPClient` product from `swift-tailscale-async-http-client`. Repository validation uses the reviewed AHC 1.37.0 and NIO 2.106.0 pins. The package supports Linux and Apple 26 platforms. Hummingbird and the benchmark tooling are not dependencies.

## Send a request

```swift
import AsyncHTTPClient
import TailscaleAsyncHTTPClient
import TailscaleProxy

let proxy = LocalProxy(protocol: .httpConnect)
// Run `proxy.run(node:on:)` in a caller-owned child task, then:
let endpoint = try await proxy.endpoint
let client = HTTPClient(
    eventLoopGroupProvider: .shared(eventLoops),
    configuration: HTTPClient.Configuration(proxy: try .tailscale(endpoint))
)
let response = try await client.execute(
    HTTPClientRequest(url: "http://hummingbird-example:8080/index.html"),
    timeout: .seconds(30)
)
let body = try await response.body.collect(upTo: 1_048_576)
// On success and failure, await client.shutdown() before stopping the proxy.
```

`HTTPClient.Configuration.Proxy.tailscale(_:)` takes a bound endpoint. The lower-level `tailscale(_:at:)` takes the proxy and the address passed to its `onListening` callback. Both throw ``HTTPClientProxyError`` before any credentials are installed:

| Error | Cause |
| --- | --- |
| ``HTTPClientProxyError/requiresHTTPConnect`` | The proxy is SOCKS5; AHC does not support authenticated SOCKS |
| ``HTTPClientProxyError/invalidListener`` | The address is not a bound IPv4 or IPv6 loopback endpoint, for example port zero or a Unix socket |

Use the returned proxy alongside your normal TLS, timeout, redirect, pooling and decompression settings; AHC owns all of them. Redirected requests use the same proxy. Do not change the returned proxy's address or authorization, or override name routing, if you rely on this configuration.

## Ownership

The application owns the node, the proxy, the event-loop group and every client. Run the node and the proxy as child tasks. The proxy needs a NIOPosix-compatible group such as `MultiThreadedEventLoopGroup`, which AHC can share. Several independently owned clients can use one proxy and node, and shutting down one client leaves the others running. When an application scope ends, shut down the clients, then the proxy, then the node and the event loops. A new proxy instance has new credentials, so rebuild client configurations after a restart. See <doc:/documentation/TailscaleProxy/ProxyGettingStarted> for enrollment and the proxy's lifetime.

The package's ``HTTPClientService`` wrapper shuts down an already-created client as part of a `ServiceGroup`; keep using the original client reference. The node and proxy remain separate services.

## Scope

Destination names resolve through the node, with no fallback to the host network. Public Internet access through an exit node is outside this scope, and other AHC transports such as Unix-domain URL schemes do not use the tailnet. Proxy credentials only authorize local access to the proxy; each node's enrollment and your service's own authentication are separate.

## Reference behavior

Reference difference **HC1**. Go's `tsnet.Server.HTTPClient` injects the node's dialer into Go's HTTP transport. The reviewed AHC release has no supported equivalent hook, so Swift clients reach the node through the authenticated loopback proxy instead; `TailscaleURLSession` follows the same design for URLSession. The Rust reference has no managed proxy or HTTP client adapter to follow. This is an integration choice imposed by the client APIs, not a limitation of Swift.
