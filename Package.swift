// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DotSay",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "DotSayCore", targets: ["DotSayCore"]),
        .executable(name: "DotSay", targets: ["DotSay"])
    ],
    targets: [
        .target(
            name: "DotSayCore",
            linkerSettings: [
                .linkedLibrary("z"),
                .unsafeFlags(["-Xlinker", "-w"])
            ]
        ),
        .executableTarget(
            name: "DotSay",
            dependencies: ["DotSayCore"]
        ),
        .testTarget(
            name: "DotSayTests",
            dependencies: ["DotSayCore"]
        )
    ]
)
