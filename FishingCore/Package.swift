// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FishingCore",
    platforms: [
        .iOS(.v26),
        .watchOS(.v26),
        // macOS はテスト実行ホスト専用の宣言（製品ターゲットは iOS / watchOS のみ）。
        // CI ランナー（macos-15）の OS でテストバンドルを実行できるよう、
        // 下限はランナー OS 以下に保つ（v26 にすると deployment target 不一致で実行不可）。
        .macOS(.v15)
    ],
    products: [
        .library(name: "FishingCore", targets: ["FishingCore"])
    ],
    targets: [
        .target(name: "FishingCore"),
        .testTarget(
            name: "FishingCoreTests",
            dependencies: ["FishingCore"],
            resources: [.copy("Fixtures")]
        )
    ]
)
