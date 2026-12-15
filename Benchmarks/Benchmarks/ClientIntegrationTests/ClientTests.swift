// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import AsyncHTTPClient
import Hummingbird
import NIOCore
import NIOHTTP1
import NIOSSL
import TailscaleAsyncHTTPClient
import TailscaleHTTPS
import TailscaleHummingbird
import TailscaleTestSupport
import Testing

@testable import Tailscale
@_spi(AdapterSupport) @testable import TailscaleProxy
@Suite("Authenticated AHC through the managed proxy", .timeLimit(.minutes(1)))
struct ClientTests {
	@Test(
		"Original URLs, embedded resolution and client-side TLS checks",
		arguments: ["http", "https", "wrong-host", "untrusted"]
	)
	func request(mode: String) async throws(any Error) {
		try await ProxyFixture.withProxy(protocol: .httpConnect) { node, proxy, address, loops in
			try await node.installProxyTestNames()
			let certificate = try NIOSSLCertificate(bytes: Array(TLSFixtures.certificate.utf8), format: .pem)
			let key = try NIOSSLPrivateKey(bytes: Array(TLSFixtures.privateKey.utf8), format: .pem)
			let serverTLS = TLSConfiguration.makeServerConfiguration(
				certificateChain: [.certificate(certificate)],
				privateKey: .privateKey(key)
			)
			let trusted = mode == "http" || mode == "https"
			let router = Router(context: PeerRequestContext.self)
			router.get("/probe") { request, _ in
				#expect(request.head.authority == "localhost:9043")
				return "stage17-fixture"
			}
			let endpoint = try await SocketEndpoint(address: node.ipv4Address(), port: 9043)
			let server = TailnetApplication(
				at: endpoint,
				responder: router.buildResponder(),
				transportSecurity: mode == "http" ? .plaintext : .custom(serverTLS)
			)
			try await withThrowingTaskGroup(of: Void.self) { group in
				defer { group.cancelAll() }
				let (ready, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
				group.addTask {
					defer { signal.finish() }
					try await server.run(node: node, on: loops) { _ in signal.yield(()) }
				}
				var readiness = ready.makeAsyncIterator()
				_ = try #require(await readiness.next())
				var tls = TLSConfiguration.makeClientConfiguration()
				if mode != "untrusted" {
					let ca = try NIOSSLCertificate(bytes: Array(TLSFixtures.ca.utf8), format: .pem)
					tls.trustRoots = .certificates([ca])
				}
				var configuration = try HTTPClient.Configuration(
					tlsConfiguration: tls,
					proxy: .tailscale(proxy, at: address)
				)
				// Rejection tests exercise one TLS handshake, without AHC's default
				// background establishment retries.
				if !trusted { configuration.connectionPool.retryConnectionEstablishment = false }
				let client = HTTPClient(eventLoopGroupProvider: .shared(loops), configuration: configuration)
				do {
					let host = mode == "wrong-host" ? "wrong.invalid" : "localhost"
					let scheme = mode == "http" ? "http" : "https"
					let response = try await client.execute(
						HTTPClientRequest(url: "\(scheme)://\(host):9043/probe"),
						timeout: .seconds(10)
					)
					let body = try await response.body.collect(upTo: 4096)
					#expect(trusted)
					#expect(response.status == .ok)
					#expect(String(decoding: body.readableBytesView, as: UTF8.self) == "stage17-fixture")
				} catch {
					if trusted {
						do {
							try await client.shutdown()
						} catch {
							Issue.record(error)
						}
						throw error
					}
					#expect(
						String(describing: error).lowercased().contains("ssl")
							|| String(describing: error).lowercased().contains("certificate")
					)
				}
				try await client.shutdown()
				group.cancelAll()
				try await group.waitForAll()
			}
		}
	}
}
