// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(Network) && canImport(WebKit) && os(macOS)
	import AppKit
	import Foundation
	import Hummingbird
	import Network
	import TailscaleHummingbird
	import TailscaleURLSession
	import Testing
	import WebKit

	@testable import Tailscale
	@_spi(AdapterSupport) import TailscaleProxy
	// Native Apple probes: Linux cannot compile or establish these provider APIs.
	// Run on macOS 27 with the real SDK; no authentication or TLS delegate bypass.
	@Suite("Native Apple proxy clients", .serialized, .timeLimit(.minutes(1)))
	struct AppleProxyTests {
		@Test("WebKit uses its own data-store proxy configuration", arguments: ProxyProtocol.allCases)
		func webKit(protocolKind: ProxyProtocol) async throws(any Error) {
			try await ProxyFixture.withProxy(protocol: protocolKind) { node, proxy, address, loops in
				try await node.installProxyTestNames()
				let router = Router(context: PeerRequestContext.self)
				router.get("/probe") { _, _ in "native WebKit route" }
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
					try await Self.navigate(proxy: proxy, port: UInt16(address.port!))
				}
			}
		}

		private static func configuration(
			proxy: LocalProxy,
			port: UInt16
		) -> ProxyConfiguration {
			let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
			var configuration =
				proxy.protocolKind == .socks5
				? ProxyConfiguration(socksv5Proxy: endpoint) : ProxyConfiguration(httpCONNECTProxy: endpoint)
			configuration.applyCredential(username: proxy.credentials.username, password: proxy.credentials.password)
			configuration.matchDomains = ["wrong.invalid"]
			return configuration
		}

		@MainActor
		private static func navigate(
			proxy: LocalProxy,
			port: UInt16
		) async throws(any Error) {
			_ = NSApplication.shared
			let store = WKWebsiteDataStore.nonPersistent()
			store.proxyConfigurations = [configuration(proxy: proxy, port: port)]
			let configuration = WKWebViewConfiguration()
			configuration.websiteDataStore = store
			let view = WKWebView(frame: .zero, configuration: configuration)
			let delegate = NavigationProbe()
			view.navigationDelegate = delegate
			defer { view.stopLoading(); view.navigationDelegate = nil; delegate.signal.finish() }
			view.load(URLRequest(url: URL(string: "http://wrong.invalid:9044/probe")!))
			var events = delegate.events.makeAsyncIterator()
			let event = try #require(await events.next())
			#expect(event == "complete")
			let body = try await view.evaluateJavaScript("document.body.innerText")
			#expect((body as? String)?.contains("native WebKit route") == true)
		}
	}

	@MainActor
	private final class NavigationProbe: NSObject, WKNavigationDelegate {
		let events: AsyncStream<String>
		let signal: AsyncStream<String>.Continuation

		override init() {
			(events, signal) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
			super.init()
		}

		func webView(
			_ webView: WKWebView,
			didFinish navigation: WKNavigation!
		) {
			signal.yield("complete")
		}

		func webView(
			_ webView: WKWebView,
			didFailProvisionalNavigation navigation: WKNavigation!,
			withError error: any Error
		) {
			signal.yield(String(describing: error))
		}

		func webView(
			_ webView: WKWebView,
			didFail navigation: WKNavigation!,
			withError error: any Error
		) {
			signal.yield(String(describing: error))
		}
	}
#endif
