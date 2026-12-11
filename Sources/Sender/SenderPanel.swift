import SwiftUI
import AppKit

/// メニューバーのアイコンを押すと出る、小さい設定ウィンドウ
struct SenderPanel: View {
    @ObservedObject var c: SenderController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 状態
            HStack(spacing: 8) {
                Circle()
                    .fill(c.connectedName != nil ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 8, height: 8)
                Text(c.status).font(.system(size: 13, weight: .semibold))
            }
            if !c.detailText.isEmpty {
                Text(c.detailText).font(.caption).foregroundStyle(.secondary)
            }
            if !c.statsText.isEmpty {
                Text(c.statsText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let err = c.errorText {
                Text(err).font(.caption).foregroundStyle(.red)
            }

            Divider()

            HStack {
                Text("接続方法")
                Spacer()
                Picker("", selection: $c.connectMode) {
                    Text("Thunderboltのみ").tag(ConnectMode.thunderbolt)
                    Text("ケーブル（TB / LAN）").tag(ConnectMode.wired)
                    Text("自動（Wi-Fiも可）").tag(ConnectMode.any)
                }
                .labelsHidden()
                .fixedSize()
            }

            HStack {
                Text("画質")
                Spacer()
                Picker("", selection: $c.quality) {
                    Text("Retina（最高画質・重い）").tag(Quality.retina)
                    Text("バランス（おすすめ）").tag(Quality.balanced)
                    Text("標準（軽い）").tag(Quality.standard)
                }
                .labelsHidden()
                .fixedSize()
            }

            HStack {
                Text("ビットレート")
                Spacer()
                Picker("", selection: $c.bitrateMbps) {
                    Text("30 Mbps").tag(30)
                    Text("60 Mbps").tag(60)
                    Text("100 Mbps").tag(100)
                    Text("200 Mbps").tag(200)
                    Text("300 Mbps（ケーブル向け）").tag(300)
                    Text("500 Mbps（ケーブル向け）").tag(500)
                }
                .labelsHidden()
                .fixedSize()
            }

            Toggle("蓋を閉じても動かす", isOn: $c.keepAwakeWithLidClosed)
            if c.keepAwakeWithLidClosed && !c.lidSetupInstalled {
                VStack(alignment: .leading, spacing: 4) {
                    Text("蓋を閉じた時のスリープ防止には、最初に一度だけ管理者パスワードが必要です。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("初回セットアップ…") { c.installLidSetup() }
                        .controlSize(.small)
                }
            }

            Toggle("ログイン時に起動", isOn: $c.launchAtLogin)

            Divider()

            PermissionRow(title: "画面収録", ok: c.screenRecordingOK) { c.requestScreenRecording() }
            PermissionRow(title: "アクセシビリティ（iMacから操作）", ok: c.accessibilityOK) { c.requestAccessibility() }

            Divider()

            HStack {
                Text("MacToMac").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("終了") { NSApp.terminate(nil) }
                    .controlSize(.small)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(14)
        .frame(width: 300)
        .onAppear { c.refreshPermissions() }
    }
}

struct PermissionRow: View {
    let title: String
    let ok: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(ok ? Color.green : Color.orange)
            Text(title).font(.caption)
            Spacer()
            if !ok {
                Button("許可する") { action() }.controlSize(.mini)
            }
        }
    }
}
