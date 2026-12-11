import Foundation
import Network

/// Bonjour のサービス名。受信側(iMac)が公開し、送信側(MBP)が探す。
public let macToMacServiceType = "_mactomac._tcp"
public let macToMacProtocolVersion = 1

/// メッセージの種類。1バイトの種類 + 4バイト(ビッグエンディアン)の長さ + 本体 で送る。
public enum MsgType: UInt8 {
    case hello = 1            // 受信→送信: 画面の情報(JSON)
    case streamConfig = 2     // 送信→受信: これから送る映像のサイズ(JSON)
    case formatDesc = 3       // 送信→受信: コーデックのパラメータセット
    case videoFrame = 4       // 送信→受信: 圧縮済みフレーム
    case input = 5            // 受信→送信: キーボード・マウス(JSON)
    case keyframeRequest = 6  // 受信→送信: キーフレームをすぐ送って
}

public struct HelloInfo: Codable {
    public var name: String
    public var pointWidth: Int
    public var pointHeight: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var mmWidth: Double
    public var mmHeight: Double
    public var hevcDecode: Bool
    public var protocolVersion: Int

    public init(name: String, pointWidth: Int, pointHeight: Int, pixelWidth: Int, pixelHeight: Int,
                mmWidth: Double, mmHeight: Double, hevcDecode: Bool, protocolVersion: Int) {
        self.name = name
        self.pointWidth = pointWidth
        self.pointHeight = pointHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.mmWidth = mmWidth
        self.mmHeight = mmHeight
        self.hevcDecode = hevcDecode
        self.protocolVersion = protocolVersion
    }
}

public struct StreamConfig: Codable {
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var codec: String  // "hevc" / "h264"
    public var senderName: String

    public init(pixelWidth: Int, pixelHeight: Int, codec: String, senderName: String) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.codec = codec
        self.senderName = senderName
    }
}

public struct InputEvent: Codable {
    public enum Kind: String, Codable {
        case mouseMove, mouseDown, mouseUp, mouseDrag, scroll, keyDown, keyUp, flagsChanged
    }
    public var kind: Kind
    /// 映像内の位置(0〜1、左上が原点)
    public var x: Double = 0
    public var y: Double = 0
    public var button: Int = 0
    public var clickCount: Int = 1
    public var dx: Double = 0
    public var dy: Double = 0
    public var precise: Bool = false
    public var keyCode: UInt16 = 0
    public var flags: UInt64 = 0

    public init(kind: Kind) { self.kind = kind }
}

public enum VideoCodecID: UInt8 {
    case h264 = 0
    case hevc = 1
}

// MARK: - バイト列ヘルパー

public extension Data {
    mutating func appendBE(_ v: UInt32) {
        var b = v.bigEndian
        Swift.withUnsafeBytes(of: &b) { append(contentsOf: $0) }
    }
    mutating func appendBE(_ v: UInt64) {
        var b = v.bigEndian
        Swift.withUnsafeBytes(of: &b) { append(contentsOf: $0) }
    }
}

public struct ByteReader {
    private let bytes: [UInt8]
    private var offset = 0
    public init(_ data: Data) { bytes = [UInt8](data) }

    public var remaining: Int { bytes.count - offset }

    public mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return bytes[offset]
    }
    public mutating func u32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        var v: UInt32 = 0
        for i in 0..<4 { v = v << 8 | UInt32(bytes[offset + i]) }
        offset += 4
        return v
    }
    public mutating func u64() -> UInt64? {
        guard remaining >= 8 else { return nil }
        var v: UInt64 = 0
        for i in 0..<8 { v = v << 8 | UInt64(bytes[offset + i]) }
        offset += 8
        return v
    }
    public mutating func take(_ n: Int) -> Data? {
        guard n >= 0, remaining >= n else { return nil }
        defer { offset += n }
        return Data(bytes[offset..<offset + n])
    }
    public mutating func rest() -> Data {
        defer { offset = bytes.count }
        return Data(bytes[offset...])
    }
}

// MARK: - 接続パラメータ

/// 遅延を減らし、ケーブルが抜けたらすぐ気づくための TCP 設定。
public func makeMacToMacParameters() -> NWParameters {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = true
    tcp.keepaliveIdle = 2
    tcp.keepaliveInterval = 1
    tcp.keepaliveCount = 3
    tcp.connectionTimeout = 5
    let params = NWParameters(tls: nil, tcp: tcp)
    params.serviceClass = .interactiveVideo
    return params
}
