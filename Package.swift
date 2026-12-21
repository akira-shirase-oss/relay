// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Relay",
    platforms: [.macOS(.v15), .iOS(.v17)],
    products: [
        .executable(name: "Relay", targets: ["Relay"]),
        // Installed in the app as Contents/Helpers/relay.
        .executable(name: "RelayCLI", targets: ["RelayCLI"]),
        // Remote Control's pairing, sealing and messages: shared with the
        // iPhone app (ios/).
        .library(name: "RemoteKit", targets: ["RemoteKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6"),
    ],
    targets: [
        // Pure logic with no AppKit: shell marks, agent detection, session
        // activity, git worktrees and diffs. Everything here is unit tested.
        .target(name: "RelayCore", dependencies: ["RemoteKit"]),
        // Foundation + CryptoKit only, so it builds for iOS too.
        .target(name: "RemoteKit"),
        .executableTarget(
            name: "Relay",
            dependencies: [
                "RelayCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ]
        ),
        .executableTarget(name: "RelayCLI", dependencies: ["RelayCore"]),
        .testTarget(name: "RelayCoreTests", dependencies: ["RelayCore", "RemoteKit"]),
    ]
)
