// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LiveCaption",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "LiveCaption",
            path: "Sources/LiveCaption",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
