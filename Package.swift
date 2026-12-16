// swift-tools-version: 5.9
// For building on Linux/WSL with xtool (see xtool.yml). CI and Xcode use project.yml via XcodeGen.
// QamooschehDownloads is the course download Live Activity's widget extension (xtool.yml `extensions`).
import PackageDescription

let package = Package(
    name: "Qamooscheh",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "Qamooscheh", targets: ["Qamooscheh"]),
        .library(name: "QamooschehDownloads", targets: ["QamooschehDownloads"]),
    ],
    dependencies: [
        .package(path: "Packages/QDesign"),
        .package(path: "Packages/QFeatures"),
        .package(path: "Packages/QData"),
        .package(path: "Packages/QActivity"),
        .package(url: "https://github.com/google/GoogleSignIn-iOS", exact: "9.2.0"),
    ],
    targets: [
        .target(
            name: "Qamooscheh",
            dependencies: [
                "QDesign", "QFeatures", "QData",
                .product(name: "GoogleSignIn", package: "GoogleSignIn-iOS"),
            ],
            path: "App/Sources",
            // SwiftPM links AppAuth as a static archive; without -ObjC the linker drops category-only members such as
            // OIDAuthorizationService+IOS, and Google sign-in dies with "unrecognized selector" when it presents.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-ObjC"])]
        ),
        .target(
            name: "QamooschehDownloads",
            dependencies: ["QActivity"],
            path: "Extensions/DownloadActivity/Sources",
            // xtool links the extension with the entry point _NSExtensionMain, which nothing in this target is reached
            // from, so dead stripping drops the widget. Exporting the @main entry keeps it (and what it uses).
            linkerSettings: [.unsafeFlags(["-Xlinker", "-exported_symbol", "-Xlinker", "_main"])]
        ),
    ]
)
