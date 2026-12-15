// swift-tools-version: 6.4
// MARK: - BEGIN exact copy of the adapter Package.swift (scripts/checks/check-package-copies.py)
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

// Sibling swift-tailscale packages resolve from GitHub. The monorepo sets
// TAILSCALE_LOCAL_DEPS to build their working copies instead.
extension Package.Dependency {
	static func sibling(_ name: String) -> Package.Dependency {
		Context.environment["TAILSCALE_LOCAL_DEPS"] == nil
			? .package(url: "https://github.com/hiimtmac/\(name).git", branch: "main")
			: .package(path: "../\(name)")
	}
}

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
		.sibling("swift-tailscale"),
		.sibling("swift-tailscale-service-lifecycle"),
		.package(url: "https://github.com/apple/swift-docc-plugin.git", from: "1.4.3"),
		.package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.10.0"),
		.package(url: "https://github.com/swift-server/async-http-client.git", from: "1.37.0"),
		.package(url: "https://github.com/apple/swift-nio.git", from: "2.106.0"),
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
// MARK: - END exact copy of the adapter Package.swift

package.name += "-benchmarks"

// Added before the rebase below, so its local path is rebased too.
package.dependencies += [.sibling("swift-tailscale-hummingbird")]

// Local dependency paths in the exact copied manifest are relative to its owner.
// Rebase only filesystem dependencies for this nested development package.
package.dependencies = package.dependencies.map { dependency in
	switch dependency.kind {
	case .fileSystem(let name, let path):
		if let name { return .package(name: name, path: "../" + path) }
		return .package(path: "../" + path)
	default: return dependency
	}
}
package.dependencies += [.package(url: "https://github.com/ordo-one/benchmark.git", exact: "1.39.1")]
package.dependencies += [
	// hummingbird#959 (custom `ServerChildChannel.server`) is on main but not yet tagged.
	.package(
		url: "https://github.com/hummingbird-project/hummingbird.git",
		revision: "3be50d9eb03d2e26baca360c30c768fe561daefa",
		traits: []
	),
	.package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.6"),
]
package.targets += [
	.testTarget(
		name: "ClientIntegrationTests",
		dependencies: [
			.product(name: "_TailscaleTestSupport", package: "swift-tailscale"),
			.product(name: "TailscaleHTTPS", package: "swift-tailscale"),
			.target(name: "TailscaleAsyncHTTPClient"),
			.product(name: "TailscaleURLSession", package: "swift-tailscale"),
			.product(name: "TailscaleProxy", package: "swift-tailscale"),
			.product(name: "Tailscale", package: "swift-tailscale"),
			.product(name: "TailscaleHummingbird", package: "swift-tailscale-hummingbird"),
			.product(name: "AsyncHTTPClient", package: "async-http-client"),
			.product(name: "Hummingbird", package: "hummingbird"),
			.product(name: "NIOCore", package: "swift-nio"),
			.product(name: "NIOPosix", package: "swift-nio"),
			.product(name: "NIOHTTP1", package: "swift-nio"),
			.product(name: "NIOSSL", package: "swift-nio-ssl"),
		],
		path: "Benchmarks/ClientIntegrationTests",
		swiftSettings: languageSettings
	),
	.testTarget(
		name: "HTTPPerformanceTests",
		dependencies: [
			.product(name: "PlatformFoundation", package: "swift-tailscale"),
			.product(name: "_TailscaleTestSupport", package: "swift-tailscale"),
			.target(name: "TailscaleAsyncHTTPClient"),
			.product(name: "Tailscale", package: "swift-tailscale"),
			.product(name: "TailscaleProxy", package: "swift-tailscale"),
			.product(name: "TailscaleHummingbird", package: "swift-tailscale-hummingbird"),
			.product(name: "AsyncHTTPClient", package: "async-http-client"),
			.product(name: "Hummingbird", package: "hummingbird"),
			.product(name: "NIOCore", package: "swift-nio"),
			.product(name: "NIOHTTP1", package: "swift-nio"),
			.product(name: "NIOPosix", package: "swift-nio"),
			.product(name: "Benchmark", package: "benchmark"),
		],
		path: "Benchmarks/HTTPPerformanceTests",
		swiftSettings: languageSettings
	),
]
