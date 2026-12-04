// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Nimble",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Nimble",
            path: "Sources/Nimble",
            linkerSettings: [
                // SwiftPM trägt sonst „gebaut mit SDK 14“ ein (= Mindestversion). macOS behandelt die App dann
                // wie eine alte App und zeigt den neuen Glas-Look (Liquid Glass) nicht. 27.0 = SDK des Build-Rechners
                // (Runner xcode-27); nie höher eintragen als das SDK, mit dem wirklich gebaut wird.
                .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos",
                              "-Xlinker", "14.0", "-Xlinker", "27.0"])
            ]
        )
    ]
)
