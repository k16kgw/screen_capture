// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LectureCapture",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "LectureCapture", targets: ["LectureCapture"]),
        .executable(name: "lccli", targets: ["lccli"]),
        .library(name: "LectureCaptureCore", targets: ["LectureCaptureCore"]),
    ],
    targets: [
        // 録画・イベント収集・編集モデル・レンダリング・出力（UI非依存）
        .target(
            name: "LectureCaptureCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // SwiftUIアプリ本体
        .executableTarget(
            name: "LectureCapture",
            dependencies: ["LectureCaptureCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // 録画権限なしでレンダリング・出力を試験するためのCLI
        .executableTarget(
            name: "lccli",
            dependencies: ["LectureCaptureCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "LectureCaptureCoreTests",
            dependencies: ["LectureCaptureCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
