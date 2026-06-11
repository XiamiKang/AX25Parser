// swift-tools-version: 5.7
import PackageDescription

let package = Package(
    name: "AX25Parser",
    platforms: [
        .macOS(.v11),
        .iOS(.v14),
    ],
    products: [
        .library(name: "AX25Parser", targets: ["AX25Parser"]),
    ],
    targets: [
        .target(name: "AX25Parser"),
    ]
)
