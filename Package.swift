// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FocusGuard",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "FocusGuard",
            path: "Sources/FocusGuard",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("FoundationModels")]
        )
    ]
)
