import Foundation
import CoreGraphics
import MacToMacShared

/// iMac から届いたキーボード・マウス操作を、MBP 上で本物の操作として発生させる。
/// (システム設定 → プライバシーとセキュリティ → アクセシビリティ の許可が必要)
final class InputInjector {
    private let source = CGEventSource(stateID: .hidSystemState)
    private var scrollRemainderX = 0.0
    private var scrollRemainderY = 0.0

    func inject(_ e: InputEvent, displayID: CGDirectDisplayID) {
        let b = CGDisplayBounds(displayID)
        let p = CGPoint(x: b.minX + min(max(e.x, 0), 0.9999) * b.width,
                        y: b.minY + min(max(e.y, 0), 0.9999) * b.height)

        switch e.kind {
        case .mouseMove:
            postMouse(.mouseMoved, at: p, button: .left, clickCount: 0)

        case .mouseDown:
            let (type, btn) = downType(e.button)
            postMouse(type, at: p, button: btn, clickCount: e.clickCount, otherButton: e.button)

        case .mouseUp:
            let (type, btn) = upType(e.button)
            postMouse(type, at: p, button: btn, clickCount: e.clickCount, otherButton: e.button)

        case .mouseDrag:
            let (type, btn) = dragType(e.button)
            postMouse(type, at: p, button: btn, clickCount: 0, otherButton: e.button)

        case .scroll:
            scrollRemainderX += e.dx
            scrollRemainderY += e.dy
            let ix = scrollRemainderX.rounded(.towardZero)
            let iy = scrollRemainderY.rounded(.towardZero)
            scrollRemainderX -= ix
            scrollRemainderY -= iy
            if ix == 0 && iy == 0 { return }
            guard let ev = CGEvent(scrollWheelEvent2Source: source, units: e.precise ? .pixel : .line,
                                   wheelCount: 2, wheel1: Int32(iy), wheel2: Int32(ix), wheel3: 0) else { return }
            if e.precise { ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) }
            ev.location = p
            ev.post(tap: .cghidEventTap)

        case .keyDown, .keyUp:
            guard let ev = CGEvent(keyboardEventSource: source, virtualKey: e.keyCode, keyDown: e.kind == .keyDown) else { return }
            ev.flags = CGEventFlags(rawValue: e.flags)
            ev.post(tap: .cghidEventTap)

        case .flagsChanged:
            guard let ev = CGEvent(keyboardEventSource: source, virtualKey: e.keyCode, keyDown: true) else { return }
            ev.type = .flagsChanged
            ev.flags = CGEventFlags(rawValue: e.flags)
            ev.post(tap: .cghidEventTap)
        }
    }

    private func postMouse(_ type: CGEventType, at p: CGPoint, button: CGMouseButton, clickCount: Int, otherButton: Int = 0) {
        guard let ev = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        if clickCount > 0 { ev.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount)) }
        if button == .center { ev.setIntegerValueField(.mouseEventButtonNumber, value: Int64(otherButton)) }
        ev.post(tap: .cghidEventTap)
    }

    private func downType(_ b: Int) -> (CGEventType, CGMouseButton) {
        switch b {
        case 0: return (.leftMouseDown, .left)
        case 1: return (.rightMouseDown, .right)
        default: return (.otherMouseDown, .center)
        }
    }
    private func upType(_ b: Int) -> (CGEventType, CGMouseButton) {
        switch b {
        case 0: return (.leftMouseUp, .left)
        case 1: return (.rightMouseUp, .right)
        default: return (.otherMouseUp, .center)
        }
    }
    private func dragType(_ b: Int) -> (CGEventType, CGMouseButton) {
        switch b {
        case 0: return (.leftMouseDragged, .left)
        case 1: return (.rightMouseDragged, .right)
        default: return (.otherMouseDragged, .center)
        }
    }
}
