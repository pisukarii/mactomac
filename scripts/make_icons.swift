// アプリアイコンを描いて 1024px の PNG を出力する
//   swift scripts/make_icons.swift <出力フォルダ>
//   → <出力フォルダ>/TX.png(MacBook が主役)と RX.png(iMac が主役)
import AppKit
import CoreGraphics

let S: CGFloat = 1024

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func rr(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

struct Theme {
    let top: UInt32
    let bottom: UInt32
    let laptopActive: Bool
}

func draw(_ theme: Theme, to url: URL) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

    // 背景(macOS のアイコン枠: 824px の角丸、影つき)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = rr(body, 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.30))
    ctx.addPath(bodyPath)
    ctx.setFillColor(color(theme.bottom))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: [color(theme.top), color(theme.bottom)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    // うっすら光沢
    let gloss = CGGradient(colorsSpace: cs, colors: [color(0xFFFFFF, 0.18), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gloss, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.midY), options: [])

    let screenGrad = CGGradient(colorsSpace: cs, colors: [color(theme.top), color(theme.bottom)] as CFArray, locations: [0, 1])!

    // ── iMac(奥・右) ──
    let dispActive = !theme.laptopActive
    let dispAlpha: CGFloat = dispActive ? 1 : 0.38
    let disp = CGRect(x: 330, y: 430, width: 500, height: 330)
    // スタンド
    ctx.setFillColor(color(0xFFFFFF, dispAlpha))
    let stand = CGMutablePath()
    stand.move(to: CGPoint(x: 545, y: 432))
    stand.addLine(to: CGPoint(x: 615, y: 432))
    stand.addLine(to: CGPoint(x: 635, y: 352))
    stand.addLine(to: CGPoint(x: 525, y: 352))
    stand.closeSubpath()
    ctx.addPath(stand)
    ctx.fillPath()
    ctx.addPath(rr(CGRect(x: 490, y: 336, width: 180, height: 22), 11))
    ctx.fillPath()
    // 本体
    ctx.addPath(rr(disp, 34))
    ctx.fillPath()
    // 画面
    let dispScreen = disp.insetBy(dx: 22, dy: 22)
    ctx.saveGState()
    ctx.addPath(rr(dispScreen, 14))
    ctx.clip()
    if dispActive {
        ctx.drawLinearGradient(screenGrad, start: CGPoint(x: 0, y: dispScreen.maxY), end: CGPoint(x: 0, y: dispScreen.minY), options: [])
        // 画面の中に「映っている MacBook の窓」
        ctx.setFillColor(color(0xFFFFFF, 0.85))
        ctx.addPath(rr(CGRect(x: dispScreen.minX + 40, y: dispScreen.maxY - 120, width: 190, height: 88), 10))
        ctx.fillPath()
        ctx.setFillColor(color(0xFFFFFF, 0.55))
        ctx.addPath(rr(CGRect(x: dispScreen.minX + 250, y: dispScreen.maxY - 200, width: 170, height: 150), 10))
        ctx.fillPath()
    } else {
        ctx.setBlendMode(.clear)
        ctx.fill(dispScreen)
        ctx.setBlendMode(.normal)
        ctx.drawLinearGradient(screenGrad, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    }
    ctx.restoreGState()

    // ── MacBook(手前・左) ──
    let lapActive = theme.laptopActive
    let lapScreenOuter = CGRect(x: 190, y: 300, width: 380, height: 250)
    let lapBase = CGRect(x: 150, y: 268, width: 460, height: 34)

    // 奥と重なる所を背景色で縁取りして、手前にあるように見せる
    ctx.saveGState()
    ctx.setStrokeColor(color(theme.bottom))
    ctx.setLineWidth(26)
    ctx.addPath(rr(lapScreenOuter, 26))
    ctx.strokePath()
    ctx.addPath(rr(lapBase, 17))
    ctx.strokePath()
    ctx.setFillColor(color(theme.bottom))
    ctx.addPath(rr(lapScreenOuter, 26))
    ctx.fillPath()
    ctx.restoreGState()

    let lapAlpha: CGFloat = lapActive ? 1 : 0.38
    ctx.setFillColor(color(0xFFFFFF, lapAlpha))
    ctx.addPath(rr(lapScreenOuter, 26))
    ctx.fillPath()
    ctx.addPath(rr(lapBase, 17))
    ctx.fillPath()

    let lapScreen = lapScreenOuter.insetBy(dx: 18, dy: 18)
    ctx.saveGState()
    ctx.addPath(rr(lapScreen, 10))
    ctx.clip()
    if lapActive {
        ctx.drawLinearGradient(screenGrad, start: CGPoint(x: 0, y: lapScreen.maxY), end: CGPoint(x: 0, y: lapScreen.minY), options: [])
        // 送り出す矢印
        ctx.setStrokeColor(color(0xFFFFFF))
        ctx.setLineWidth(26)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let cy = lapScreen.midY
        ctx.move(to: CGPoint(x: lapScreen.minX + 90, y: cy))
        ctx.addLine(to: CGPoint(x: lapScreen.maxX - 90, y: cy))
        ctx.move(to: CGPoint(x: lapScreen.maxX - 140, y: cy + 50))
        ctx.addLine(to: CGPoint(x: lapScreen.maxX - 90, y: cy))
        ctx.addLine(to: CGPoint(x: lapScreen.maxX - 140, y: cy - 50))
        ctx.strokePath()
    } else {
        ctx.setFillColor(color(theme.bottom))
        ctx.fill(lapScreen)
    }
    ctx.restoreGState()
    // 底面のくぼみ
    ctx.setFillColor(color(theme.bottom, lapActive ? 0.5 : 0.3))
    ctx.addPath(rr(CGRect(x: lapBase.midX - 55, y: lapBase.maxY - 12, width: 110, height: 12), 6))
    ctx.fillPath()

    ctx.restoreGState()

    let img = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: img)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
draw(Theme(top: 0x6A8DFF, bottom: 0x3B37D6, laptopActive: true), to: out.appendingPathComponent("TX.png"))
draw(Theme(top: 0x3FDCC4, bottom: 0x0E8A9C, laptopActive: false), to: out.appendingPathComponent("RX.png"))
print("ok")
