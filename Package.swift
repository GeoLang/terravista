// swift-tools-version:6.0
import PackageDescription

let ffi: Target = Context.environment["TERRAVISTA_LOCAL_FFI"] == nil
    ? .binaryTarget(
        name: "TerraVistaFFI",
        url: "https://github.com/GeoLang/terravista/releases/download/v0.5.0/TerraVistaFFI.xcframework.zip",
        checksum: "0000000000000000000000000000000000000000000000000000000000000000")
    : .binaryTarget(name: "TerraVistaFFI", path: "ios/build/TerraVistaFFI.xcframework")

let package = Package(
    name: "TerraVista",
    platforms: [.iOS(.v16)],
    products: [.library(name: "TerraVista", targets: ["TerraVista"])],
    targets: [
        .target(name: "TerraVista", dependencies: ["TerraVistaFFI"], path: "ios/Sources/TerraVista"),
        ffi,
        .testTarget(
            name: "TerraVistaTests",
            dependencies: ["TerraVista"],
            path: "ios/Tests/TerraVistaTests",
            resources: [.copy("Fixtures")]),
    ]
)
