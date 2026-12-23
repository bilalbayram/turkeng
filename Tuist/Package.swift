// swift-tools-version: 6.0
import PackageDescription

#if TUIST
    import struct ProjectDescription.PackageSettings

    let packageSettings = PackageSettings(
        productTypes: [:],
        // Override HotKey's 10.13 target deployment target so Debug and Release builds
        // resolve cleanly against modern macOS SDKs.
        baseSettings: .settings(base: ["MACOSX_DEPLOYMENT_TARGET": "15.0"]),
        targetSettings: [
            "HotKey": .settings(base: ["MACOSX_DEPLOYMENT_TARGET": "15.0"])
        ]
    )
#endif

let package = Package(
    name: "turkeng",
    dependencies: [
        .package(url: "https://github.com/soffes/HotKey", from: "0.2.1"),
    ]
)
