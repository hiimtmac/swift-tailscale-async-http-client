// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import AsyncHTTPClient
import Benchmark
import Hummingbird
import MallocInterposerSwift
import NIOCore
import NIOHTTP1
import NIOPosix
import PlatformFoundation
import Tailscale
import TailscaleAsyncHTTPClient
import TailscaleHummingbird
@_spi(AdapterSupport) import TailscaleProxy
import Testing

@Suite("Matched socket and userspace HTTP", .serialized, .timeLimit(.minutes(10)))
struct HTTPComparisonTests {
	@Test(.enabled(if: ProcessInfo.processInfo.environment["SWIFT_TAILSCALE_HTTP_COMPARISON"] == "1"))
	func comparison() async throws(any Error) {
		let environment = ProcessInfo.processInfo.environment
		let samples = try #require(Int(environment["SWIFT_TAILSCALE_HTTP_SAMPLES"] ?? "5"))
		let allocations = environment["SWIFT_TAILSCALE_HTTP_ALLOCATIONS"] == "1"
		guard samples > 0, samples <= 100 else { throw NodeError.internalFailure }
		if allocations {
			MallocInterposerSwift.initialize()
			MallocInterposerSwift.hook()
			blackHole(Array(repeating: UInt8(17), count: 65_536))
			MallocInterposerSwift.unhook()
			let control = MallocInterposerSwift.getStatistics()
			#expect(control.mallocCount > 0 && control.mallocBytesCount >= 65_536)
			print("HTTP_CONTROL count=\(control.mallocCount) bytes=\(control.mallocBytesCount)")
		}
		for sample in 0..<samples {
			for size in [256, 1_048_576] {
				if let selected = environment["SWIFT_TAILSCALE_HTTP_BYTES"], selected != String(size) { continue }
				for concurrency in [1, 4] {
					for pooled in [true, false] {
						for socket in sample.isMultiple(of: 2) ? [true, false] : [false, true] {
							try await measure(
								socket: socket,
								size: size,
								concurrency: concurrency,
								pooled: pooled,
								sample: sample,
								allocations: allocations,
								clock: ContinuousClock()
							)
						}
					}
				}
			}
		}
	}

