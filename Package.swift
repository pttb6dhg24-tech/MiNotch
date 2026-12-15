// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MiNotch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MiNotch", targets: ["MiNotch"]),
    ],
    targets: [
        .executableTarget(
            name: "MiNotch",
            path: "Sources/MiNotch"
        ),
    ]
)
