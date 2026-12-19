import Foundation
import Network

/// ライブ共有の通信の土台（v1.10〜）。
///
/// MultipeerConnectivity をやめ、Network.framework の TCP で端末同士を直接つなぐ。
/// ・`includePeerToPeer` で、同じ Wi-Fi にいなくても iPhone 同士の直通（AWDL）でつながる。
/// ・Nagle を切り（noDelay）、1回の入力をそのまま 1 回で送る＝数十ミリ秒で届く。
/// ・メッセージの区切りは「4バイトの長さ＋本文」。WebSocket のような握手が要らず、つながった瞬間から送れる。
enum LiveNet {
    /// Bonjour のサービス種別。Info.plist の NSBonjourServices と一致させる。
    static let bonjourType = "_scoresheet._tcp"
    /// 1 メッセージの上限（卓の丸ごとでも数十KB。壊れたデータで大きな領域を取らないための歯止め）。
    static let maxMessageBytes = 4 * 1024 * 1024

    /// つなぐ・待ち受けるときの設定。
    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 4
        // 相手が黙って消えたとき（電源断・圏外）も数秒で気づけるようにする。
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        tcp.keepaliveInterval = 1
        tcp.keepaliveCount = 3
        let params = NWParameters(tls: nil, tcp: tcp)
        params.includePeerToPeer = true
        params.serviceClass = .responsiveData
        return params
    }

    /// 近くの卓を探すときの設定。
    static func browseParameters() -> NWParameters {
        let params = NWParameters()
        params.includePeerToPeer = true
        return params
    }

    /// 卓ごとの待ち受けの名前。卓ID そのものにしておくと、一覧に出る前でも名前で直接つなぎに行ける。
    static func serviceName(for tableID: UUID) -> String { tableID.uuidString }

    static func serviceEndpoint(for tableID: UUID) -> NWEndpoint {
        .service(name: serviceName(for: tableID), type: bonjourType, domain: "local.", interface: nil)
    }

    // MARK: 中身の包み方
    // 先頭1バイトが 0 ならそのまま、1 なら zlib で縮めたもの。
    // 卓の丸ごとは JSON で数十KB になるが、縮めると数分の1になり、電波が弱いときも詰まりにくい。

    static let compressThreshold = 512

    static func pack(_ message: LiveMessage) throws -> Data {
        let json = try LiveWire.encode(message)
        if json.count >= compressThreshold,
           let z = try? (json as NSData).compressed(using: .zlib) as Data, z.count < json.count {
            return Data([1]) + z
        }
        return Data([0]) + json
    }

    static func unpack(_ data: Data) throws -> LiveMessage {
        guard let flag = data.first else { throw CocoaError(.coderReadCorrupt) }
        let body = data.dropFirst()
        switch flag {
        case 0: return try LiveWire.decode(Data(body))
        case 1: return try LiveWire.decode((Data(body) as NSData).decompressed(using: .zlib) as Data)
        default: throw CocoaError(.coderReadCorrupt)
        }
    }

    // MARK: 区切り

    /// 本文の前に 4 バイト（ビッグエンディアン）の長さを付ける。
    static func frame(_ body: Data) -> Data {
        var out = Data(capacity: body.count + 4)
        let n = UInt32(body.count)
        out.append(contentsOf: [UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)])
        out.append(body)
        return out
    }

    static func length(ofHeader header: Data) -> Int? {
        guard header.count == 4 else { return nil }
        let b = [UInt8](header)
        let n = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
        guard n > 0, n <= maxMessageBytes else { return nil }
        return n
    }
}

