import AppKit
import AVFoundation
import MacToMacShared

/// 全画面の映像表示 + マウス操作の取り込み
final class VideoView: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()
    var videoSize = CGSize(width: 16, height: 9)
    var forwardInput = true
    var onInput: ((InputEvent) -> Void)?
    private var trackingArea: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { displayLayer }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    /// 失敗状態なら false(呼び出し側でキーフレームを頼む)
    func enqueue(_ sb: CMSampleBuffer) -> Bool {
        if displayLayer.status == .failed {
            displayLayer.flush()
            return false
        }
        displayLayer.enqueue(sb)
        return true
    }

    func flush() { displayLayer.flushAndRemoveImage() }

    // MARK: マウス

    private func normalized(_ e: NSEvent) -> (Double, Double) {
        let p = convert(e.locationInWindow, from: nil)
        let r = AVMakeRect(aspectRatio: videoSize, insideRect: bounds)
        guard r.width > 0, r.height > 0 else { return (0, 0) }
        let x = (p.x - r.minX) / r.width
        let y = 1 - (p.y - r.minY) / r.height  // NSView は下が原点なので反転
        return (min(max(x, 0), 1), min(max(y, 0), 1))
    }

    private func sendMouse(_ kind: InputEvent.Kind, _ e: NSEvent, button: Int = 0) {
        guard forwardInput else { return }
        var ev = InputEvent(kind: kind)
        (ev.x, ev.y) = normalized(e)
        ev.button = button
        ev.clickCount = e.clickCount
        onInput?(ev)
    }

    override func mouseMoved(with e: NSEvent) { sendMouse(.mouseMove, e) }
    override func mouseDown(with e: NSEvent) { sendMouse(.mouseDown, e, button: 0) }
    override func mouseUp(with e: NSEvent) { sendMouse(.mouseUp, e, button: 0) }
    override func mouseDragged(with e: NSEvent) { sendMouse(.mouseDrag, e, button: 0) }
    override func rightMouseDown(with e: NSEvent) { sendMouse(.mouseDown, e, button: 1) }
    override func rightMouseUp(with e: NSEvent) { sendMouse(.mouseUp, e, button: 1) }
    override func rightMouseDragged(with e: NSEvent) { sendMouse(.mouseDrag, e, button: 1) }
    override func otherMouseDown(with e: NSEvent) { sendMouse(.mouseDown, e, button: e.buttonNumber) }
    override func otherMouseUp(with e: NSEvent) { sendMouse(.mouseUp, e, button: e.buttonNumber) }
    override func otherMouseDragged(with e: NSEvent) { sendMouse(.mouseDrag, e, button: e.buttonNumber) }

    override func scrollWheel(with e: NSEvent) {
        guard forwardInput else { return }
        var ev = InputEvent(kind: .scroll)
        (ev.x, ev.y) = normalized(e)
        ev.precise = e.hasPreciseScrollingDeltas
        ev.dx = e.scrollingDeltaX
        ev.dy = e.scrollingDeltaY
        onInput?(ev)
    }

    // キー入力は DisplayController のイベントモニタでまとめて扱う(⌘付きも漏らさないため)
    override func keyDown(with event: NSEvent) {}
    override func keyUp(with event: NSEvent) {}
}

final class DisplayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
