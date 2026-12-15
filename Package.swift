// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LumiLyric",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "LumiLyricCore",
            targets: ["LumiLyricCore"]
        ),
        .executable(
            name: "LumiLyric",
            targets: ["LumiLyric"]
        )
    ],
    targets: [
        .target(
            name: "LumiLyricCore",
            path: "Sources/LumiLyricCore"
        ),
        .executableTarget(
            name: "LumiLyric",
            dependencies: ["LumiLyricCore"],
            path: "Sources/LumiLyric"
        ),
        .testTarget(
            name: "LumiLyricTests",
            dependencies: ["LumiLyricCore", "LumiLyric"],
            path: "Tests/LumiLyricTests"
        )
    ]
)
