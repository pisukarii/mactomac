import SwiftUI
import AppKit

final class SenderAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        SenderController.shared.start()
    }
    func applicationWillTerminate(_ notification: Notification) {
        SenderController.shared.shutdown()
    }
}

@main
struct SenderMain {
    static func main() {
        // 動作確認用: 仮想ディスプレイだけ作ってモード一覧を出して終わる
        if CommandLine.arguments.contains("--test-virtual-display") {
            TestVirtualDisplay.run()
            return
        }
        SenderApp.main()
    }
}

struct SenderApp: App {
    @NSApplicationDelegateAdaptor(SenderAppDelegate.self) var delegate
    @ObservedObject var controller = SenderController.shared

    var body: some Scene {
        MenuBarExtra {
            SenderPanel(c: controller)
        } label: {
            Image(systemName: controller.connectedName != nil ? "display.2" : "display")
        }
        .menuBarExtraStyle(.window)
    }
}

enum TestVirtualDisplay {
    static func run() {
        let args = CommandLine.arguments
        let w = args.count > 3 ? Int(args[2]) ?? 2560 : 2560
        let h = args.count > 3 ? Int(args[3]) ?? 1440 : 1440
        guard let vd = VirtualDisplay(name: "MacToMac Test", pointWidth: w, pointHeight: h, hiDPI: true,
                                      sizeInMillimeters: CGSize(width: 597, height: 336)) else {
            print("FAIL: apply settings")
            exit(1)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        print("displayID: \(vd.displayID)")
        print("before select:\n\(VirtualDisplay.describeModes(vd.displayID))")
        let ok = vd.selectBestMode()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        print("selectBestMode: \(ok)")
        print("pixel size: \(vd.currentPixelSize)")
        print("bounds: \(CGDisplayBounds(vd.displayID))")
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var n: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &n)
        print("active displays: \(ids.prefix(Int(n)))")
        _ = vd
        exit(0)
    }
}