	private func measure(
		socket: Bool,
		size: Int,
		concurrency: Int,
		pooled: Bool,
		sample: Int,
		allocations: Bool,
		clock: some Clock<Duration>
	) async throws(any Error) {
		let router = Router(context: PeerRequestContext.self)
		router.get("/") { _, _ in
			Response(
				status: .ok,
				body: .init(contentLength: size) { writer in
					var remaining = size
					while remaining > 0 {
						let count = min(16_384, remaining)
						try await writer.write(ByteBuffer(repeating: 42, count: count))
						remaining -= count
					}
					try await writer.finish(nil)
				}
			)
		}
		let responder = router.buildResponder()
		if socket {
			let loops = MultiThreadedEventLoopGroup(numberOfThreads: 1)
			do {
				try await withThrowingTaskGroup(of: Void.self) { services in
					defer { services.cancelAll() }
					let (ready, signal) = AsyncStream<SocketAddress>.makeStream(bufferingPolicy: .bufferingOldest(1))
					let application = Application(
						responder: responder,
						configuration: .init(address: .hostname("127.0.0.1", port: 0)),
						onServerRunning: { channel in
							if let address = channel.localAddress { signal.yield(address) }
						},
						eventLoopGroupProvider: .shared(loops)
					)
					services.addTask {
						defer { signal.finish() }; try await application.run()
					}
					var readiness = ready.makeAsyncIterator()
					let address = try #require(await readiness.next())
					try await requests(
						configuration: .init(),
						loops: loops,
						url: "http://127.0.0.1:\(address.port!)/",
						socket: socket,
						size: size,
						concurrency: concurrency,
						pooled: pooled,
						sample: sample,
						allocations: allocations,
						clock: clock
					)
				}
			} catch {
				do {
					try await loops.shutdownGracefully()
				} catch {
					Issue.record(error)
				}
				throw error
			}
			try await loops.shutdownGracefully()
		} else {
			try await ProxyFixture.withProxy(protocol: .httpConnect) { node, proxy, address, loops in
				try await node.installProxyTestNames()
				let server = try await HTTPServer(
					at: .init(address: node.ipv4Address(), port: 9047),
					handler: .init(responder: responder)
				)
				try await withThrowingTaskGroup(of: Void.self) { services in
					defer { services.cancelAll() }
					let (ready, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
					services.addTask {
						defer { signal.finish() }; try await server.run(node: node, on: loops) { _ in signal.yield(()) }
					}
					var readiness = ready.makeAsyncIterator()
					_ = try #require(await readiness.next())
					try await requests(
						configuration: .init(proxy: .tailscale(proxy, at: address)),
						loops: loops,
						url: "http://localhost:9047/",
						socket: socket,
						size: size,
						concurrency: concurrency,
						pooled: pooled,
						sample: sample,
						allocations: allocations,
						clock: clock
					)
				}
			}
		}
	}

	private func requests(
		configuration: HTTPClient.Configuration,
		loops: any EventLoopGroup,
		url: String,
		socket: Bool,
		size: Int,
		concurrency: Int,
		pooled: Bool,
		sample: Int,
		allocations: Bool,
		clock: some Clock<Duration>
	) async throws(any Error) {
		var configuration = configuration
		if !pooled { configuration.maximumUsesPerConnection = 1 }
		let client = HTTPClient(eventLoopGroupProvider: .shared(loops), configuration: configuration)
		let count = size == 256 ? 100 : 8
		do {
			_ = try await batch(
				client: client,
				url: url,
				size: size,
				count: concurrency,
				concurrency: concurrency,
				clock: clock
			)
			if allocations { MallocInterposerSwift.initialize(); MallocInterposerSwift.hook() }
			let startWall = Date().timeIntervalSince1970
			let start = clock.now
			let latencies: [Double]
			do {
				latencies = try await batch(
					client: client,
					url: url,
					size: size,
					count: count,
					concurrency: concurrency,
					clock: clock
				)
			} catch {
				if allocations { MallocInterposerSwift.unhook() }
				throw error
			}
			let duration = start.duration(to: clock.now)
			let endWall = Date().timeIntervalSince1970
			if allocations { MallocInterposerSwift.unhook() }
			let stats = MallocInterposerSwift.getStatistics()
			let seconds = Self.seconds(duration)
			let ordered = latencies.sorted()
			print(
				"HTTP_COMPARE sample=\(sample) socket=\(socket) size=\(size) concurrency=\(concurrency) pooled=\(pooled) requests=\(count) seconds=\(seconds) p50=\(ordered[ordered.count / 2]) p95=\(ordered[min(ordered.count - 1, ordered.count * 95 / 100)]) allocations=\(allocations) count=\(stats.mallocCount) bytes=\(stats.mallocBytesCount) start=\(startWall) end=\(endWall)"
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

	private func batch(
		client: HTTPClient,
		url: String,
		size: Int,
		count: Int,
		concurrency: Int,
		clock: some Clock<Duration>
	) async throws(any Error) -> [Double] {
		try await withThrowingTaskGroup(of: [Double].self) { requests in
			defer { requests.cancelAll() }
			for worker in 0..<concurrency {
				requests.addTask {
					var latencies: [Double] = []
					for _ in stride(from: worker, to: count, by: concurrency) {
						let start = clock.now
						let response = try await client.execute(HTTPClientRequest(url: url), timeout: .seconds(30))
						guard response.status == .ok else { throw NodeError.internalFailure }
						var received = 0
						for try await chunk in response.body {
							guard chunk.readableBytesView.allSatisfy({ $0 == 42 }) else {
								throw NodeError.internalFailure
							}
							received += chunk.readableBytes
						}
						guard received == size else { throw NodeError.internalFailure }
						latencies.append(Self.seconds(start.duration(to: clock.now)))
					}
					return latencies
				}
			}
			var latencies: [Double] = []
			for try await result in requests { latencies.append(contentsOf: result) }
			return latencies
		}
	}

	private static func seconds(_ duration: Duration) -> Double {
		Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
	}
}
