import Foundation
import AppKit
import Network
import ScreenCaptureKit
import ServiceManagement
import MacToMacShared

private let debugEnabled = ProcessInfo.processInfo.environment["MACTOMAC_DEBUG"] == "1"
func debugLog(_ s: String) { if debugEnabled { NSLog("MacToMac: \(s)") } }

enum Quality: String, CaseIterable, Identifiable {
    case retina, standard
    var id: String { rawValue }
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
    @Published var thunderboltOnly: Bool { didSet { save(); restartBrowsing() } }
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

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: ["thunderboltOnly": true, "quality": Quality.retina.rawValue,
                              "bitrateMbps": 60, "keepAwakeWithLidClosed": true])
        thunderboltOnly = d.bool(forKey: "thunderboltOnly")
        quality = Quality(rawValue: d.string(forKey: "quality") ?? "") ?? .retina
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
        d.set(thunderboltOnly, forKey: "thunderboltOnly")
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

    private func isThunderbolt(_ iface: NWInterface) -> Bool {
        iface.name.hasPrefix("bridge")
    }

    private func tryConnect() {
        guard conn == nil else { return }
        for r in results {
            if thunderboltOnly {
                if let iface = r.interfaces.first(where: isThunderbolt) {
                    connect(to: r.endpoint, via: iface)
                    return
                }
            } else {
                connect(to: r.endpoint, via: nil)
                return
            }
        }
        if connectedName == nil {
            status = results.isEmpty || thunderboltOnly == false
                ? "iMacを探しています…"
                : "iMacは見えていますが、Thunderboltで繋がっていません"
        }
    }

    // MARK: - 接続

    private func connect(to endpoint: NWEndpoint, via iface: NWInterface?) {
        let params = makeMacToMacParameters()
        if let iface { params.requiredInterface = iface }
        let c = FramedConnection(NWConnection(to: endpoint, using: params), queue: netQueue)
        conn = c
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
        var hiDPI = quality == .retina && receiverIsRetina
        // H.264 は 4096px 幅が上限
        if codec == .h264 && hello.pointWidth * 2 > 4096 { hiDPI = false }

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
            let (pw, ph) = vd.currentPixelSize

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
            self.detailText = "\(hello.pointWidth)×\(hello.pointHeight)\(hiDPI ? "（Retina）" : "") ・ \(codec == .hevc ? "HEVC" : "H.264") ・ \(self.bitrateMbps)Mbps"
        }
    }

    private func applyBitrate() {
        session?.encoder.setBitrate(bitrateMbps * 1_000_000)
        if let name = connectedName, !detailText.isEmpty {
            status = "\(name) に表示中"
        }
    }

    private func teardown(reason: String?) {
        session?.stop()
        session = nil
        virtualDisplay = nil  // ここでディスプレイが消える
        let c = conn
        conn = nil
        c?.close()
        SleepControl.end()
        connectedName = nil
        detailText = ""
        status = reason ?? "iMacを探しています…"
    }
}
