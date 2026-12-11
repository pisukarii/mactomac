// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacToMac",
    platforms: [.macOS(.v13)],
    targets: [
        // 非公開API CGVirtualDisplay の宣言だけを持つ ObjC ターゲット
        .target(
            name: "CGVirtualDisplayPrivate",
            path: "Sources/CGVirtualDisplayPrivate"
        ),
        // 送受信で共通の通信プロトコル
        .target(
            name: "MacToMacShared",
            path: "Sources/Shared"
        ),
        // MBP 側：仮想ディスプレイを作って映像を送る
        .executableTarget(
            name: "MacToMacSender",
            dependencies: ["MacToMacShared", "CGVirtualDisplayPrivate"],
            path: "Sources/Sender",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        // iMac 側：映像を全画面で表示し、キーボード・マウスを送り返す
        .executableTarget(
            name: "MacToMacDisplay",
            dependencies: ["MacToMacShared"],
            path: "Sources/Display",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("IOKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
