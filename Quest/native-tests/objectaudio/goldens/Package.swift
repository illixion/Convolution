// swift-tools-version: 6.2
// Writes placement.golden with the Apple app's own code (RAVEFilm), so the
// Quest's C++ port is checked against it and not against a copy of the rules.
import PackageDescription

let package = Package(
    name: "MakePlacementGoldens",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "RAVESDK", path: "../../../../../RAVESDK")],
    targets: [
        .executableTarget(name: "MakePlacementGoldens", dependencies: [.product(name: "RAVEFilm", package: "RAVESDK")],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
