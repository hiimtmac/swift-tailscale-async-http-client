// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import AsyncHTTPClient
import NIOCore
import TailscaleAsyncHTTPClient
@_spi(AdapterSupport) import TailscaleProxy
import Testing

@Suite("AHC tailnet proxy configuration")
struct ProxyConfigurationTests {
	@Test("Both loopback families retain generated authentication", arguments: ["127.0.0.1", "::1"])
	func loopback(host: String) throws(any Error) {
		let proxy = LocalProxy(protocol: .httpConnect)
		let address = try SocketAddress(ipAddress: host, port: 23456)
		let configured = try HTTPClient.Configuration.Proxy.tailscale(proxy, at: address)
		#expect(configured.host == host)
		#expect(configured.port == 23456)
		#expect(
			configured.authorization
				== .basic(username: proxy.credentials.username, password: proxy.credentials.password)
		)
	}

	@Test("AHC's unsupported authenticated SOCKS mode is rejected")
	func socks() throws(any Error) {
		let proxy = LocalProxy(protocol: .socks5)
		let address = try SocketAddress(ipAddress: "127.0.0.1", port: 23456)
		#expect(throws: HTTPClientProxyError.requiresHTTPConnect) {
			try HTTPClient.Configuration.Proxy.tailscale(proxy, at: address)
		}
	}

	@Test(
		"Credentials cannot be configured for a non-loopback endpoint",
		arguments: ["0.0.0.0", "100.64.0.1", "::", "fd7a:115c:a1e0::1"]
	)
	func remote(host: String) throws(any Error) {
		let proxy = LocalProxy(protocol: .httpConnect)
		let address = try SocketAddress(ipAddress: host, port: 23456)
		#expect(throws: HTTPClientProxyError.invalidListener) {
			try HTTPClient.Configuration.Proxy.tailscale(proxy, at: address)
		}
	}

	@Test("Use the bound listener address, never an unassigned port or Unix socket")
	func unbound() throws(any Error) {
		let proxy = LocalProxy(protocol: .httpConnect)
		for address in try [
			SocketAddress(ipAddress: "127.0.0.1", port: 0),
			SocketAddress(unixDomainSocketPath: "/tmp/proxy"),
		] {
			#expect(throws: HTTPClientProxyError.invalidListener) {
				try HTTPClient.Configuration.Proxy.tailscale(proxy, at: address)
			}
		}
	}
}
