// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import AsyncHTTPClient
import Hummingbird
import NIOCore
import NIOHTTP1
import Tailscale
import TailscaleAsyncHTTPClient
import TailscaleHummingbird
@_spi(AdapterSupport) import TailscaleProxy
import Testing

@Suite("Public AHC adapter lifetime", .timeLimit(.minutes(1)))
struct ClientLifecycleTests {
	@Test("AHC owns pooling and honors maximum uses", arguments: [false, true])
	func pooling(replaceConnection: Bool) async throws(any Error) {
		try await ProxyFixture.withProxy(protocol: .httpConnect) { node, proxy, address, loops in
			try await node.installProxyTestNames()
			let router = Router(context: PeerRequestContext.self)
			router.get("/peer") { _, context in "\(context.remoteAddress?.port ?? 0)" }
			let server = try await HTTPServer(
				at: .init(address: node.ipv4Address(), port: 9045),
				handler: .init(responder: router.buildResponder())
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
				var configuration = try HTTPClient.Configuration(proxy: .tailscale(proxy, at: address))
				if replaceConnection { configuration.maximumUsesPerConnection = 1 }
				let client = HTTPClient(eventLoopGroupProvider: .shared(loops), configuration: configuration)
				do {
					var ports: [String] = []
					for _ in 0..<2 {
						try await ports.append(text(client, path: "peer"))
					}
					#expect(ports.allSatisfy { $0 != "0" })
					#expect((ports[0] != ports[1]) == replaceConnection)
				} catch {
					do {
						try await client.shutdown()
					} catch {
						Issue.record(error)
					}
					throw error
				}
				try await client.shutdown()
			}
		}
	}

	@Test("Cancelling a pending request leaves the client, proxy and node usable")
	func cancellation() async throws(any Error) {
		try await ProxyFixture.withProxy(protocol: .httpConnect) { node, proxy, address, loops in
			try await node.installProxyTestNames()
			let (entered, enteredSignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
			let (release, releaseSignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
			defer { enteredSignal.finish(); releaseSignal.finish() }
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
				let client = try HTTPClient(
					eventLoopGroupProvider: .shared(loops),
					configuration: .init(proxy: .tailscale(proxy, at: address))
				)
				do {
					try await withThrowingTaskGroup(of: Void.self) { requests in
						defer { requests.cancelAll() }
						requests.addTask {
							do {
								_ = try await text(client, path: "blocked")
								Issue.record("Cancelled request completed")
							} catch {
								#expect(error is CancellationError || (error as? HTTPClientError) == .cancelled)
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
					do {
						try await client.shutdown()
					} catch {
						Issue.record(error)
					}
					throw error
				}
				try await client.shutdown()
			}
		}
	}

	private func text(
		_ client: HTTPClient,
		path: String
	) async throws(any Error) -> String {
		let response = try await client.execute(
			HTTPClientRequest(url: "http://localhost:9045/\(path)"),
			timeout: .seconds(5)
		)
		#expect(response.status == .ok)
		let body = try await response.body.collect(upTo: 4096)
		return String(decoding: body.readableBytesView, as: UTF8.self)
	}
}
