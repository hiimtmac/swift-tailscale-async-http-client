// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

public import AsyncHTTPClient
public import ServiceLifecycle
@_spi(LifecycleSupport) import TailscaleServiceLifecycle

/// Owns shutdown of an ordinary HTTPClient supplied by the application.
/// Use the original client for requests. Register this service after the proxy
/// and before request services; it never owns a node, proxy or shared event loops.
/// Do not pass `HTTPClient.shared`, which refuses shutdown; a separately created
/// client may still use the shared event loops.
public struct HTTPClientService: Service {
	private let lifetime: ClientLifetime

	/// Transfers shutdown responsibility, not exclusive access to the client.
	/// Do not register another owner or shut the client down independently.
	public init(_ client: HTTPClient) {
		lifetime = ClientLifetime { try await client.shutdown() }
	}

	/// Wait for group shutdown or cancellation, then close and join the pool.
	public func run() async throws(any Error) {
		try await lifetime.run()
	}

	/// Close once and join cleanup, including before run or from a cancelled task.
	/// Closing a pool cancels outstanding requests; request tasks remain caller-owned.
	public func shutdown() async throws(any Error) {
		try await lifetime.shutdown()
	}
}
