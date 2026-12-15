// swift-tools-version: 5.9
import PackageDescription

// The course download Live Activity's attributes, state and text, shared by the app and the widget extension.
let package = Package(
    name: "QActivity",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "QActivity", targets: ["QActivity"]),
    ],
    targets: [
        .target(name: "QActivity"),
        .testTarget(name: "QActivityTests", dependencies: ["QActivity"]),
    ]
)
