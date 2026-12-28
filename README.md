# swift-tailscale-async-http-client

[![Swift version compatibility](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fhiimtmac%2Fswift-tailscale-async-http-client%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/hiimtmac/swift-tailscale-async-http-client)
[![Platform compatibility](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fhiimtmac%2Fswift-tailscale-async-http-client%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/hiimtmac/swift-tailscale-async-http-client)

Route ordinary AsyncHTTPClient requests through a node’s authenticated CONNECT proxy. [Getting started](Sources/TailscaleAsyncHTTPClient/TailscaleAsyncHTTPClient.docc/AsyncHTTPClientGettingStarted.md).

## Add the dependency

```swift
.package(url: "https://github.com/hiimtmac/swift-tailscale-async-http-client.git", .upToNextMinor(from: "0.1.0")),
```

## At a glance

AsyncHTTPClient's README request, sent to a tailnet peer instead of the internet. The request and response code stay as they are; the client gets a proxy configuration that routes through an embedded node. Set `TS_AUTHKEY` to an [auth key](https://login.tailscale.com/admin/settings/keys) and run it. The URL is the Hummingbird or Vapor adapter's `hello` example.

```diff
 import AsyncHTTPClient
+import Tailscale
+import TailscaleAsyncHTTPClient
+import TailscaleProxy
+
+let node = try TailscaleNode(authKey: NodeConfiguration.authKey())
+async let _ = node.run()
+let proxy = LocalProxy(protocol: .httpConnect)
+async let _ = proxy.run(node: node)
+let client = HTTPClient(configuration: .init(proxy: try .tailscale(await proxy.endpoint)))

-let request = HTTPClientRequest(url: "https://apple.com/")
-let response = try await HTTPClient.shared.execute(request, timeout: .seconds(30))
+let request = HTTPClientRequest(url: "http://hello:8080/hello")
+let response = try await client.execute(request, timeout: .seconds(30))
 print("HTTP head", response)
```

This is the shortest path, with no error handling or shutdown. A real client must be shut down before the proxy stops; [getting started](Sources/TailscaleAsyncHTTPClient/TailscaleAsyncHTTPClient.docc/AsyncHTTPClientGettingStarted.md) covers ownership and errors.
