// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import AsyncHTTPClient
import ServiceLifecycle
import Tailscale
import TailscaleAsyncHTTPClient
import TailscaleServiceLifecycle

/// Application work depends on a separately owned node and proxy.
struct TailnetRequests: Service {
	let node: TailscaleNode
	let proxy: ProxyService
	let options: FetchOptions

	func run() async throws(any Error) {
		try await cancelWhenGracefulShutdown {
			if case .interactiveRequired(let login) = try await node.authorization() {
				print("Authorize this node: \(login)")
			}
			_ = try await node.ipv4Address()
			let endpoint = try await proxy.endpoint
			var configuration = HTTPClient.Configuration()
			if options.freshConnections { configuration.maximumUsesPerConnection = 1 }
			configuration.proxy = try .tailscale(endpoint)
			let client = HTTPClient(configuration: configuration)
			try await ServiceGroup.runUntilComplete(services: [
				HTTPClientService(client),
				HTTPRequests(options: options, client: client),
			])
		}
	}
}
