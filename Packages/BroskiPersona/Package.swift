// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BroskiPersona",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "BroskiPersona", targets: ["BroskiPersona"]),
    ],
    targets: [
        .target(
            name: "BroskiPersona",
            resources: [.copy("Resources/Head.usdz"), .copy("Resources/Adam.usdz"), .copy("Resources/Eve.usdz")]
        ),
    ]
)
