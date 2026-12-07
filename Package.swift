// swift-tools-version: 6.2
import PackageDescription
import Foundation

let storeEdition = ProcessInfo.processInfo.environment["ROOM_EDITION"] == "store"
let editionSettings: [SwiftSetting] = storeEdition ? [.define("ROOM_APP_STORE")] : []
// Sparkle updates the direct download only: the App Store updates its own edition.
let updaterPackages: [Package.Dependency] = storeEdition ? [] : [
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
]
let updaterProducts: [Target.Dependency] = storeEdition ? [] : [.product(name: "Sparkle", package: "Sparkle")]

let package = Package(
    name: "Room",
    defaultLocalization: "en",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "Room", targets: ["RoomApp"])],
    dependencies: updaterPackages,
    targets: [
        .target(name: "RoomCore", swiftSettings: editionSettings),
        .executableTarget(
            name: "RoomApp",
            dependencies: ["RoomCore"] + updaterProducts,
            resources: [.process("Resources")],
            swiftSettings: [.defaultIsolation(MainActor.self)] + editionSettings
        ),
        .testTarget(
            name: "RoomCoreTests",
            dependencies: ["RoomCore"],
            resources: [.copy("Resources/folder-descriptions.json")],
            swiftSettings: editionSettings
        ),
        .testTarget(
            name: "RoomAppTests",
            dependencies: ["RoomApp", "RoomCore"],
            resources: [.copy("Resources/room.tokens.json")],
            swiftSettings: editionSettings
        )
    ],
    swiftLanguageModes: [.v6]
)
