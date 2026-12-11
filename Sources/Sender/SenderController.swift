import Foundation
import AppKit
import Network
import ScreenCaptureKit
import ServiceManagement
import SystemConfiguration
import MacToMacShared

private let debugEnabled = ProcessInfo.processInfo.environment["MACTOMAC_DEBUG"] == "1"
func debugLog(_ s: String) { if debugEnabled { NSLog("MacToMac: \(s)") } }

enum Quality: String, CaseIterable, Identifiable {
    /// Retina で作って、5K のまま送る(いちばん重い)
    case retina
    /// Retina で作って、4K 相当(75%)に縮めて送る。iMac 側で引き伸ばす
    case balanced
    /// 等倍(Retina なし)。いちばん軽い
    case standard
    var id: String { rawValue }

    var label: String {
        switch self {
        case .retina: return "Retina"
        case .balanced: return "バランス"
        case .standard: return "標準"
        }
    }
}

/// iMac までの経路。数字が大きいほど速い。
enum Route: Int, Comparable {
    case loopback = 0, wifi = 1, lan = 2, thunderbolt = 3
    static func < (a: Route, b: Route) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .thunderbolt: return "Thunderbolt"
        case .lan: return "LANケーブル"
        case .wifi: return "Wi-Fi"
        case .loopback: return "このMac"
        }
    }

    /// Thunderbolt Bridge を構成する en1/en2 など(LAN と見分けるため)
    private static let thunderboltPorts: Set<String> = {
        var names: Set<String> = []
        for iface in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? [] {
            if let name = SCNetworkInterfaceGetBSDName(iface) as String?,
               let display = SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?,
               display.contains("Thunderbolt") {
                names.insert(name)
            }
        }
        return names
    }()

    static func of(_ i: NWInterface) -> Route? {
        let n = i.name
        if n.hasPrefix("bridge") || thunderboltPorts.contains(n) { return .thunderbolt }
        if i.type == .loopback { return .loopback }
        if i.type == .wifi { return .wifi }
        if i.type == .wiredEthernet && n.hasPrefix("en") { return .lan }
        return nil  // VPN や仮想インターフェースは使わない
    }
}

/// どの経路なら繋いでいいか
enum ConnectMode: String, CaseIterable, Identifiable {
    case thunderbolt, wired, any
    var id: String { rawValue }

    func allows(_ r: Route) -> Bool {
        switch self {
        case .thunderbolt: return r == .thunderbolt
        case .wired: return r >= .lan
        case .any: return true
        }
    }

    var waitingText: String {
        switch self {
        case .thunderbolt: return "iMacは見えていますが、Thunderboltで繋がっていません"
        case .wired: return "iMacは見えていますが、ケーブル（Thunderbolt / LAN）で繋がっていません"
        case .any: return "iMacを探しています…"
        }
    }
}

/// MBP 側の司令塔。iMac を探す → つながったら仮想ディスプレイを作って送る → 切れたら片付ける。
/// 状態はすべて main スレッドで触る。
final class SenderController: ObservableObject {
    static let shared = SenderController()

    // 表示用
    @Published var status = "iMacを探しています…" { didSet { debugLog("status: \(status)") } }
    @Published var connectedName: String?
    @Published var detailText = ""
    @Published var errorText: String? { didSet { if let errorText { debugLog("error: \(errorText)") } } }
    @Published var screenRecordingOK = CGPreflightScreenCaptureAccess()
    @Published var accessibilityOK = AXIsProcessTrusted()
    @Published var lidSetupInstalled = false

