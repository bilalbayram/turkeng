// swift-tools-version: 6.0
import PackageDescription

#if TUIST
    import struct ProjectDescription.PackageSettings

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:],
        // Raise dependencies' deployment targets so they build against the
        // current macOS SDK (HotKey ships a 10.13 target the SDK rejects).
        baseSettings: .settings(base: ["MACOSX_DEPLOYMENT_TARGET": "15.0"])
    )
#endif

let package = Package(
    name: "turkeng",
    dependencies: [
        .package(url: "https://github.com/soffes/HotKey", from: "0.2.1"),
    ]
)