/// 1 本のつながり（記録係 ⇄ 見る人）。どちら側でも同じものを使う。
/// すべての通知はメインスレッドで呼ぶ（画面の状態と同じ場所で扱うため）。
@MainActor
final class LiveLink {
    let id = UUID()
    let connection: NWConnection
    let createdAt = Date()
    private(set) var isReady = false
    private(set) var isClosed = false
    /// 最後に相手から何か届いた時刻（黙って消えた相手を見つけるのに使う）。
    private(set) var lastReceivedAt = Date()
    /// 記録係側：参加を認めた相手か。
    var authorized = false
    /// 記録係側：相手の端末ID（hello で届く）。
    var deviceID = ""
    /// つながった相手の住所（IP とポート）。切れたとき、探し直さずにまずここへ直接つなぎに行く。
    private(set) var resolvedEndpoint: NWEndpoint?

    var onReady: (() -> Void)?
    var onMessage: ((LiveMessage) -> Void)?
    var onClose: (() -> Void)?

    init(connection: NWConnection) {
        self.connection = connection
    }

    convenience init(to endpoint: NWEndpoint) {
        self.init(connection: NWConnection(to: endpoint, using: LiveNet.parameters()))
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.handle(state) }
        }
        connection.start(queue: .main)
        receiveHeader()
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard !isReady, !isClosed else { return }
            isReady = true
            lastReceivedAt = Date()
            resolvedEndpoint = connection.currentPath?.remoteEndpoint
            onReady?()
        case .failed, .cancelled:
            close()
        case .waiting:
            // つなぐ前の waiting＝相手が見つからない。待たずに閉じて、上の層の「つなぎ直し」に任せる
            // （放っておくと、いつまでも「つないでいます」のままになる）。
            // つながった後の waiting は一時的な電波の揺れのこともあるので、すぐには切らず、
            // 上の層の「しばらく何も届かない」判定に任せる。
            if !isReady { close() }
        default:
            break
        }
    }

    /// 送る。送れなかったら閉じる（上の層がつなぎ直す）。
    func send(_ data: Data) {
        guard !isClosed else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            MainActor.assumeIsolated { self?.close() }
        })
    }

    func send(_ message: LiveMessage) {
        guard let body = try? LiveNet.pack(message) else { return }
        send(LiveNet.frame(body))
    }

    // MARK: 卓の丸ごと（最新だけ送る）
    // 送っている途中に次の入力が来たら、待たせるのは「いちばん新しい1件」だけ。
    // 古い内容が送信待ちにたまって、最新がその後ろで待たされることがない。

    private var snapshotInFlight = false
    private var pendingSnapshot: Data?

    func sendSnapshot(_ framed: Data) {
        guard !isClosed else { return }
        if snapshotInFlight { pendingSnapshot = framed; return }
        snapshotInFlight = true
        connection.send(content: framed, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.snapshotInFlight = false
                if error != nil { self.close(); return }
                if let next = self.pendingSnapshot {
                    self.pendingSnapshot = nil
                    self.sendSnapshot(next)
                }
            }
        })
    }

    /// 閉じる。onClose は 1 回だけ呼ぶ。
    func close() {
        guard !isClosed else { return }
        isClosed = true
        isReady = false
        connection.stateUpdateHandler = nil
        connection.cancel()
        let handler = onClose
        onClose = nil
        onReady = nil
        onMessage = nil
        handler?()
    }

    /// 通知を外してから閉じる（自分で張り替えるときに、古いほうの「切れた」で動かないように）。
    func detachAndClose() {
        onClose = nil
        close()
    }

    // MARK: 受信

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                guard error == nil, let data, let length = LiveNet.length(ofHeader: data) else {
                    // 相手が閉じた（isComplete）・壊れた長さ・エラー
                    _ = isComplete
                    self.close()
                    return
                }
                self.receiveBody(length)
            }
        }
    }

    private func receiveBody(_ length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                guard error == nil, let data, data.count == length else { self.close(); return }
                self.lastReceivedAt = Date()
                // 知らない種類（新しい版から届いたもの）は読み飛ばすだけで、つながりは保つ。
                if let message = try? LiveNet.unpack(data) { self.onMessage?(message) }
                if !self.isClosed { self.receiveHeader() }
            }
        }
    }
}
