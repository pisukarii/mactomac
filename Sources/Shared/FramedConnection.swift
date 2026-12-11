import Foundation
import Network

/// NWConnection の上に「種類 + 長さ + 本体」の区切りを載せた接続。
public final class FramedConnection {
    public let connection: NWConnection
    public let queue: DispatchQueue

    public var onReady: (() -> Void)?
    public var onMessage: ((MsgType, Data) -> Void)?
    /// 切断時に一度だけ呼ばれる
    public var onClose: (() -> Void)?

    private let lock = NSLock()
    private var closed = false
    private var pending = 0

    public init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onReady?()
            case .failed, .cancelled:
                self.close()
            case .waiting:
                // 経路がない(ケーブルが抜けた等)。待たずに切って作り直す。
                self.close()
            default:
                break
            }
        }
        connection.start(queue: queue)
        readHeader()
    }

    public var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    public func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        if wasClosed { return }
        connection.cancel()
        onClose?()
    }

    /// 送信済みだがまだネットワークに渡し終わっていないメッセージ数(混雑の目安)
    public var pendingSends: Int {
        lock.lock(); defer { lock.unlock() }
        return pending
    }

    public func send(_ type: MsgType, _ payload: Data = Data()) {
        if isClosed { return }
        var d = Data(capacity: 5 + payload.count)
        d.append(type.rawValue)
        d.appendBE(UInt32(payload.count))
        d.append(payload)
        lock.lock(); pending += 1; lock.unlock()
        connection.send(content: d, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.pending -= 1; self.lock.unlock()
        })
    }

    public func sendJSON<T: Encodable>(_ type: MsgType, _ value: T) {
        if let d = try? JSONEncoder().encode(value) { send(type, d) }
    }

    private func readHeader() {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self] data, _, _, error in
            guard let self else { return }
            guard error == nil, let data, data.count == 5 else { self.close(); return }
            var r = ByteReader(data)
            let rawType = r.u8()!
            let length = Int(r.u32()!)
            guard length <= 128 * 1024 * 1024 else { self.close(); return }
            if length == 0 {
                self.deliver(rawType, Data())
                self.readHeader()
            } else {
                self.readBody(rawType, length)
            }
        }
    }

    private func readBody(_ rawType: UInt8, _ length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self else { return }
            guard error == nil, let data, data.count == length else { self.close(); return }
            self.deliver(rawType, data)
            self.readHeader()
        }
    }

    private func deliver(_ rawType: UInt8, _ data: Data) {
        // 知らない種類は読み飛ばす(将来の拡張用)
        guard let type = MsgType(rawValue: rawType) else { return }
        onMessage?(type, data)
    }
}
