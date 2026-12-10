// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BroskiPersona",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "BroskiPersona", targets: ["BroskiPersona"]),
    ],
    dependencies: [
        // GPT Live over WebRTC: low-latency audio both ways, echo cancellation, events on a data channel.
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "158.0.0"),
    ],
    targets: [
        .target(
            name: "BroskiPersona",
            dependencies: [.product(name: "WebRTC", package: "WebRTC")],
            resources: ["Head", "Pawn", "Rook", "Knight", "Bishop", "Queen", "King"]
                .map { .copy("Resources/\($0).usdz") }
        ),
    ]
)
