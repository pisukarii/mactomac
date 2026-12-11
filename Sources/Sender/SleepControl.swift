import Foundation
import IOKit.pwr_mgt
import AppKit

/// 接続中だけスリープを止める。
/// ・画面/システムのアイドルスリープ → IOPMAssertion(権限いらない)
/// ・蓋を閉じたときのスリープ → `pmset -a disablesleep 1`(管理者権限が必要。初回セットアップで
///   このコマンドだけパスワードなしで実行できるよう /etc/sudoers.d/mactomac を置く)
enum SleepControl {
    private static var assertions: [IOPMAssertionID] = []
    private static var lidDisabled = false

    static let sudoersPath = "/etc/sudoers.d/mactomac"

    static func begin(keepAwakeWithLidClosed: Bool) {
        if assertions.isEmpty {
            for type in [kIOPMAssertionTypePreventUserIdleDisplaySleep, kIOPMAssertionTypePreventUserIdleSystemSleep] {
                var id: IOPMAssertionID = 0
                if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                               "MacToMac: iMacに画面を送信中" as CFString, &id) == kIOReturnSuccess {
                    assertions.append(id)
                }
            }
        }
        if keepAwakeWithLidClosed && !lidDisabled && isLidSetupInstalled() {
            lidDisabled = runPmset(disable: true)
        }
    }

    static func end() {
        for id in assertions { IOPMAssertionRelease(id) }
        assertions.removeAll()
        if lidDisabled {
            _ = runPmset(disable: false)
            lidDisabled = false
        }
    }

    /// 前回アプリが落ちて disablesleep=1 のまま残っていた場合に戻す
    static func resetAtLaunch() {
        if isLidSetupInstalled() { _ = runPmset(disable: false) }
    }

    static func isLidSetupInstalled() -> Bool {
        FileManager.default.fileExists(atPath: sudoersPath)
            || run("/usr/bin/sudo", ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", "1"]) == 0
    }

    /// 管理者パスワードを聞かれる。成功したら true
    static func installLidSetup() -> Bool {
        let user = NSUserName()
        guard user.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else { return false }
        let rule = "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
        let shell = "TMP=$(mktemp) && echo '\(rule)' > \"$TMP\" && /usr/sbin/visudo -cf \"$TMP\" && /usr/bin/install -m 0440 -o root -g wheel \"$TMP\" \(sudoersPath); RC=$?; rm -f \"$TMP\"; exit $RC"
        let script = "do shell script \"\(shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        if let error { NSLog("MacToMac: セットアップ失敗 \(error)") }
        return error == nil && isLidSetupInstalled()
    }

    /// 削除(管理者パスワードを聞かれる)
    static func uninstallLidSetup() {
        _ = runPmset(disable: false)
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"rm -f \(sudoersPath)\" with administrator privileges")?.executeAndReturnError(&error)
    }

    @discardableResult
    private static func runPmset(disable: Bool) -> Bool {
        run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", disable ? "1" : "0"]) == 0
    }

    private static func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
