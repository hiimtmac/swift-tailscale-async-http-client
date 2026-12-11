// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import ArgumentParser
import AsyncHTTPClient
import Logging
import ServiceLifecycle
import TailscaleAsyncHTTPClient
import TailscaleServiceLifecycle
import UnixSignals

struct DirectCommand: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "direct",
		abstract: "Fetch using ordinary OS networking, including an existing Tailscale connection."
	)

	@OptionGroup var request: FetchArguments

	mutating func run() async throws(any Error) {
		let options = try request.options()
		var configuration = HTTPClient.Configuration()
		if options.freshConnections { configuration.maximumUsesPerConnection = 1 }
		let client = HTTPClient(configuration: configuration)
		try await ServiceGroup.runUntilComplete(
			services: [HTTPClientService(client), HTTPRequests(options: options, client: client)],
			gracefulShutdownSignals: [.sigint, .sigterm],
			logger: Logger(label: "fetch")
		)
	}
}
