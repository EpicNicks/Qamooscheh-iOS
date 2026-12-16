// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "QFeatures",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "QFeatures", targets: ["QFeatures"]),
    ],
    dependencies: [
        .package(path: "../QModel"),
        .package(path: "../QDomain"),
        .package(path: "../QNetwork"),
        .package(path: "../QData"),
        .package(path: "../QGrader"),
        .package(path: "../QDesign"),
        .package(path: "../QKeyboard"),
        .package(path: "../QActivity"),
        .package(url: "https://github.com/rive-app/rive-ios", exact: "6.32.0"),
    ],
    targets: [
        .target(
            name: "QFeatures",
            dependencies: [
                "QModel", "QDomain", "QNetwork", "QData", "QGrader", "QDesign", "QKeyboard", "QActivity",
                .product(name: "RiveRuntime", package: "rive-ios"),
            ],
            resources: [.process("Resources")]),
        .testTarget(name: "QFeaturesTests", dependencies: ["QFeatures"]),
    ]
)
