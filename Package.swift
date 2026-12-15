// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MiNotch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MiNotch", targets: ["MiNotch"]),
        .library(name: "NowPlayingAdapter", type: .dynamic, targets: ["NowPlayingAdapter"]),
    ],
    targets: [
        .executableTarget(
            name: "MiNotch",
            path: "Sources/MiNotch"
        ),
        // Se carga dentro de /usr/bin/perl para leer la miniatura de lo que suena en otras apps.
        .target(
            name: "NowPlayingAdapter",
            path: "Sources/NowPlayingAdapter"
        ),
    ]
)
