// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

public import AsyncHTTPClient
public import NIOCore
@_spi(AdapterSupport) public import TailscaleProxy

extension HTTPClient.Configuration.Proxy {
	/// Plug a bound tailnet endpoint into an ordinary HTTPClient configuration.
	/// The caller owns proxy/node lifetime; the HTTPClient keeps its normal API.
	public static func tailscale(_ endpoint: ProxyEndpoint) throws(HTTPClientProxyError) -> Self {
		guard endpoint.protocolKind == .httpConnect else { throw .requiresHTTPConnect }
		return .server(
			host: endpoint.host,
			port: endpoint.port,
			authorization: .basic(username: endpoint.credentials.username, password: endpoint.credentials.password)
		)
	}

	/// Configure ordinary AHC HTTP/HTTPS requests through a running tailnet proxy.
	/// Pass the address supplied by `LocalProxy.run`'s readiness callback. Keep
	/// the proxy alive until all clients using this configuration have shut down.
	/// The client retains its normal pooling, streaming and TLS behavior; the
	/// proxy resolves destination names through its independently owned node.
	public static func tailscale(
		_ proxy: LocalProxy,
		at address: SocketAddress
	) throws(HTTPClientProxyError) -> Self {
		guard proxy.protocolKind == .httpConnect else { throw .requiresHTTPConnect }
		guard let endpoint = ProxyEndpoint(proxy: proxy, at: address) else { throw .invalidListener }
		return try .tailscale(endpoint)
	}
}
