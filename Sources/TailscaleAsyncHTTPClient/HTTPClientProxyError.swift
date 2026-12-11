// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

/// The selected listener cannot provide AHC's authenticated CONNECT transport.
public enum HTTPClientProxyError: Error, Equatable {
	case requiresHTTPConnect
	case invalidListener
}
