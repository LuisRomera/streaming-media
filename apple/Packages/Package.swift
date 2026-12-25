// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MediaKitShared",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14), .tvOS(.v17), .watchOS(.v10)],
    products: [
        .library(name: "CoreModels", targets: ["CoreModels"]),
        .library(name: "ServerConfig", targets: ["ServerConfig"]),
        .library(name: "APIClient", targets: ["APIClient"]),
        .library(name: "ImagePipeline", targets: ["ImagePipeline"]),
        .library(name: "OfflineStore", targets: ["OfflineStore"]),
        .library(name: "MediaEngine", targets: ["MediaEngine"]),
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
        .library(name: "WidgetData", targets: ["WidgetData"]),
    ],
    targets: [
        .target(name: "CoreModels"),
        .target(name: "ServerConfig"),
        .target(name: "APIClient", dependencies: ["CoreModels", "ServerConfig"]),
        .target(name: "ImagePipeline"),
        .target(name: "WidgetData", dependencies: ["CoreModels"]),
        .target(name: "OfflineStore", dependencies: ["CoreModels", "APIClient"]),
        .target(name: "MediaEngine", dependencies: ["CoreModels", "APIClient"]),
        .target(name: "DesignSystem", dependencies: ["ImagePipeline"]),
        .testTarget(name: "CoreModelsTests", dependencies: ["CoreModels"], resources: [.copy("Fixtures")]),
        .testTarget(name: "ServerConfigTests", dependencies: ["ServerConfig"]),
        .testTarget(name: "APIClientTests", dependencies: ["APIClient"]),
        .testTarget(name: "ImagePipelineTests", dependencies: ["ImagePipeline"]),
        .testTarget(name: "OfflineStoreTests", dependencies: ["OfflineStore"]),
        .testTarget(name: "WidgetDataTests", dependencies: ["WidgetData"]),
        .testTarget(name: "MediaEngineTests", dependencies: ["MediaEngine"]),
    ],
    swiftLanguageModes: [.v6]
)
