import Foundation
import AppKit
import Network
import AVFoundation
import VideoToolbox
import IOKit.pwr_mgt
import Carbon
import ServiceManagement
import MacToMacShared

/// iMac 側の司令塔。待ち受け → MBP がつながったら全画面で映す → 切れたら元に戻す。
/// 状態はすべて main スレッドで触る。
final class DisplayController: ObservableObject {
    static let shared = DisplayController()

    @Published var status = "MacBookの接続を待っています"
    @Published var connectedName: String?
    @Published var isHidden = false
    @Published var statsText = ""
    @Published var forwardInput: Bool { didSet { UserDefaults.standard.set(forwardInput, forKey: "forwardInput"); applyForwardInput() } }
    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            if launchAtLogin { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        }
    }

    private let netQueue = DispatchQueue(label: "mactomac.net", qos: .userInteractive)
    private var listener: NWListener?
    private var conn: FramedConnection?
    private var window: DisplayWindow?
    private var videoView: VideoView?
    private var keyMonitor: Any?
    private var cursorHidden = false
    private var hotKey: HotKey?
    private var sleepAssertion: IOPMAssertionID = 0
    private let windowed = ProcessInfo.processInfo.environment["MACTOMAC_WINDOWED"] == "1"

    // 映像(netQueue で扱う)
    private var formatDesc: CMVideoFormatDescription?
    private var lastParamBlob = Data()
    private var waitingKeyframe = true
    private var frameCount = 0
    // 統計(netQueue で数えて、1秒ごとに main で表示)
    private var secFrames = 0
    private var secBytes = 0
    private var secFailed = 0
    private var statsTimer: Timer?
    private let debug = ProcessInfo.processInfo.environment["MACTOMAC_DEBUG"] == "1"

    private init() {
        UserDefaults.standard.register(defaults: ["forwardInput": true])
        forwardInput = UserDefaults.standard.bool(forKey: "forwardInput")
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func start() {
        startListener()
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(cmdKey | optionKey | controlKey)) { [weak self] in
            self?.toggleHidden()
        }
    }

    func shutdown() {
        teardown()
        listener?.cancel()
    }

    // MARK: - 待ち受け

    private func startListener() {
        do {
            let l = try NWListener(using: makeMacToMacParameters())
            l.service = NWListener.Service(name: Host.current().localizedName ?? "iMac", type: macToMacServiceType)
            l.newConnectionHandler = { [weak self] nw in
                DispatchQueue.main.async { self?.accept(nw) }
            }
            l.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        self?.listener?.cancel()
                        self?.startListener()
                    }
                }
            }
            l.start(queue: netQueue)
            listener = l
        } catch {
            status = "待ち受けを開始できません: \(error.localizedDescription)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.startListener() }
        }
    }

    private func accept(_ nw: NWConnection) {
        // 新しい接続が来たら古いのは捨てる(ケーブルの挿し直しなど)
        if conn != nil { teardown() }
        let c = FramedConnection(nw, queue: netQueue)
        conn = c
        netQueue.async {
            self.formatDesc = nil
            self.lastParamBlob = Data()
            self.waitingKeyframe = true
        }

        c.onReady = { [weak c] in
            DispatchQueue.main.async { c?.sendJSON(.hello, DisplayController.makeHello()) }
        }
        c.onMessage = { [weak self, weak c] type, data in
            guard let self, let c else { return }
            switch type {
            case .streamConfig:
                guard let cfg = try? JSONDecoder().decode(StreamConfig.self, from: data) else { return }
                DispatchQueue.main.async {
                    guard self.conn === c else { return }
                    self.showWindow(config: cfg)
                }
            case .formatDesc:
                self.handleFormat(data)
            case .videoFrame:
                self.handleFrame(data, connection: c)
            default:
                break
            }
        }
        c.onClose = { [weak self, weak c] in
            DispatchQueue.main.async {
                guard let self, self.conn === c else { return }
                self.teardown()
            }
        }
        c.start()
        status = "接続しています…"
    }

    static func makeHello() -> HelloInfo {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let scale = screen.backingScaleFactor
        let size = screen.frame.size
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        var mm = CGDisplayScreenSize(displayID)
        if mm.width <= 0 { mm = CGSize(width: 597, height: 336) }
        return HelloInfo(name: Host.current().localizedName ?? "iMac",
                         pointWidth: Int(size.width), pointHeight: Int(size.height),
                         pixelWidth: Int(size.width * scale), pixelHeight: Int(size.height * scale),
                         mmWidth: Double(mm.width), mmHeight: Double(mm.height),
                         hevcDecode: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
                         protocolVersion: macToMacProtocolVersion)
    }

    // MARK: - 映像(netQueue)

    private func handleFormat(_ data: Data) {
        guard data != lastParamBlob else { return }
        var r = ByteReader(data)
        guard let codecRaw = r.u8(), let codec = VideoCodecID(rawValue: codecRaw), let count = r.u8() else { return }
        var sets: [Data] = []
        for _ in 0..<count {
            guard let len = r.u32(), let d = r.take(Int(len)) else { return }
            sets.append(d)
        }
        if let fmt = Self.makeFormat(codec: codec, sets: sets) {
            formatDesc = fmt
            lastParamBlob = data
        }
    }

    private func handleFrame(_ data: Data, connection c: FramedConnection) {
        var r = ByteReader(data)
        guard r.u64() != nil, let flags = r.u8() else { return }
        let keyframe = flags & 1 == 1
        let payload = r.rest()
        if waitingKeyframe && !keyframe { return }
        guard let fmt = formatDesc, let sb = Self.makeSampleBuffer(payload, format: fmt) else { return }
        waitingKeyframe = false
        frameCount += 1
        secFrames += 1
        secBytes += data.count
        if debug && (frameCount == 1 || frameCount % 60 == 0) {
            NSLog("MacToMac Display: frames=\(frameCount) keyframe=\(keyframe) bytes=\(payload.count)")
        }
        DispatchQueue.main.async {
            guard let view = self.videoView else { return }
            if !view.enqueue(sb) {
                self.netQueue.async { self.waitingKeyframe = true; self.secFailed += 1 }
                c.send(.keyframeRequest)
            }
        }
    }

    static func makeFormat(codec: VideoCodecID, sets: [Data]) -> CMVideoFormatDescription? {
        guard !sets.isEmpty else { return nil }
        let buffers: [UnsafeMutablePointer<UInt8>] = sets.map { d in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: max(d.count, 1))
            d.copyBytes(to: p, count: d.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = sets.map { $0.count }
        var fmt: CMFormatDescription?
        let status: OSStatus
        if codec == .hevc {
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                                                                         parameterSetPointers: pointers, parameterSetSizes: sizes,
                                                                         nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fmt)
        } else {
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                                                                         parameterSetPointers: pointers, parameterSetSizes: sizes,
                                                                         nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
        }
        return status == noErr ? fmt : nil
    }

    static func makeSampleBuffer(_ data: Data, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        let n = data.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: n,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: n, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: n)
        }
        guard copied == noErr else { return nil }

        var sb: CMSampleBuffer?
        var size = n
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb) == noErr,
              let sb else { return nil }
        // 届いたらすぐ表示(バッファリングしない)
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(atts) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }

    // MARK: - ウィンドウ

    private func showWindow(config: StreamConfig) {
        connectedName = config.senderName
        status = "\(config.senderName) を表示中"

        if window == nil {
            let screen = NSScreen.main ?? NSScreen.screens[0]
            let w: DisplayWindow
            if windowed {
                w = DisplayWindow(contentRect: NSRect(x: 80, y: 80, width: 1280, height: 720),
                                  styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
                w.title = "MacToMac Display（テスト表示）"
            } else {
                w = DisplayWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
                w.setFrame(screen.frame, display: true)
                // メニューバーや Dock より上に出して、モニターっぽくする
                w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
                w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            }
            w.isReleasedWhenClosed = false
            w.backgroundColor = .black
            w.acceptsMouseMovedEvents = true

            let v = VideoView(frame: NSRect(origin: .zero, size: w.contentLayoutRect.size))
            v.autoresizingMask = [.width, .height]
            v.onInput = { [weak self] ev in self?.conn?.sendJSON(.input, ev) }
            w.contentView = v
            window = w
            videoView = v
            installKeyMonitor()
        }
        videoView?.videoSize = CGSize(width: config.pixelWidth, height: config.pixelHeight)
        isHidden = false
        present()
        conn?.send(.keyframeRequest)

        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.netQueue.async {
                let (f, b, failed) = (self.secFrames, self.secBytes, self.secFailed)
                self.secFrames = 0; self.secBytes = 0; self.secFailed = 0
                DispatchQueue.main.async {
                    var t = "受信 \(f) fps ・ \(String(format: "%.0f", Double(b) * 8 / 1_000_000)) Mbps"
                    if failed > 0 { t += " ・ 再生エラー \(failed)" }
                    self.statsText = t
                }
            }
        }

        if sleepAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "MacToMac: MacBookの画面を表示中" as CFString, &sleepAssertion)
        }
    }

    private func present() {
        guard let w = window, let v = videoView else { return }
        applyForwardInput()
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(v)
        NSApp.activate(ignoringOtherApps: true)
        updateCursor()
    }

    func toggleHidden() {
        guard window != nil else { return }
        isHidden.toggle()
        if isHidden {
            window?.orderOut(nil)
            updateCursor()
        } else {
            present()
        }
    }

    private func applyForwardInput() {
        videoView?.forwardInput = forwardInput
        updateCursor()
    }

    private func updateCursor() {
        // 自分の矢印は隠す(MacBook 側の矢印が映像に映るので)
        let shouldHide = window != nil && !isHidden && forwardInput && !windowed
        if shouldHide && !cursorHidden { NSCursor.hide(); cursorHidden = true }
        if !shouldHide && cursorHidden { NSCursor.unhide(); cursorHidden = false }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
            guard let self, let w = self.window, w.isKeyWindow, self.forwardInput, let c = self.conn else { return e }
            var ev: InputEvent
            switch e.type {
            case .keyDown: ev = InputEvent(kind: .keyDown)
            case .keyUp: ev = InputEvent(kind: .keyUp)
            default: ev = InputEvent(kind: .flagsChanged)
            }
            ev.keyCode = e.keyCode
            ev.flags = UInt64(e.modifierFlags.rawValue)
            c.sendJSON(.input, ev)
            return nil  // iMac 側では処理しない
        }
    }

    private func teardown() {
        statsTimer?.invalidate()
        statsTimer = nil
        statsText = ""
        let c = conn
        conn = nil
        c?.close()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        videoView?.flush()
        window?.orderOut(nil)
        window = nil
        videoView = nil
        isHidden = false
        updateCursor()
        if sleepAssertion != 0 {
            IOPMAssertionRelease(sleepAssertion)
            sleepAssertion = 0
        }
        connectedName = nil
        status = "MacBookの接続を待っています"
    }
}
