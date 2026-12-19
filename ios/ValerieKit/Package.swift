// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ValerieKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ValerieCore", targets: ["ValerieCore"]),
        .library(name: "ValerieUI", targets: ["ValerieUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jedisct1/swift-sodium.git", exact: "0.12.0"),
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2"),
    ],
    targets: [
        .target(name: "ValerieCore", dependencies: [
            .product(name: "Clibsodium", package: "swift-sodium"),
            .product(name: "Yams", package: "Yams"),
        ]),
        .target(name: "ValerieUI", dependencies: ["ValerieCore"], resources: [.copy("Resources/blocklist.json.zlib")],
                swiftSettings: [.defaultIsolation(MainActor.self)]),
        .testTarget(name: "ValerieCoreTests", dependencies: ["ValerieCore"]),
    ]
)
