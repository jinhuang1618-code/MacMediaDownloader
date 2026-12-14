// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacMediaDownloader",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "MacMediaDownloader",
            targets: ["MacMediaDownloader"]
        )
    ],
    targets: [
        .executableTarget(
            name: "MacMediaDownloader",
            path: "Sources/MacMediaDownloader"
        )
    ]
)
