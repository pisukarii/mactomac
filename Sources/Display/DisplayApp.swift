import SwiftUI
import AppKit

final class DisplayAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        DisplayController.shared.start()
    }
    func applicationWillTerminate(_ notification: Notification) {
        DisplayController.shared.shutdown()
    }
}

@main
struct DisplayApp: App {
    @NSApplicationDelegateAdaptor(DisplayAppDelegate.self) var delegate
    @ObservedObject var controller = DisplayController.shared

    var body: some Scene {
        MenuBarExtra {
            DisplayPanel(c: controller)
        } label: {
            Image(systemName: controller.connectedName != nil ? "laptopcomputer.and.arrow.down" : "laptopcomputer")
        }
        .menuBarExtraStyle(.window)
    }
}

/// メニューバーのアイコンを押すと出る、小さい設定ウィンドウ
struct DisplayPanel: View {
    @ObservedObject var c: DisplayController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(c.connectedName != nil ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 8, height: 8)
                Text(c.status).font(.system(size: 13, weight: .semibold))
            }

            if !c.statsText.isEmpty {
                Text(c.statsText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }

            if c.connectedName != nil {
                Button(c.isHidden ? "MacBookの画面を表示" : "一時的に隠す（iMacに戻る）") { c.toggleHidden() }
                    .controlSize(.small)
            }

            Divider()

            Toggle("このキーボード・マウスでMacBookを操作", isOn: $c.forwardInput)
            Toggle("ログイン時に起動", isOn: $c.launchAtLogin)

            Text("⌃⌥⌘F で表示 / 非表示を切り替え")
                .font(.caption).foregroundStyle(.secondary)

            Divider()

            HStack {
                Text("MacToMac Display").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("終了") { NSApp.terminate(nil) }.controlSize(.small)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(14)
        .frame(width: 290)
    }
}
