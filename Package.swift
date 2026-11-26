// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Dost",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Dost",
            path: "Sources/Dost"
        )
    ]
)
