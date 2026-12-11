import Foundation
import CoreGraphics
import CGVirtualDisplayPrivate

/// macOS に「本物のモニターが1枚増えた」と思わせる仮想ディスプレイ。
/// このオブジェクトを手放すとディスプレイも消える。
final class VirtualDisplay {
    private let display: CGVirtualDisplay
    let pointWidth: Int
    let pointHeight: Int
    let hiDPI: Bool

    var displayID: CGDirectDisplayID { display.displayID }

    /// main スレッドで呼ぶこと
    init?(name: String, pointWidth: Int, pointHeight: Int, hiDPI: Bool, sizeInMillimeters: CGSize, refreshRate: Double = 60) {
        self.pointWidth = pointWidth
        self.pointHeight = pointHeight
        self.hiDPI = hiDPI
        let scale = hiDPI ? 2 : 1

        let desc = CGVirtualDisplayDescriptor()
        desc.setDispatchQueue(DispatchQueue.main)
        desc.name = name
        desc.maxPixelsWide = UInt32(pointWidth * scale)
        desc.maxPixelsHigh = UInt32(pointHeight * scale)
        desc.sizeInMillimeters = sizeInMillimeters
        // 毎回同じIDにすると、ディスプレイの配置(左右など)を macOS が覚えてくれる
        desc.vendorID = 0x4D32
        desc.productID = 0x4D01
        desc.serialNum = 0x0001
        desc.terminationHandler = { _, _ in }

        let display = CGVirtualDisplay(descriptor: desc)

        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = hiDPI ? 1 : 0
        var modes = [CGVirtualDisplayMode(width: UInt(pointWidth * scale), height: UInt(pointHeight * scale), refreshRate: refreshRate)]
        if hiDPI {
            modes.append(CGVirtualDisplayMode(width: UInt(pointWidth), height: UInt(pointHeight), refreshRate: refreshRate))
        }
        settings.modes = modes
        guard display.apply(settings) else { return nil }
        self.display = display
    }

    /// 目的の解像度(Retina なら 2倍のピクセル)のモードを選ぶ
    @discardableResult
    func selectBestMode() -> Bool {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode] else { return false }
        let wantPixels = hiDPI ? pointWidth * 2 : pointWidth
        guard let target = modes.first(where: { $0.width == pointWidth && $0.height == pointHeight && $0.pixelWidth == wantPixels }) else {
            return false
        }
        if let current = CGDisplayCopyDisplayMode(displayID),
           current.width == target.width, current.pixelWidth == target.pixelWidth {
            return true
        }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return false }
        CGConfigureDisplayWithDisplayMode(config, displayID, target, nil)
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    /// 今の実ピクセル数
    var currentPixelSize: (Int, Int) {
        guard let mode = CGDisplayCopyDisplayMode(displayID) else {
            let s = hiDPI ? 2 : 1
            return (pointWidth * s, pointHeight * s)
        }
        return (mode.pixelWidth, mode.pixelHeight)
    }

    static func describeModes(_ id: CGDirectDisplayID) -> String {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode]) ?? []
        let cur = CGDisplayCopyDisplayMode(id)
        var lines = modes.map { "  \($0.width)x\($0.height) px \($0.pixelWidth)x\($0.pixelHeight) @\($0.refreshRate)" }
        lines.append("  current: \(cur.map { "\($0.width)x\($0.height) px \($0.pixelWidth)x\($0.pixelHeight)" } ?? "nil")")
        return lines.joined(separator: "\n")
    }
}
