// swift-tools-version: 6.2
import PackageDescription

// FuYao 扶摇 · macOS 壳
// 先运行 `scripts/build_rust.sh` 生成 Core/target/static/libfuyaffi.a；
// 打包成可授权麦克风与辅助功能的 .app 用 `scripts/package_app.sh`。
let package = Package(
    name: "FuYao",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "FuYao", targets: ["FuYao"]),
        .executable(name: "FuYaoKeys", targets: ["FuYaoKeys"]),
        .library(name: "FuYaoKit", targets: ["FuYaoKit"]),
    ],
    targets: [
        // 只处理帧、区间和修订。没有窗口、执行器、模型或密钥依赖。
        .target(name: "EditCore"),
        .testTarget(name: "EditCoreTests", dependencies: ["EditCore"]),
        // C 头文件与 Rust 静态库之间的桥。
        .target(name: "CoreFFI", path: "Sources/CoreFFI", publicHeadersPath: "include"),
        // 存取钥匙串的小帮手，不随版本变。
        .target(name: "KeyLink", path: "Sources/KeyLink"),
        .executableTarget(name: "FuYaoKeys", dependencies: ["KeyLink"], path: "Sources/FuYaoKeys", exclude: ["Info.plist"]),
        // 感知、执行、核验、语音与任务引擎。无界面，可单测。
        .target(
            name: "FuYaoKit",
            dependencies: ["CoreFFI", "KeyLink"],
            path: "Sources/FuYaoKit",
            linkerSettings: [
                .unsafeFlags(["-L../../Core/target/static", "-Xlinker", "-dead_strip"]),
                .linkedLibrary("fuyaffi"),
            ]
        ),
        .executableTarget(name: "FuYao", dependencies: ["FuYaoKit"], path: "Sources/FuYao"),
        .testTarget(name: "FuYaoKitTests", dependencies: ["FuYaoKit"], path: "Tests/FuYaoKitTests"),
    ],
    swiftLanguageModes: [.v6]
)
