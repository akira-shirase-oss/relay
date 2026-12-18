// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Relay",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Relay", targets: ["Relay"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6"),
    ],
    targets: [
        // Pure logic with no AppKit: shell marks, agent detection, session
        // activity, git worktrees and diffs. Everything here is unit tested.
        .target(name: "RelayCore"),
        .executableTarget(
            name: "Relay",
            dependencies: [
                "RelayCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ]
        ),
        .testTarget(name: "RelayCoreTests", dependencies: ["RelayCore"]),
    ]
)
