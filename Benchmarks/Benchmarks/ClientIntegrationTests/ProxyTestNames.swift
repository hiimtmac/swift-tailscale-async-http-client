// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

@_spi(TestSupport) import Tailscale

extension TailscaleNode {
	func installProxyTestNames() throws(NodeError) {
		try installProxyTestNamesForTesting()
	}
}
