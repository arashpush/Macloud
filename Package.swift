// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Macloud",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Macloud", targets: ["Macloud"])
    ],
    targets: [
        .executableTarget(
            name: "Macloud",
            path: "Sources/Macloud",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
