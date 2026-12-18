// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Findx",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "Findx", targets: ["Findx"])],
    dependencies: [.package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0")],
    targets: [
        .target(name: "CArchive", linkerSettings: [.linkedLibrary("archive")]),
        .executableTarget(name: "Findx", dependencies: ["CArchive", .product(name: "Markdown", package: "swift-markdown")], linkerSettings: [.linkedFramework("QuickLookUI"), .linkedFramework("Quartz")]),
        .testTarget(name: "FindxTests", dependencies: ["Findx"])
    ],
    swiftLanguageModes: [.v5]
)
