// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(Network)
	import Foundation
	import Hummingbird
	import NIOCore
	import NIOSSL
	import Tailscale
	import TailscaleHTTPS
	import TailscaleHummingbird
	@_spi(AdapterSupport) import TailscaleProxy
	import TailscaleTestSupport
	import TailscaleURLSession
	import Testing

	// Apple URLSession sends `localhost` and loopback destinations directly, never
	// through a configured proxy. Tailnet requests use the fixture's `wrong.invalid`
	// alias; the OS-only service listens on a non-loopback host address.
	@Suite("Native URLSession through the managed proxy", .serialized, .timeLimit(.minutes(1)))
	struct URLSessionTests {
		@Test(
			"URLSession preserves the original destination through a per-session proxy",
			arguments: ProxyProtocol.allCases,
			[false, true]
		)
		func urlSession(
			protocolKind: ProxyProtocol,
			splitRouting: Bool
		) async throws(any Error) {
			try await ProxyFixture.withProxy(protocol: protocolKind) { node, proxy, address, loops in
				try await node.installProxyTestNames()
				let router = Router(context: PeerRequestContext.self)
				router.get("/probe") { _, _ in "native Apple route" }
				let server = try await HTTPServer(
					at: .init(address: node.ipv4Address(), port: 9044),
					handler: .init(responder: router.buildResponder())
				)
				try await withThrowingTaskGroup(of: Void.self) { group in
					defer { group.cancelAll() }
					let (ready, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
					defer { signal.finish() }
					group.addTask { try await server.run(node: node, on: loops) { _ in signal.yield(()) } }
					var readiness = ready.makeAsyncIterator()
					#expect(await readiness.next() != nil)
					let configuration = URLSessionConfiguration.ephemeral
					try configuration.useTailscaleProxy(
						#require(ProxyEndpoint(proxy: proxy, at: address)),
						matchingDomains: splitRouting ? ["wrong.invalid"] : []
					)
					configuration.timeoutIntervalForResource = 15
					let session = URLSession(configuration: configuration)
					defer { session.invalidateAndCancel() }
					let url = URL(string: "http://wrong.invalid:9044/probe")!
					let (bytes, response) = try await session.data(from: url)
					#expect(response.url == url)
					#expect((response as? HTTPURLResponse)?.statusCode == 200)
					#expect(String(decoding: bytes, as: UTF8.self) == "native Apple route")
				}
			}
		}

		@Test("A native TLS session rejects an untrusted fixture certificate", arguments: ProxyProtocol.allCases)
		func untrustedTLS(protocolKind: ProxyProtocol) async throws(any Error) {
			try await ProxyFixture.withProxy(protocol: protocolKind) { node, proxy, address, loops in
				try await node.installProxyTestNames()
				let certificate = try NIOSSLCertificate(bytes: Array(TLSFixtures.certificate.utf8), format: .pem)
				let key = try NIOSSLPrivateKey(bytes: Array(TLSFixtures.privateKey.utf8), format: .pem)
				let router = Router(context: PeerRequestContext.self)
				router.get("/") { _, _ in "must not arrive" }
				let server = try await HTTPServer(
					at: .init(address: node.ipv4Address(), port: 9048),
					handler: .init(
						responder: router.buildResponder(),
						transportSecurity: .custom(
							.makeServerConfiguration(
								certificateChain: [.certificate(certificate)],
								privateKey: .privateKey(key)
							)
						)
					)
				)
				try await withThrowingTaskGroup(of: Void.self) { services in
					defer { services.cancelAll() }
					let (ready, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
					services.addTask {
						defer { signal.finish() }
						try await server.run(node: node, on: loops) { _ in signal.yield(()) }
					}
					var readiness = ready.makeAsyncIterator()
					_ = try #require(await readiness.next())
					let configuration = URLSessionConfiguration.ephemeral
					try configuration.useTailscaleProxy(#require(ProxyEndpoint(proxy: proxy, at: address)))
					configuration.timeoutIntervalForResource = 10
					let session = URLSession(configuration: configuration)
					defer { session.invalidateAndCancel() }
					do {
						_ = try await session.data(from: URL(string: "https://wrong.invalid:9048/")!)
						Issue.record("Untrusted TLS succeeded")
					} catch {
						let error = try #require(error as? URLError)
						#expect([.serverCertificateUntrusted, .serverCertificateHasUnknownRoot].contains(error.code))
					}
				}
			}
		}
		@Test("Cancellation and session invalidation leave the shared proxy and node usable")
		func cancellation() async throws(any Error) {
			try await ProxyFixture.withProxy(protocol: .httpConnect) { node, proxy, address, loops in
				try await node.installProxyTestNames()
				let (entered, enteredSignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
				let (release, releaseSignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
				defer {
					enteredSignal.finish()
					releaseSignal.finish()
				}
				let router = Router(context: PeerRequestContext.self)
				router.get("/blocked") { _, _ in
					enteredSignal.yield(())
					var gate = release.makeAsyncIterator()
					_ = await gate.next()
					return "released"
				}
				router.get("/probe") { _, _ in "still running" }
				let server = try await HTTPServer(
					at: .init(address: node.ipv4Address(), port: 9045),
					handler: .init(responder: router.buildResponder())
				)
				try await withThrowingTaskGroup(of: Void.self) { servers in
					defer { servers.cancelAll() }
					let (ready, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
					servers.addTask {
						defer { signal.finish() }
						try await server.run(node: node, on: loops) { _ in signal.yield(()) }
					}
					var readiness = ready.makeAsyncIterator()
					_ = try #require(await readiness.next())
					let configuration = URLSessionConfiguration.ephemeral
					try configuration.useTailscaleProxy(#require(ProxyEndpoint(proxy: proxy, at: address)))
					configuration.timeoutIntervalForResource = 10
					let client = URLSession(configuration: configuration)
					defer { client.invalidateAndCancel() }
					do {
						try await withThrowingTaskGroup(of: Void.self) { requests in
							defer { requests.cancelAll() }
							requests.addTask {
								do {
									_ = try await text(client, path: "blocked")
									Issue.record("Cancelled request completed")
								} catch {
									#expect(error is CancellationError || (error as? URLError)?.code == .cancelled)
								}
							}
							var requestStarted = entered.makeAsyncIterator()
							_ = try #require(await requestStarted.next())
							requests.cancelAll()
							try await requests.waitForAll()
						}
						releaseSignal.finish()
						#expect(try await text(client, path: "probe") == "still running")
					} catch {
						releaseSignal.finish()

						throw error
					}
					client.invalidateAndCancel()
					let sibling = URLSession(configuration: configuration)
					defer { sibling.invalidateAndCancel() }
					#expect(try await text(sibling, path: "probe") == "still running")
				}
			}
		}

		// Apple also bypasses the proxy for loopback and the host's own interface
		// addresses when every destination is selected (captured on macOS 27.2), so a
		// local OS-only service cannot observe failover. allowFailover stays false in
		// the configuration tests; the Apple simulator validation covers rejection.
		@Test("Unmatched domains and host-local addresses use OS networking")
		func splitRouting() async throws(any Error) {
			try await ProxyFixture.withProxy(protocol: .httpConnect) { _, proxy, address, loops in
				let router = Router(context: PeerRequestContext.self)
				router.get("/") { _, _ in "OS-only service" }
				let responder = router.buildResponder()
				try await withThrowingTaskGroup(of: Void.self) { services in
					defer { services.cancelAll() }
					let (ready, signal) = AsyncStream<SocketAddress>.makeStream(bufferingPolicy: .bufferingOldest(1))
					let host = try #require(
						try System.enumerateDevices().lazy.compactMap { device -> String? in
							guard let address = device.address, case .v4 = address, let ip = address.ipAddress,
								!ip.hasPrefix("127.")
							else { return nil }
							return ip
						}.first
					)
					let application = Application(
						responder: responder,
						configuration: .init(address: .hostname(host, port: 0)),
						onServerRunning: { channel in
							if let bound = channel.localAddress { signal.yield(bound) }
						},
						eventLoopGroupProvider: .shared(loops)
					)
					services.addTask {
						defer { signal.finish() }
						try await application.run()
					}
					var readiness = ready.makeAsyncIterator()
					let bound = try #require(await readiness.next())
					let url = URL(string: "http://\(host):\(bound.port!)/")!
					for selectsAll in [false, true] {
						let configuration = URLSessionConfiguration.ephemeral
						try configuration.useTailscaleProxy(
							#require(ProxyEndpoint(proxy: proxy, at: address)),
							matchingDomains: selectsAll ? [] : ["wrong.invalid"]
						)
						configuration.timeoutIntervalForResource = 5
						let session = URLSession(configuration: configuration)
						defer { session.invalidateAndCancel() }
						let (data, _) = try await session.data(from: url)
						#expect(String(decoding: data, as: UTF8.self) == "OS-only service")
					}
				}
			}
		}

		private func text(
			_ session: URLSession,
			path: String
		) async throws(any Error) -> String {
			let (data, response) = try await session.data(from: URL(string: "http://wrong.invalid:9045/\(path)")!)
			#expect((response as? HTTPURLResponse)?.statusCode == 200)
			return String(decoding: data, as: UTF8.self)
		}
	}
#endif
