// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import AsyncHTTPClient
import Benchmark
import Hummingbird
import MallocInterposerSwift
import NIOCore
import NIOHTTP1
import PlatformFoundation
import Tailscale
import TailscaleAsyncHTTPClient
import TailscaleHummingbird
@_spi(AdapterSupport) import TailscaleProxy
import Testing

@Suite("AHC proxy HTTP measurements", .serialized, .timeLimit(.minutes(2)))
struct HTTPPerformanceTests {
	@Test(
		.enabled(
			if: ProcessInfo.processInfo.environment["SWIFT_TAILSCALE_AHC_MEASURE"] == "1"
				|| ProcessInfo.processInfo.environment["SWIFT_TAILSCALE_AHC_VALIDATE"] == "1"
		)
	)
	func requests() async throws(any Error) {
		let environment = ProcessInfo.processInfo.environment
		let allocations = environment["SWIFT_TAILSCALE_AHC_MEASURE"] == "1"
		let samples = try #require(Int(environment["SWIFT_TAILSCALE_AHC_SAMPLES"] ?? (allocations ? "3" : "1")))
		#expect(samples > 0 && samples <= 30)
		guard samples > 0, samples <= 30 else { return }
		if allocations {
			MallocInterposerSwift.initialize()
			MallocInterposerSwift.hook()
			let control = Array(repeating: UInt8(17), count: 65_536)
			blackHole(control)
			MallocInterposerSwift.unhook()
			let positive = MallocInterposerSwift.getStatistics()
			#expect(positive.mallocCount > 0 && positive.mallocBytesCount >= 65_536)
			print("AHC_CONTROL count=\(positive.mallocCount) bytes=\(positive.mallocBytesCount)")
		}
		for sample in 0..<samples {
			for pooled in sample.isMultiple(of: 2) ? [true, false] : [false, true] {
				try await measure(pooled: pooled, sample: sample, allocations: allocations, clock: ContinuousClock())
			}
		}
	}

	private func measure(
		pooled: Bool,
		sample: Int,
		allocations: Bool,
		clock: some Clock<Duration>
	) async throws(any Error) {
		try await ProxyFixture.withProxy(protocol: .httpConnect) { node, proxy, address, loops in
			try await node.installProxyTestNames()
			let router = Router(context: PeerRequestContext.self)
			router.get("/") { _, _ in
				Response(
					status: .ok,
					body: .init(contentLength: 1_048_576) { writer in
						for _ in 0..<64 { try await writer.write(ByteBuffer(repeating: 42, count: 16_384)) }
						try await writer.finish(nil)
					}
				)
			}
			let server = try await HTTPServer(
				at: .init(address: node.ipv4Address(), port: 9046),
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
				var configuration = try HTTPClient.Configuration(proxy: .tailscale(proxy, at: address))
				if !pooled { configuration.maximumUsesPerConnection = 1 }
				let client = HTTPClient(eventLoopGroupProvider: .shared(loops), configuration: configuration)
				do {
					try await transfer(client)
					if allocations { MallocInterposerSwift.initialize(); MallocInterposerSwift.hook() }
					let start = clock.now
					do {
						for _ in 0..<4 { try await transfer(client) }
					} catch {
						if allocations { MallocInterposerSwift.unhook() }
						throw error
					}
					let elapsed = start.duration(to: clock.now)
					if allocations { MallocInterposerSwift.unhook() }
					let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
					let stats = MallocInterposerSwift.getStatistics()
					print(
						"AHC_HTTP sample=\(sample) pooled=\(pooled) seconds=\(seconds) allocations=\(allocations) count=\(stats.mallocCount) bytes=\(stats.mallocBytesCount) payload=4194304"
					)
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

	private func transfer(_ client: HTTPClient) async throws(any Error) {
		let response = try await client.execute(HTTPClientRequest(url: "http://localhost:9046/"), timeout: .seconds(15))
		guard response.status == .ok else { throw NodeError.internalFailure }
		var received = 0
		for try await chunk in response.body {
			guard chunk.readableBytesView.allSatisfy({ $0 == 42 }) else { throw NodeError.internalFailure }
			received += chunk.readableBytes
		}
		guard received == 1_048_576 else { throw NodeError.internalFailure }
	}
}