    // 設定
    @Published var connectMode: ConnectMode { didSet { save(); if oldValue != connectMode { reconnect(); tryConnect() } } }
    @Published var quality: Quality { didSet { save(); if oldValue != quality { reconnect() } } }
    @Published var bitrateMbps: Int { didSet { save(); applyBitrate() } }
    @Published var keepAwakeWithLidClosed: Bool { didSet { save() } }
    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                errorText = "ログイン項目を変更できません: \(error.localizedDescription)"
            }
        }
    }

    private let netQueue = DispatchQueue(label: "mactomac.net", qos: .userInteractive)
    private var browser: NWBrowser?
    private var results: [NWBrowser.Result] = []
    private var conn: FramedConnection?
    private var session: StreamSession?
    private var virtualDisplay: VirtualDisplay?
    private let injector = InputInjector()
    private var retryTimer: Timer?
    private var started = false
    private var currentRoute: Route?

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: ["quality": Quality.balanced.rawValue, "bitrateMbps": 60, "keepAwakeWithLidClosed": true])
        if let raw = d.string(forKey: "connectMode"), let m = ConnectMode(rawValue: raw) {
            connectMode = m
        } else if d.object(forKey: "thunderboltOnly") != nil {
            // 旧設定「Thunderboltの時だけ繋ぐ」から引き継ぐ
            connectMode = d.bool(forKey: "thunderboltOnly") ? .thunderbolt : .any
        } else {
            connectMode = .wired
        }
        quality = Quality(rawValue: d.string(forKey: "quality") ?? "") ?? .balanced
        bitrateMbps = d.integer(forKey: "bitrateMbps")
        keepAwakeWithLidClosed = d.bool(forKey: "keepAwakeWithLidClosed")
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func start() {
        guard !started else { return }
        started = true
        SleepControl.resetAtLaunch()
        refreshPermissions()
        startBrowsing()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.tryConnect()
        }
    }

    func shutdown() {
        teardown(reason: nil)
        SleepControl.end()
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(connectMode.rawValue, forKey: "connectMode")
        d.removeObject(forKey: "thunderboltOnly")
        d.set(quality.rawValue, forKey: "quality")
        d.set(bitrateMbps, forKey: "bitrateMbps")
        d.set(keepAwakeWithLidClosed, forKey: "keepAwakeWithLidClosed")
    }

    func refreshPermissions() {
        screenRecordingOK = CGPreflightScreenCaptureAccess()
        accessibilityOK = AXIsProcessTrusted()
        lidSetupInstalled = SleepControl.isLidSetupInstalled()
    }

    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
        refreshPermissions()
    }

    func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
        refreshPermissions()
    }

    func installLidSetup() {
        lidSetupInstalled = SleepControl.installLidSetup()
        if !lidSetupInstalled { errorText = "セットアップできませんでした" }
    }

    // MARK: - 探す

    private func startBrowsing() {
        let params = NWParameters()
        params.includePeerToPeer = false
        let b = NWBrowser(for: .bonjour(type: macToMacServiceType, domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            DispatchQueue.main.async {
                debugLog("browse: " + results.map { "\($0.endpoint) \($0.interfaces.map(\.name))" }.joined(separator: ", "))
                self?.results = Array(results)
                self?.tryConnect()
            }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                DispatchQueue.main.async { self?.restartBrowsing() }
            }
        }
        b.start(queue: netQueue)
        browser = b
    }

    private func restartBrowsing() {
        browser?.cancel()
        browser = nil
        results = []
        if conn != nil { reconnect() }
        startBrowsing()
    }

    private func reconnect() {
        teardown(reason: nil)
    }

    /// 今の設定で使える、いちばん速い経路
    private func bestCandidate() -> (NWBrowser.Result, NWInterface, Route)? {
        var best: (NWBrowser.Result, NWInterface, Route)?
        for r in results {
            for iface in r.interfaces {
                guard let route = Route.of(iface), connectMode.allows(route) else { continue }
                if best == nil || route > best!.2 { best = (r, iface, route) }
            }
        }
        return best
    }

    private func tryConnect() {
        let best = bestCandidate()
        if conn != nil {
            // Wi-Fi で繋がっている時にケーブルが挿されたら、速い方へ乗り換える
            if connectedName != nil, let best, let current = currentRoute, best.2 > current {
                debugLog("route upgrade: \(current.label) → \(best.2.label)")
                teardown(reason: nil)
                connect(to: best.0.endpoint, via: best.1, route: best.2)
            }
            return
        }
        if let best {
            connect(to: best.0.endpoint, via: best.1, route: best.2)
        } else if connectedName == nil {
            status = results.isEmpty ? "iMacを探しています…" : connectMode.waitingText
        }
    }

    // MARK: - 接続

    private func connect(to endpoint: NWEndpoint, via iface: NWInterface, route: Route) {
        let params = makeMacToMacParameters()
        params.requiredInterface = iface
        let c = FramedConnection(NWConnection(to: endpoint, using: params), queue: netQueue)
        conn = c
        currentRoute = route
        debugLog("connect via \(iface.name) (\(route.label))")
        status = "接続しています…"
        errorText = nil

        c.onMessage = { [weak self, weak c] type, data in
            guard let self, let c else { return }
            switch type {
            case .hello:
                guard let hello = try? JSONDecoder().decode(HelloInfo.self, from: data) else { return }
                DispatchQueue.main.async {
                    guard self.conn === c else { return }
                    self.startSession(hello: hello, connection: c)
                }
            case .input:
                guard let ev = try? JSONDecoder().decode(InputEvent.self, from: data) else { return }
                DispatchQueue.main.async {
                    guard self.conn === c, let vd = self.virtualDisplay else { return }
                    self.injector.inject(ev, displayID: vd.displayID)
                }
            case .keyframeRequest:
                DispatchQueue.main.async {
                    guard self.conn === c else { return }
                    self.session?.forceKeyframe()
                }
            default:
                break
            }
        }
        c.onClose = { [weak self, weak c] in
            DispatchQueue.main.async {
                guard let self, self.conn === c else { return }
                self.teardown(reason: nil)
            }
        }
        c.start()
    }

    private func startSession(hello: HelloInfo, connection c: FramedConnection) {
        guard session == nil else { return }
        refreshPermissions()
        if !screenRecordingOK {
            errorText = "「画面収録」の許可が必要です"
        }

        let codec: VideoCodecID = hello.hevcDecode ? .hevc : .h264
        let receiverIsRetina = hello.pixelWidth >= hello.pointWidth * 2 - 2
        let hiDPI = quality != .standard && receiverIsRetina
        let quality = self.quality

        let name = "MacToMac (\(hello.name))"
        guard let vd = VirtualDisplay(name: name, pointWidth: hello.pointWidth, pointHeight: hello.pointHeight,
                                      hiDPI: hiDPI, sizeInMillimeters: CGSize(width: hello.mmWidth, height: hello.mmHeight)) else {
            errorText = "仮想ディスプレイを作れませんでした"
            c.close()
            return
        }
        virtualDisplay = vd

        // ディスプレイが現れてからモードを確定して取り込み開始
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.conn === c, self.virtualDisplay === vd else { return }
            vd.selectBestMode()
            var (pw, ph) = vd.currentPixelSize
            // 送る大きさ(取り込み時に縮める)
            var scale = 1.0
            if hiDPI && quality == .balanced { scale = 0.75 }
            // H.264 は幅 4096px まで
            if codec == .h264 && Double(pw) * scale > 4096 { scale = 4096 / Double(pw) }
            if scale < 1 {
                pw = Int(Double(pw) * scale) & ~1
                ph = Int(Double(ph) * scale) & ~1
            }

            let encoder = VideoEncoder(codec: codec, bitrate: self.bitrateMbps * 1_000_000)
            let s = StreamSession(virtualDisplay: vd, encoder: encoder, connection: c)
            s.onError = { [weak self] msg in
                DispatchQueue.main.async { self?.errorText = msg }
            }
            self.session = s
            c.sendJSON(.streamConfig, StreamConfig(pixelWidth: pw, pixelHeight: ph,
                                                   codec: codec == .hevc ? "hevc" : "h264",
                                                   senderName: Host.current().localizedName ?? "Mac"))
            s.start(pixelWidth: pw, pixelHeight: ph)
            SleepControl.begin(keepAwakeWithLidClosed: self.keepAwakeWithLidClosed)

            self.connectedName = hello.name
            self.status = "\(hello.name) に表示中"
            self.streamInfo = "\(quality.label) \(pw)×\(ph) ・ \(codec == .hevc ? "HEVC" : "H.264")"
            self.updateDetail()
            self.startStatsTimer()
        }
    }

    private var streamInfo = ""
    private var statsTimer: Timer?
    @Published var statsText = ""

    private func updateDetail() {
        guard connectedName != nil else { detailText = ""; return }
        let route = currentRoute.map { "\($0.label)経由 ・ " } ?? ""
        detailText = "\(route)\(streamInfo) ・ \(bitrateMbps)Mbps"
    }

    /// 1秒ごとに「送ったコマ数 / 回線待ちで間引いたコマ数」を表示
    private func startStatsTimer() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let s = self.session else { return }
            let st = s.takeStats()
            let mbps = Double(st.bytes) * 8 / 1_000_000
            var text = "送信 \(st.sent) fps ・ \(String(format: "%.0f", mbps)) Mbps"
            if st.skipped > 0 { text += " ・ 回線待ちで間引き \(st.skipped)" }
            self.statsText = text
        }
    }

    private func applyBitrate() {
        session?.encoder.setBitrate(bitrateMbps * 1_000_000)
        updateDetail()
    }

    private func teardown(reason: String?) {
        statsTimer?.invalidate()
        statsTimer = nil
        statsText = ""
        session?.stop()
        session = nil
        virtualDisplay = nil  // ここでディスプレイが消える
        let c = conn
        conn = nil
        currentRoute = nil
        c?.close()
        SleepControl.end()
        connectedName = nil
        detailText = ""
        status = reason ?? "iMacを探しています…"
    }
}
