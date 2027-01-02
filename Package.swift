// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Build the required static core with Scripts/build-core.sh before SwiftPM.
let corePath = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("ChessCore/target/release").path
var targets: [Target] = [
    .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
    .systemLibrary(name: "CBlunderstudy"),
    .target(name: "TrainerCore", dependencies: ["CSQLite", "CBlunderstudy", .product(name: "FSRS", package: "swift-fsrs")],
            resources: [.copy("OpeningNames.txt"), .copy("StarterPuzzles.txt"),
                        .copy("murphy-1.json"), .copy("murphy-2.json"), .copy("murphy-fast.json")],
            linkerSettings: [.unsafeFlags(["-L", corePath])]),
    .testTarget(name: "TrainerCoreTests", dependencies: ["TrainerCore", "CSQLite", "CBlunderstudy"], resources: [.copy("Fixtures")])
]

#if os(macOS)
targets.append(.executableTarget(name: "PackageSmoke", dependencies: ["TrainerCore"], path: "Scripts/PackageSmoke"))
targets.append(.executableTarget(name: "HistoryCleanup", dependencies: ["TrainerCore"]))
targets.append(.executableTarget(
    name: "Blunderstudy",
    dependencies: ["TrainerCore"],
    path: "App",
    resources: [.copy("Pieces"), .copy("AppIcon.png")]
))
targets.append(.testTarget(name: "BlunderstudyTests", dependencies: ["Blunderstudy"]))
#endif

let package = Package(
    name: "Blunderstudy",
    platforms: [.macOS(.v15)],
    dependencies: [.package(url: "https://github.com/open-spaced-repetition/swift-fsrs.git", exact: "6.0.0")],
    targets: targets
)
