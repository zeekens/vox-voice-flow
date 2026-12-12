// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Vox",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "vox", targets: ["Vox"])],
    targets: [
        .executableTarget(name: "Vox"),
        .testTarget(name: "VoxTests", dependencies: ["Vox"]),
    ],
    swiftLanguageModes: [.v5]
)
