// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DeskGnomes",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "DeskGnomes", path: "Sources/DeskGnomes"),
    ]
)
