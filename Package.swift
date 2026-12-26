// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "let-it-cook",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "LetItCook",
            dependencies: ["LetItCookCore"],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .target(name: "LetItCookCore"),
        .testTarget(name: "LetItCookTests", dependencies: ["LetItCook", "LetItCookCore"]),
        .testTarget(name: "LetItCookCoreTests", dependencies: ["LetItCookCore"]),
    ]
)
