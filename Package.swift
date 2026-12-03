// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Twig",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TwigCore", path: "Sources/TwigCore"),
        .executableTarget(name: "Twig", dependencies: ["TwigCore"], path: "Sources/Twig"),
        .testTarget(name: "TwigCoreTests", dependencies: ["TwigCore", "Twig"], path: "Tests/TwigCoreTests"),
    ]
)
