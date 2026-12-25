// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ValerieKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ValerieCore", targets: ["ValerieCore"]),
        .library(name: "ValerieUI", targets: ["ValerieUI"]),
        .library(name: "ValerieLinks", targets: ["ValerieLinks"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jedisct1/swift-sodium.git", exact: "0.12.0"),
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2"),
    ],
    targets: [
        // What the widgets and the share sheet need from the app: small, and without the other packages.
        .target(name: "ValerieLinks"),
        .target(name: "ValerieCore", dependencies: [
            .product(name: "Clibsodium", package: "swift-sodium"),
            .product(name: "Yams", package: "Yams"),
        ]),
        // Made by ios/scripts/build-vpn.sh. If it isn't there, run that once.
        .binaryTarget(name: "ValerieVPN", path: "Vendor/ValerieVPN.xcframework"),
        .target(name: "ValerieUI", dependencies: ["ValerieCore", "ValerieLinks", .target(name: "ValerieVPN", condition: .when(platforms: [.iOS]))],
                resources: [.copy("Resources/blocklist.json.zlib"), .copy("Resources/bangs.zip"), .copy("Resources/vpn-licenses.txt"), .copy("Resources/page-list.js"), .copy("Resources/page-tools.js"), .copy("Resources/whats-new.html"), .copy("Resources/whats-new.json"), .copy("Resources/Send Shortcuts to Valerie.shortcut")],
                swiftSettings: [.defaultIsolation(MainActor.self)], linkerSettings: [.linkedLibrary("resolv")]),
        .testTarget(name: "ValerieCoreTests", dependencies: ["ValerieCore", "ValerieLinks"]),
    ]
)
