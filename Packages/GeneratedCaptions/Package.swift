// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GeneratedCaptions",
    platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
    products: [
        .library(name: "GeneratedCaptions", targets: ["GeneratedCaptions"]),
        .library(name: "OnScreenText", targets: ["OnScreenText"]),
    ],
    dependencies: [
        .package(path: "../../../vergence"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git",
                 revision: "1b0ed50d686873128a4129b3510ce3914c849bab", traits: ["Diarizer"]),
    ],
    targets: [
        .target(name: "GeneratedCaptions", dependencies: [
            .product(name: "VergenceApple", package: "vergence"),
            .product(name: "FluidAudio", package: "FluidAudio"),
        ]),
        // Burned-in subtitles read from the picture (PP-OCRv5 on ONNX Runtime
        // CPU), and narration of them (AVSpeechSynthesizer, or Kokoro-82M on
        // ONNX Runtime CPU).
        .target(name: "OnScreenText", dependencies: [
            .target(name: "OnnxRuntimeVisionOS", condition: .when(platforms: [.visionOS])),
            .target(name: "OnnxRuntimeIOS", condition: .when(platforms: [.iOS])),
            .target(name: "OnnxRuntimeMacOS", condition: .when(platforms: [.macOS])),
        ], linkerSettings: [
            .linkedLibrary("c++", .when(platforms: [.visionOS, .iOS, .macOS])),
            .linkedFramework("Network", .when(platforms: [.visionOS, .iOS, .macOS])),
        ]),
        .binaryTarget(
            name: "OnnxRuntimeVisionOS",
            url: "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.30.0/onnxruntime-visionos-static-xcframework-1.30.0.xcframework.zip",
            checksum: "9153831aece2eb9e4e8664a32ee3972d929682ea12c64c0b8eab5cd9906db8b9"
        ),
        .binaryTarget(
            name: "OnnxRuntimeIOS",
            url: "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.30.0/onnxruntime-ios-static-xcframework-1.30.0.xcframework.zip",
            checksum: "8ea4e5d0534af8caf29e314d06e425dcc69bd7d24ab19c10fc0f15049fd664d9"
        ),
        .binaryTarget(
            name: "OnnxRuntimeMacOS",
            url: "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.30.0/onnxruntime-macos-static-xcframework-1.30.0.xcframework.zip",
            checksum: "c8bc9147b56e6fe87593ae8cea57cfa84cce96e7759fb5d4d4b521a26fc96226"
        ),
        .testTarget(name: "OnScreenTextTests", dependencies: ["OnScreenText"], resources: [.copy("Fixtures")]),
        .testTarget(name: "GeneratedCaptionsTests", dependencies: ["GeneratedCaptions"],
                resources: [.copy("Fixtures")]),
    ]
)
