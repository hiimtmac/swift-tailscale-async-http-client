// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import ArgumentParser
import AsyncHTTPClient
import Foundation
import Logging
import ServiceLifecycle
import Tailscale
import TailscaleServiceLifecycle
import UnixSignals

struct TailnetCommand: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "tailnet",
		abstract: "Enroll an ephemeral node and fetch through its authenticated local proxy.",
		discussion:
			"Without an auth key, follow the printed browser-login URL. Environment variables do not configure this client."
	)

	@OptionGroup var request: FetchArguments

	@Option(help: "Enrollment auth key. Mutually exclusive with --auth-key-file; omit both for browser login.")
	var authKey: String?

	@Option(help: "UTF-8 file containing an enrollment auth key; surrounding whitespace is trimmed.")
	var authKeyFile: String?

	@Option(name: .customLong("control-url"), help: "Tailscale or trusted Headscale control-server URL.")
	var controlURL: String = "https://controlplane.tailscale.com"

	@Option(help: "Hostname advertised by this ephemeral client node.")
	var hostname: String = "ahc-example"

	mutating func validate() throws(ValidationError) {
		guard authKey == nil || authKeyFile == nil else {
			throw ValidationError("Choose either --auth-key or --auth-key-file.")
		}
		if let authKey, authKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
			throw ValidationError("--auth-key cannot be empty; omit it for browser login.")
		}
		if let authKeyFile, authKeyFile.isEmpty {
			throw ValidationError("--auth-key-file cannot be empty.")
		}
		guard let control = URL(string: controlURL),
			control.scheme == "http" || control.scheme == "https",
			let host = control.host, !host.isEmpty
		else { throw ValidationError("--control-url must be an absolute HTTP or HTTPS URL with a host.") }
		guard !hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
			throw ValidationError("--hostname cannot be empty.")
		}
	}

	func authorizationKey() throws(any Error) -> String? {
		guard let authKeyFile else { return authKey }
		let key = try String(contentsOf: URL(filePath: authKeyFile), encoding: .utf8)
			.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !key.isEmpty else { throw ValidationError("--auth-key-file must contain a nonempty UTF-8 key.") }
		return key
	}

	mutating func run() async throws(any Error) {
		let node = try TailscaleNode(
			configuration: .init(controlURL: controlURL, hostname: hostname, ephemeral: true),
			authKey: authorizationKey()
		)
		let proxy = ProxyService(node: node)
		try await ServiceGroup.runUntilComplete(
			services: [
				NodeService(node),
				proxy,
				TailnetRequests(node: node, proxy: proxy, options: request.options()),
			],
			gracefulShutdownSignals: [.sigint, .sigterm],
			logger: Logger(label: "fetch")
		)
	}
}
