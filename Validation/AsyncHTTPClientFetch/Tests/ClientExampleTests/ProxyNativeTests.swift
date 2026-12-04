// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import AsyncHTTPClient
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import PlatformFoundation
import Testing

@testable import Tailscale
import TailscaleAsyncHTTPClient
import TailscaleProxy

@Suite("Managed proxy with encrypted Go-peer TCP", .timeLimit(.minutes(3)))
struct ProxyNativeTests {
	@Test(.enabled(if: ProcessInfo.processInfo.environment["SWIFT_TAILSCALE_PROXY_DIR"] != nil))
	func integration() async throws(any Error) {
		let environment = ProcessInfo.processInfo.environment
		let directory = try #require(environment["SWIFT_TAILSCALE_PROXY_DIR"])
		let control = try #require(environment["SWIFT_TAILSCALE_PROXY_CONTROL"])
		let caFile = try #require(environment["SWIFT_TAILSCALE_PROXY_CA"])
		let authFile = try #require(environment["SWIFT_TAILSCALE_PROXY_AUTH"])
		let expectedPath = try #require(environment["SWIFT_TAILSCALE_PROXY_SCENARIO"])
		let auth = try String(contentsOf: URL(filePath: authFile), encoding: .utf8)
		let node = try TailscaleNode(
			configuration: .init(controlURL: control, hostname: "swift-proxy", ephemeral: true),
			authKey: auth
		)
		let loops = MultiThreadedEventLoopGroup(numberOfThreads: 1)
		do {
			try await withThrowingTaskGroup(of: Void.self) { tasks in
				defer { tasks.cancelAll() }
				tasks.addTask {
					try await node.run { owner throws(NodeError) in
						try await owner.runNative(clock: ContinuousClock(), trustRoots: .file(caFile))
					}
				}
				#expect(try await node.authorization() == .authorized)
				let proxy = LocalProxy(protocol: .httpConnect)
				let (ready, signal) = AsyncStream<SocketAddress>.makeStream(bufferingPolicy: .bufferingNewest(1))
				defer { signal.finish() }
				tasks.addTask {
					try await proxy.run(node: node, on: loops) { signal.yield($0) }
				}
				var readiness = ready.makeAsyncIterator()
				let address = try #require(await readiness.next())
				let ca = try NIOSSLCertificate.fromPEMFile(caFile)
				var tls = TLSConfiguration.makeClientConfiguration()
				tls.trustRoots = .certificates(ca)
				let configuration = try HTTPClient.Configuration(
					tlsConfiguration: tls,
					proxy: .tailscale(proxy, at: address)
				)
				let client = HTTPClient(eventLoopGroupProvider: .shared(loops), configuration: configuration)
				do {
					let clock = ContinuousClock()
					let deadline = clock.now.advanced(by: .seconds(45))
					while true {
						let path = try await text(client: client, url: "http://go-proxy.registration.test:9080/path")
						if path == expectedPath { break }
						guard clock.now < deadline else { throw NodeError.timedOut }
						try await clock.sleep(for: .milliseconds(100))
					}
					let ips = try JSONDecoder().decode(
						[String].self,
						from: Data(contentsOf: URL(filePath: directory + "/go-ready.json"))
					)
					#expect(ips.count == 2)
					for ip in ips {
						let host = ip.contains(":") ? "[\(ip)]" : ip
						#expect(try await text(client: client, url: "http://\(host):9080/probe") == "stage17-fixture")
					}
					#expect(
						try await text(client: client, url: "https://go-proxy.registration.test:9443/probe")
							== "stage17-fixture"
					)
					let response = try await client.execute(
						HTTPClientRequest(url: "https://go-proxy.registration.test:9443/bytes"),
						timeout: .seconds(30)
					)
					var count = 0
					for try await buffer in response.body {
						#expect(
							buffer.readableBytesView.enumerated().allSatisfy {
								$0.element == UInt8((count + $0.offset) / 16_384)
							}
						)
						count += buffer.readableBytes
					}
					#expect(count == 1_048_576)
					var request = HTTPClientRequest(url: "https://go-proxy.registration.test:9443/echo")
					request.method = .POST
					request.body = .bytes(ByteBuffer(repeating: 41, count: 131_072))
					let echo = try await client.execute(request, timeout: .seconds(30))
					let body = try await echo.body.collect(upTo: 131_073)
					#expect(body.readableBytes == 131_072 && body.readableBytesView.allSatisfy { $0 == 41 })
					let socks = LocalProxy(protocol: .socks5)
					let (socksReady, socksSignal) = AsyncStream<SocketAddress>.makeStream(
						bufferingPolicy: .bufferingNewest(1)
					)
					defer { socksSignal.finish() }
					tasks.addTask {
						try await socks.run(node: node, on: loops, ipv6: true) {
							socksSignal.yield($0)
						}
					}
					var socksReadiness = socksReady.makeAsyncIterator()
					let socksAddress = try #require(await socksReadiness.next())
					for host in ips + ["go-proxy.registration.test"] {
						let socket = try await ProxyFixture.connect(to: socksAddress, on: loops)
						try await socket.executeThenClose { input, output in
							var request = ProxyFixture.request(
								protocol: .socks5,
								credentials: socks.credentials,
								host: host,
								port: 9080
							)
							request.writeString(
								"GET /probe HTTP/1.1\r\nHost: go-proxy.registration.test:9080\r\nConnection: close\r\n\r\n"
							)
							try await output.write(request)
							try await socket.channel.writeAndFlush(ByteBuffer()).get()
							try await socket.channel.close(mode: .output).get()
							var response = ByteBuffer()
							for try await bytes in input { response.writeImmutableBuffer(bytes) }
							#expect(response.getBytes(at: 0, length: 7) == [5, 2, 1, 0, 5, 0, 0])
							#expect(
								String(decoding: response.readableBytesView, as: UTF8.self).hasSuffix("stage17-fixture")
							)
						}
					}
					await socks.shutdown()

					// Two independent framework clients share one proxy and node.
					let sibling = HTTPClient(eventLoopGroupProvider: .shared(loops), configuration: configuration)
					do {
						async let first = text(client: client, url: "http://go-proxy.registration.test:9080/probe")
						async let second = text(client: sibling, url: "https://go-proxy.registration.test:9443/probe")
						let (firstBody, secondBody) = try await (first, second)
						#expect(firstBody == "stage17-fixture")
						#expect(secondBody == "stage17-fixture")
					} catch {
						do {
							try await sibling.shutdown()
						} catch {
							Issue.record(error)
						}
						throw error
					}
					try await sibling.shutdown()
					#expect(
						try await text(client: client, url: "http://go-proxy.registration.test:9080/path")
							== expectedPath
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
				await proxy.shutdown()
				#expect(try await node.selfNode().hostname == "swift-proxy")
				try "complete".write(toFile: directory + "/swift-done", atomically: true, encoding: .utf8)
				await node.shutdown()
				try await tasks.waitForAll()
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
	}

	private func text(
		client: HTTPClient,
		url: String
	) async throws(any Error) -> String {
		let response = try await client.execute(HTTPClientRequest(url: url), timeout: .seconds(15))
		#expect(response.status == .ok)
		if url.hasSuffix("/probe") {
			#expect(response.headers.first(name: "X-Original-Host") == String(url.split(separator: "/")[1]))
		}
		let body = try await response.body.collect(upTo: 4096)
		return String(decoding: body.readableBytesView, as: UTF8.self)
	}
}
