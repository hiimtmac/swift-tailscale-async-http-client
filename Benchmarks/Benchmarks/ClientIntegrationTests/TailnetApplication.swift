// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Hummingbird
import NIOCore
import NIOSSL
import Tailscale
import TailscaleHTTPS
import TailscaleHummingbird

/// A Hummingbird `Application` serving one responder on a tailnet endpoint,
/// shaped like a listener the fixtures run in a task until cancellation.
struct TailnetApplication: Sendable {
	private let serve:
		@Sendable (
			TailscaleNode,
			any EventLoopGroup,
			@escaping @Sendable (SocketEndpoint) async -> Void
		) async throws(any Error) -> Void

	init<Responder: HTTPResponder>(
		at endpoint: SocketEndpoint,
		responder: Responder,
		transportSecurity: TransportSecurity<TLSConfiguration> = .plaintext
	) where Responder.Context: InitializableFromSource<ApplicationRequestContextSource> {
		serve = { node, loops, onListening throws(any Error) in
			let application = try Application(
				responder: responder,
				server: .tailscale(
					node: node,
					at: endpoint,
					transportSecurity: transportSecurity,
					onListening: onListening
				),
				eventLoopGroupProvider: .shared(loops)
			)
			try await application.run()
		}
	}

	/// Returns when cancelled; listener failures propagate.
	func run(
		node: TailscaleNode,
		on loops: any EventLoopGroup,
		onListening: @escaping @Sendable (SocketEndpoint) async -> Void
	) async throws(any Error) {
		try await serve(node, loops, onListening)
	}
}
