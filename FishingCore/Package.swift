// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FishingCore",
    platforms: [
        .iOS(.v26),
        .watchOS(.v26),
        // テストを Mac 上の Xcode で実行するために宣言する（製品ターゲットは iOS / watchOS のみ）
        .macOS(.v26)
    ],
    products: [
        .library(name: "FishingCore", targets: ["FishingCore"])
    ],
    targets: [
        .target(name: "FishingCore"),
        .testTarget(name: "FishingCoreTests", dependencies: ["FishingCore"])
    ]
)
