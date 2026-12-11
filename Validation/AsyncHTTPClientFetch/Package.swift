// swift-tools-version: 6.4

import PackageDescription

// Sibling swift-tailscale packages resolve from GitHub. The monorepo sets
// TAILSCALE_LOCAL_DEPS to build their working copies instead.
extension Package.Dependency {
	static func sibling(_ name: String) -> Package.Dependency {
		Context.environment["TAILSCALE_LOCAL_DEPS"] == nil
			? .package(url: "https://github.com/hiimtmac/\(name).git", branch: "main")
			: .package(path: "../../../\(name)")
	}
}

let settings: [SwiftSetting] = [
	.strictMemorySafety(),
	.enableExperimentalFeature("Lifetimes"),
	.enableUpcomingFeature("ExistentialAny"),
	.enableUpcomingFeature("InternalImportsByDefault"),
	.enableUpcomingFeature("MemberImportVisibility"),
	.enableUpcomingFeature("ImmutableWeakCaptures"),
	.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
	.enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
	name: "TailscaleHTTPExamples",
	platforms: [.macOS(.v27), .iOS(.v27), .tvOS(.v27), .watchOS(.v27), .visionOS(.v27)],
	products: [.executable(name: "fetch", targets: ["Fetch"])],
	dependencies: [
		.package(path: "../.."),
		.sibling("swift-tailscale-service-lifecycle"),
		.package(url: "https://github.com/apple/swift-log.git", exact: "1.17.2"),
		.package(url: "https://github.com/swift-server/swift-service-lifecycle.git", exact: "2.13.0"),
		.package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
		.sibling("swift-tailscale"),
		.package(url: "https://github.com/swift-server/async-http-client.git", exact: "1.37.0"),
		.package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.0"),
		.package(url: "https://github.com/apple/swift-nio-ssl.git", exact: "2.37.6"),
	],
	targets: [
		.testTarget(
			name: "FetchCommandTests",
			dependencies: [
				"Fetch",
				.product(name: "ArgumentParser", package: "swift-argument-parser"),
				.product(name: "PlatformFoundation", package: "swift-tailscale"),
			],
			swiftSettings: settings
		),
		.executableTarget(
			name: "Fetch",
			dependencies: [
				.product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
				.product(name: "Logging", package: "swift-log"),
				.product(name: "UnixSignals", package: "swift-service-lifecycle"),
				.product(name: "ArgumentParser", package: "swift-argument-parser"),
				.product(name: "TailscaleServiceLifecycle", package: "swift-tailscale-service-lifecycle"),
				.product(name: "TailscaleAsyncHTTPClient", package: "swift-tailscale-async-http-client"),
				.product(name: "PlatformFoundation", package: "swift-tailscale"),
				.product(name: "Tailscale", package: "swift-tailscale"),
				.product(name: "AsyncHTTPClient", package: "async-http-client"),
				.product(name: "NIOCore", package: "swift-nio"),
				.product(name: "NIOHTTP1", package: "swift-nio"),
			],
			swiftSettings: settings
		),
		.testTarget(
			name: "ClientExampleTests",
			dependencies: [
				.product(name: "_TailscaleTestSupport", package: "swift-tailscale"),
				.product(name: "TailscaleAsyncHTTPClient", package: "swift-tailscale-async-http-client"),
				.product(name: "TailscaleProxy", package: "swift-tailscale"),
				.product(name: "PlatformFoundation", package: "swift-tailscale"),
				.product(name: "Tailscale", package: "swift-tailscale"),
				.product(name: "AsyncHTTPClient", package: "async-http-client"),
				.product(name: "NIOCore", package: "swift-nio"),
				.product(name: "NIOPosix", package: "swift-nio"),
				.product(name: "NIOHTTP1", package: "swift-nio"),
				.product(name: "NIOSSL", package: "swift-nio-ssl"),
			],
			swiftSettings: settings
		),
	],
	swiftLanguageModes: [.v6]
)
