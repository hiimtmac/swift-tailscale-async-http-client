// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import AsyncHTTPClient
import NIOCore
import NIOHTTP1
import PlatformFoundation
import ServiceLifecycle

struct HTTPRequests: Service {
	let options: FetchOptions
	let client: HTTPClient

	func run() async throws(any Error) {
		try await cancelWhenGracefulShutdown { try await perform(clock: ContinuousClock()) }
	}

	private func perform(clock: some Clock<Duration>) async throws(any Error) {
		// Enrollment, proxy startup and warmup stay outside the timed batch.
		if options.requests > 1 {
			_ = try await batch(client: client, count: options.concurrency, printBody: false, clock: clock)
		}
		let start = clock.now
		let latencies = try await batch(
			client: client,
			count: options.requests,
			printBody: options.requests == 1 && options.expectedBytes == nil,
			clock: clock
		)
		if options.requests > 1 || options.expectedBytes != nil {
			options.report(elapsed: start.duration(to: clock.now), latencies: latencies)
		}
	}

	private func batch(
		client: HTTPClient,
		count: Int,
		printBody: Bool,
		clock: some Clock<Duration>
	) async throws(any Error) -> [Double] {
		try await withThrowingTaskGroup(of: [Double].self) { workers in
			defer { workers.cancelAll() }
			for worker in 0..<options.concurrency {
				workers.addTask {
					var latencies: [Double] = []
					for _ in stride(from: worker, to: count, by: options.concurrency) {
						let start = clock.now
						let response = try await client.execute(
							HTTPClientRequest(url: options.url.absoluteString),
							timeout: .seconds(30)
						)
						guard response.status == .ok else { throw FetchError.httpStatus(Int(response.status.code)) }
						var received = 0
						var text = ByteBuffer()
						for try await chunk in response.body {
							received += chunk.readableBytes
							guard received <= 1_048_576 else { throw FetchError.invalidBody }
							if options.expectedBytes != nil, !chunk.readableBytesView.allSatisfy({ $0 == 42 }) {
								throw FetchError.invalidBody
							}
							if printBody { text.writeImmutableBuffer(chunk) }
						}
						if let expected = options.expectedBytes, received != expected { throw FetchError.invalidBody }
						latencies.append(options.seconds(start.duration(to: clock.now)))
						if printBody { print(String(decoding: text.readableBytesView, as: UTF8.self)) }
					}
					return latencies
				}
			}
			var latencies: [Double] = []
			for try await result in workers { latencies.append(contentsOf: result) }
			return latencies
		}
	}
}
