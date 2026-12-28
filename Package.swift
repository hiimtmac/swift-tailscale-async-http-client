// swift-tools-version: 6.4
// swift-format-ignore-file

import PackageDescription

// Platforms whose Swift runtime ships with the OS. Their package floor is 26, so
// Apple 27 standard-library APIs come from the Compatibility substitutes.
let applePlatforms: [Platform] = [.macOS, .macCatalyst, .iOS, .tvOS, .watchOS, .visionOS]

// APPLE_26_SUBSTITUTES selects Apple 26-compatible spellings where native Swift 6.4
// code needs Apple 27; other platforms compile the native code unchanged.
let languageSettings: [SwiftSetting] = [
	.strictMemorySafety(),
	.enableExperimentalFeature("Lifetimes"),
	.enableUpcomingFeature("ExistentialAny"),
	.enableUpcomingFeature("InternalImportsByDefault"),
	.enableUpcomingFeature("MemberImportVisibility"),
	.enableUpcomingFeature("ImmutableWeakCaptures"),
	.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
	.enableUpcomingFeature("InferIsolatedConformances"),
	.define("APPLE_26_SUBSTITUTES", .when(platforms: applePlatforms)),
]

let package = Package(
	name: "swift-tailscale-async-http-client",
	platforms: [
		.macOS(.v26),
		.iOS(.v26),
		.tvOS(.v26),
		.watchOS(.v26),
		.visionOS(.v26),
	],
	products: [
		.library(name: "TailscaleAsyncHTTPClient", targets: ["TailscaleAsyncHTTPClient"])
	],
	dependencies: [
		.package(url: "https://github.com/hiimtmac/swift-tailscale.git", .upToNextMinor(from: "0.1.0")),
		.package(url: "https://github.com/hiimtmac/swift-tailscale-service-lifecycle.git", .upToNextMinor(from: "0.1.0")),
		.package(url: "https://github.com/apple/swift-docc-plugin.git", from: "1.4.3"),
		.package(url: "https://github.com/apple/swift-nio.git", from: "2.106.0"),
		.package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.10.0"),
		.package(url: "https://github.com/swift-server/async-http-client.git", from: "1.37.0"),
	],
	targets: [
		.target(
			name: "TailscaleAsyncHTTPClient",
			dependencies: [
				.product(name: "AsyncHTTPClient", package: "async-http-client"),
				.product(name: "NIOCore", package: "swift-nio"),
				.product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
				.product(name: "TailscaleProxy", package: "swift-tailscale"),
				.product(name: "TailscaleServiceLifecycle", package: "swift-tailscale-service-lifecycle"),
			],
			swiftSettings: languageSettings
		),
		.testTarget(
			name: "TailscaleAsyncHTTPClientTests",
			dependencies: [
				.target(name: "TailscaleAsyncHTTPClient"),
				.product(name: "Tailscale", package: "swift-tailscale"),
				.product(name: "TailscaleProxy", package: "swift-tailscale"),
				.product(name: "AsyncHTTPClient", package: "async-http-client"),
				.product(name: "NIOCore", package: "swift-nio"),
				.product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
				.product(name: "TailscaleServiceLifecycle", package: "swift-tailscale-service-lifecycle"),
			],
			swiftSettings: languageSettings
		),
	],
	swiftLanguageModes: [.v6]
)

// Local development only: build these packages from neighboring checkouts.
if Context.environment["TAILSCALE_LOCAL_DEPS"] != nil {
	let localPaths = [
		"https://github.com/hiimtmac/swift-tailscale.git": "../swift-tailscale",
		"https://github.com/hiimtmac/swift-tailscale-service-lifecycle.git": "../swift-tailscale-service-lifecycle",
	]
	package.dependencies = package.dependencies.map { dependency in
		guard case .sourceControl(_, let url, _) = dependency.kind, let path = localPaths[url] else {
			return dependency
		}
		return .package(path: path)
	}
}
