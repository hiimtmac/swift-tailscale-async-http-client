// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import AsyncHTTPClient
import NIOCore
import ServiceLifecycle
@_spi(TestSupport) import Tailscale
import TailscaleAsyncHTTPClient
@_spi(AdapterSupport) import TailscaleProxy
import TailscaleServiceLifecycle
import Testing

@Suite("AHC client service ownership", .timeLimit(.minutes(1)))
struct ClientServiceTests {
	@Test("Ordinary AHC requests retain failures while their service closes the pool")
	func clientFailure() async throws(any Error) {
		let client = HTTPClient()
		let service = HTTPClientService(client)
		await #expect(throws: ProbeError.injected) {
			try await ServiceGroup.runUntilComplete(services: [
				service,
				ClosureService { throw ProbeError.injected },
			])
		}
		await #expect(throws: HTTPClientError.alreadyShutdown) {
			_ = try await client.execute(HTTPClientRequest(url: "http://127.0.0.1:1"), timeout: .seconds(1))
		}
		try await service.shutdown()
	}

	@Test("An AHC owner closes its supplied client even before run")
	func clientShutdown() async throws(any Error) {
		let client = HTTPClient()
		let service = HTTPClientService(client)
		try await service.shutdown()
		await #expect(throws: HTTPClientError.alreadyShutdown) {
			_ = try await client.execute(HTTPClientRequest(url: "http://127.0.0.1:1"), timeout: .seconds(1))
		}
		await #expect(throws: LifecycleError.stopped) { try await service.run() }
	}

	@Test("One managed endpoint configures an ordinary authenticated AHC client")
	func endpointConfiguration() async throws(any Error) {
		let node = try TailscaleNode()
		let service = ProxyService(node: node)
		try await ServiceGroup.runUntilComplete(services: [
			service,
			ClosureService {
				let endpoint = try await service.endpoint
				let configuration = try HTTPClient.Configuration.Proxy.tailscale(endpoint)
				#expect(configuration.host == endpoint.host)
				#expect(configuration.port == endpoint.port)
				#expect(
					configuration.authorization
						== .basic(
							username: endpoint.credentials.username,
							password: endpoint.credentials.password
						)
				)
			},
		])
		#expect(await node.state.phase == .idle)
		await #expect(throws: LifecycleError.stopped) { try await service.endpoint }
	}
}
