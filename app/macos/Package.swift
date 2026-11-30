// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Whalias",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "Whalias", targets: ["Whalias"])
    ],
    targets: [
        .executableTarget(
            name: "Whalias",
            path: "Sources/Whalias"
        )
    ]
)
