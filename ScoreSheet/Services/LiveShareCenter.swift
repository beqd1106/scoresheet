import Foundation
import MultipeerConnectivity
import SwiftUI

/// 同じ部屋のスマホ同士で、卓の成績をリアルタイムに見せ合う仕組み。
///
/// ・記録係（ホスト）… 卓を「共有中」として近くに知らせ、入力のたびに卓の最新を送る。
/// ・見る人（ビューア）… 近くで共有中の卓を探し、選んだ卓（または QR で読んだ卓）の最新を受け取って表示する。
/// 入力できるのは記録係だけなので、数字の食い違いが起きない。
/// 通信は MultipeerConnectivity（Wi-Fi / Bluetooth で端末同士が直接つながる）。サーバーは使わない。
///
/// 使いやすさのための決まり（v1.8.1）
/// ・記録係が一時的にほかのアプリを開いても切らない（背面で少し粘り、戻ったら切れた人だけつなぎ直す）。
/// ・「生きている」合図は数バイトの版番号だけ。見る側は版がずれたときだけ最新をもらう。
/// ・つなぎ直しは間隔を少しずつ延ばし、人ごとにずらす（全員が同時にやり直して詰まらないように）。
/// ・前に見ていた卓は、開き直しても自動でつながる。PIN は最初の1回だけ（端末が覚える）。
@MainActor
final class LiveShareCenter: NSObject, ObservableObject {

    /// サービス種別（1〜15文字・英小文字/数字/ハイフン）。Info.plist の NSBonjourServices と一致させる。
    nonisolated static let serviceType = "scoresheet-live"
    /// 通信内容の版。互いに読めなくなる変更をしたときだけ上げる（違う版の卓は一覧に出さない）。
    nonisolated static let protocolVersion = "1"
    /// PIN をかけた卓だけはこの版で知らせる。PIN を知らない前の版のアプリには一覧に出さない
    /// （出すと、入れないのにつなぎ直しを繰り返してしまうため）。
    nonisolated static let lockedProtocolVersion = "2"
    nonisolated static let readableVersions: Set<String> = [protocolVersion, lockedProtocolVersion]

    // MARK: 記録係の状態

    @Published private(set) var hostingSessionID: UUID?
    @Published private(set) var viewerCount = 0
    /// 共有中の卓にかけている PIN（記録係が見る人に伝えるため、このスマホでは数字のまま覚える）。
    @Published private(set) var hostPIN: String?
    /// 共有中の卓の参加用リンク（QR にする）。
    @Published private(set) var joinURL: URL?
    private var hostedSession: TableSession?
    private var hostRev = 1
    private var hostKey = ""
    private var hostPinHash: String?
    /// 参加を認めた相手。最新を送るのはこの人たちだけ（認めていない相手には、つながっても「だめ」と伝えて切る）。
    /// 共有を続けているあいだは減らさない（切れた通知が前後しても、認めた人を取りこぼさない・認めていない人に送らない）。
    private var authorizedPeers: Set<MCPeerID> = []
    private var recentFailures: [Date] = []

    // MARK: 見る側の状態

    /// 近くで共有中の卓。
    struct NearbyTable: Identifiable, Equatable {
        let id: UUID            // 卓のID
        let peerID: MCPeerID
        let gameName: String
        let members: String
        /// PIN がかかっている。
        let locked: Bool
    }

    enum ViewerState: Equatable {
        case idle
        case searching          // 一覧から卓を選ぶ前
        case connecting         // 選んだ卓につないでいる
        case live               // 受信中
        case reconnecting       // つながりが切れ、つなぎ直している
        case ended              // 記録係が共有をやめた
    }

    struct PinPrompt: Identifiable, Equatable {
        let table: NearbyTable
        let wrong: Bool
        var id: UUID { table.id }
    }

    @Published private(set) var nearbyTables: [NearbyTable] = []
    @Published private(set) var viewerState: ViewerState = .idle
    @Published private(set) var watchingTableID: UUID?
    @Published private(set) var latest: LiveSnapshot?
    /// 最後に記録係から何か届いた時刻（「◯秒前に更新」の表示に使う）。
    @Published private(set) var lastHeardAt: Date?
    /// 記録係のスマホが一時的に別の画面にいる（切らずに待っている）。
    @Published private(set) var hostAway = false
    /// 探し始められなかったとき（ローカルネットワークの許可がない等）の案内。
    @Published private(set) var browseFailed = false
    /// PIN を聞く必要がある卓（画面が PIN 入力を出す）。
    @Published var pinPrompt: PinPrompt?
    /// QR・リンクで参加しようとしている卓、または前に見ていた卓（見つかりしだいつなぐ）。
    @Published private(set) var pendingJoinTableID: UUID?
    /// QR・リンクを開いたら「近くの卓を見る」画面へ移るための合図。
    @Published private(set) var openViewerRequest = 0

    // MARK: 通信

    private let myPeerID: MCPeerID
    private var mcSession: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var connectedPeers: Set<MCPeerID> = []

    override init() {
        myPeerID = Self.loadOrMakePeerID()
        super.init()
    }

    var isHosting: Bool { hostingSessionID != nil }

    /// 端末の通信IDは使い回す（毎回作り直すと、相手側に古いIDが残ってつながるのが遅くなる）。
    private static func loadOrMakePeerID() -> MCPeerID {
        let key = "liveShare.peerID"
        if let data = UserDefaults.standard.data(forKey: key),
           let peer = try? NSKeyedUnarchiver.unarchivedObject(ofClass: MCPeerID.self, from: data) {
            return peer
        }
        // 表示名は相手の画面には出さない（卓の情報は discoveryInfo で送る）。
        let peer = MCPeerID(displayName: "ScoreSheet-\(Int.random(in: 1000...9999))")
        if let data = try? NSKeyedArchiver.archivedData(withRootObject: peer, requiringSecureCoding: true) {
            UserDefaults.standard.set(data, forKey: key)
        }
        return peer
    }

    // MARK: - 記録係

    func startHosting(_ session: TableSession) {
        stopViewing()
        teardownHost(notify: true)
        beginHosting(session)
    }

    private func beginHosting(_ session: TableSession) {
        hostedSession = session
        hostingSessionID = session.id
        let secrets = HostSecrets.load(for: session.id)
        hostKey = secrets.key
        hostPinHash = secrets.pinHash
        hostPIN = secrets.pin
        joinURL = LiveJoin.url(tableID: session.id, key: secrets.key)
        authorizedPeers = []
        mcSession = makeSession()
        startAdvertising()
        startHeartbeat()
        updateIdleTimer()
    }

    private func startAdvertising() {
        guard let session = hostedSession else { return }
        advertiser?.stopAdvertisingPeer()
        let adv = MCNearbyServiceAdvertiser(peer: myPeerID,
                                            discoveryInfo: Self.discoveryInfo(for: session, locked: hostPinHash != nil),
                                            serviceType: Self.serviceType)
        adv.delegate = self
        adv.startAdvertisingPeer()
        advertiser = adv
    }

    /// 共有中の卓に PIN をかける（nil で外す）。いま見ている人はそのまま見続けられる。
    func setHostPIN(_ pin: String?) {
        guard let id = hostingSessionID else { return }
        var secrets = HostSecrets.load(for: id)
        secrets.pin = pin
        secrets.pinHash = pin.map { LiveJoin.pinHash($0, tableID: id) }
        secrets.save(for: id)
        hostPinHash = secrets.pinHash
        hostPIN = pin
        startAdvertising()   // 一覧の鍵マークを更新する
    }

    /// 入力のたびに呼ぶ。共有中の卓でなければ何もしない。
    /// 1文字ごとに丸ごと送ると送信待ちがたまって遅れるため、短い間隔でまとめて「最新だけ」を送る。
    func publish(_ session: TableSession) {
        guard hostingSessionID == session.id else { return }
        hostedSession = session
        hostRev += 1
        guard publishTask == nil else { publishPending = true; return }
        sendLatest()
        publishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self else { return }
            self.publishTask = nil
            if self.publishPending { self.publishPending = false; self.sendLatest() }
        }
    }

    private var publishTask: Task<Void, Never>?
    private var publishPending = false

    /// 参加を認めた見る人（いまつながっている人だけ）。
    private var viewers: [MCPeerID] { Array(connectedPeers.intersection(authorizedPeers)) }

    private func sendLatest(to peers: [MCPeerID]? = nil) {
        guard let hosted = hostedSession else { return }
        let targets = peers ?? viewers
        guard !targets.isEmpty else { return }
        send(snapshotMessage(of: hosted), to: targets)
    }

    // MARK: つながりの見張り
    // 記録係は2秒おきに版番号だけを送り（「生きている」合図）、8秒おきに念のため最新を丸ごと送る。
    // 見る側は版がずれたら最新をもらい、しばらく何も届かなければ切れたとみなしてつなぎ直す。

    private var heartbeat: Task<Void, Never>?
    private var tickCount = 0
    private var lastReceivedAt = Date.distantPast
    private var connectingSince = Date.distantPast
    private var awayUntil = Date.distantPast
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?

    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func stopHeartbeat() {
        heartbeat?.cancel()
        heartbeat = nil
        reconnectTask?.cancel()
        reconnectTask = nil
    }

    private func tick() {
        tickCount += 1
        if isHosting {
            hostTick()
        } else {
            viewerTick()
        }
    }

    private func hostTick() {
        let targets = viewers
        guard !targets.isEmpty else {
            recoverHostIfStuck()
            return
        }
        // 4回に1回（8秒おき）は丸ごと送る。取りこぼしの回復と、前の版（合図を知らない）の見る人のため。
        if tickCount % 4 == 0 {
            sendLatest(to: targets)
        } else {
            send(.ping(hostRev), to: targets)
        }
    }

    /// 背面から戻ったのに誰もつなぎ直してこない＝通信が壊れている。そのときだけ作り直す。
    private func recoverHostIfStuck() {
        guard hadViewersBeforeBackground, let resumedAt = hostResumedAt,
              Date().timeIntervalSince(resumedAt) > 12, let session = hostedSession else { return }
        hadViewersBeforeBackground = false
        hostResumedAt = nil
        teardownHost(notify: false)
        beginHosting(session)
    }

    private func viewerTick() {
        guard let watching = watchingTableID, viewerState != .ended else { return }
        let now = Date()
        if hostAway && now > awayUntil { hostAway = false }
        switch viewerState {
        case .live:
            // 記録係が席を外している間は待つ。それ以外で7秒何も届かなければ切れたとみなす。
            if !hostAway && now.timeIntervalSince(lastReceivedAt) > 7 {
                viewerState = .reconnecting
                scheduleReconnect(to: watching, immediately: true)
            }
        case .connecting, .reconnecting:
            // つなぐのに時間がかかっていたら張り直す。待ち時間は回数に応じて延ばす（8→12→16→20秒）。
            let limit = 8.0 + Double(min(reconnectAttempt, 3)) * 4
            if now.timeIntervalSince(connectingSince) > limit {
                scheduleReconnect(to: watching, immediately: false)
            }
        default:
            break
        }
    }

    /// つなぎ直しを1本だけ予約する。間隔は少しずつ延ばし、人ごとにランダムにずらす。
    private func scheduleReconnect(to tableID: UUID, immediately: Bool) {
        guard reconnectTask == nil else { return }
        let base = immediately ? 0.0 : min(0.5 * pow(2.0, Double(reconnectAttempt)), 6)
        let delay = base + Double.random(in: 0.1...0.8)
        reconnectAttempt += 1
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.reconnectTask = nil
            guard self.watchingTableID == tableID,
                  self.viewerState == .connecting || self.viewerState == .reconnecting else { return }
            self.reconnect(to: tableID)
        }
    }

    /// 見ている卓へつなぎ直す。古いつながりは捨てて新しく張る（半端な状態のまま待たない）。
    /// 一覧にまだ出ていなければ、見つかりしだい handleFound がつなぐ。
    private func reconnect(to tableID: UUID) {
        connectingSince = Date()
        guard let table = nearbyTables.first(where: { $0.id == tableID }) else { return }
        mcSession?.disconnect()
        connectedPeers.removeAll()
        mcSession = makeSession()
        invite(table)
    }

    /// 共有中・見ている間は画面を消さない（画面が消えると通信も止まり、つながりが切れるため）。
    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isHosting || watchingTableID != nil
    }

    func stopHosting() {
        teardownHost(notify: true)
    }

    private func teardownHost(notify: Bool) {
        guard isHosting else { return }
        if notify && !viewers.isEmpty {
            send(.ended, to: viewers)
        }
        advertiser?.stopAdvertisingPeer()
        advertiser = nil
        let old = mcSession
        mcSession = nil
        // 「終了」の通知が届くよう、少し待ってから切る。
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            old?.disconnect()
        }
        connectedPeers.removeAll()
        authorizedPeers.removeAll()
        hostedSession = nil
        hostingSessionID = nil
        hostPIN = nil
        joinURL = nil
        viewerCount = 0
        publishTask?.cancel()
        publishTask = nil
        publishPending = false
        stopHeartbeat()
        updateIdleTimer()
    }

    // MARK: - 見る側

    func startViewing() {
        stopHosting()
        guard browser == nil else { return }
        nearbyTables = []
        browseFailed = false
        watchingTableID = nil
        latest = nil
        lastHeardAt = nil
        hostAway = false
        viewerState = .searching
        mcSession = makeSession()
        startBrowsing()
        // QR を読んで来た卓、または前に見ていた卓があれば、見つかりしだい自動でつなぐ。
        if pendingJoinTableID == nil { pendingJoinTableID = LastWatched.load() }
    }

    private func startBrowsing() {
        browser?.stopBrowsingForPeers()
        let br = MCNearbyServiceBrowser(peer: myPeerID, serviceType: Self.serviceType)
        br.delegate = self
        br.startBrowsingForPeers()
        browser = br
    }

    /// 一覧から卓を選んだ。PIN がかかっていて、まだ通ったことがなければ PIN を聞く。
    func select(_ table: NearbyTable) {
        if table.locked && Credentials.load(for: table.id).isEmpty {
            pendingJoinTableID = nil
            pinPrompt = PinPrompt(table: table, wrong: false)
            return
        }
        watch(table)
    }

    /// PIN を入れた。端末に覚えて、次からは聞かない。
    func submitPIN(_ pin: String, for table: NearbyTable) {
        var cred = Credentials.load(for: table.id)
        cred.pinHash = LiveJoin.pinHash(pin, tableID: table.id)
        Credentials.save(cred, for: table.id)
        pinPrompt = nil
        watch(nearbyTables.first(where: { $0.id == table.id }) ?? table)
    }

    private func watch(_ table: NearbyTable) {
        if watchingTableID != table.id { latest = nil; lastHeardAt = nil }
        pendingJoinTableID = nil
        watchingTableID = table.id
        LastWatched.save(table.id)
        viewerState = latest == nil ? .connecting : .reconnecting
        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        connectingSince = Date()
        if !connectedPeers.isEmpty {
            mcSession?.disconnect()
            connectedPeers.removeAll()
            mcSession = makeSession()
        }
        invite(table)
        startHeartbeat()
        updateIdleTimer()
    }

    /// QR・リンクで来た。合言葉を覚えて、近くの卓を見る画面へ移る。
    @discardableResult
    func handleJoinURL(_ url: URL) -> Bool {
        guard let (tableID, key) = LiveJoin.parse(url) else { return false }
        var cred = Credentials.load(for: tableID)
        cred.key = key
        Credentials.save(cred, for: tableID)
        if browser != nil {
            if watchingTableID != nil && watchingTableID != tableID { leaveTable() }
            if watchingTableID != tableID {
                if let table = nearbyTables.first(where: { $0.id == tableID }) {
                    watch(table)
                } else {
                    pendingJoinTableID = tableID
                }
            }
        } else {
            pendingJoinTableID = tableID
        }
        openViewerRequest += 1
        return true
    }

    /// 見ている卓から抜けて一覧に戻る（自分で抜けたので、次に開いても自動ではつながない）。
    func leaveTable() {
        mcSession?.disconnect()
        connectedPeers.removeAll()
        mcSession = makeSession()
        watchingTableID = nil
        pendingJoinTableID = nil
        LastWatched.clear()
        latest = nil
        lastHeardAt = nil
        hostAway = false
        viewerState = browser == nil ? .idle : .searching
        stopHeartbeat()
        updateIdleTimer()
    }

    func stopViewing() {
        guard browser != nil || viewerState != .idle else { return }
        browser?.stopBrowsingForPeers()
        browser = nil
        mcSession?.disconnect()
        mcSession = nil
        connectedPeers.removeAll()
        nearbyTables = []
        watchingTableID = nil
        pendingJoinTableID = nil
        latest = nil
        lastHeardAt = nil
        hostAway = false
        pinPrompt = nil
        viewerState = .idle
        stopHeartbeat()
        updateIdleTimer()
    }

    // MARK: - 前面・背面

    private var wentBackground = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var hadViewersBeforeBackground = false
    private var hostResumedAt: Date?

    /// アプリの前面・背面の切り替え。
    /// 背面に移ったら少しのあいだ通信を保ち（LINE を見て戻る程度なら切れない）、
    /// 前面に戻ったら、切れていた分だけつなぎ直す（全員を切って作り直すことはしない）。
    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            guard !wentBackground else { return }
            wentBackground = true
            if isHosting {
                hadViewersBeforeBackground = !viewers.isEmpty
                send(.away, to: viewers)
            }
            beginBackgroundKeepAlive()
        case .active where wentBackground:
            wentBackground = false
            endBackgroundKeepAlive()
            resume()
        default:
            break
        }
    }

    private func beginBackgroundKeepAlive() {
        guard isHosting || watchingTableID != nil, backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "LiveShare") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundKeepAlive() }
        }
    }

    private func endBackgroundKeepAlive() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func resume() {
        if isHosting {
            // 通信はそのまま。近くへの知らせだけ出し直し、つながっている人には最新をすぐ送る。
            startAdvertising()
            hostResumedAt = Date()
            if !viewers.isEmpty {
                hadViewersBeforeBackground = false
                sendLatest()
            }
            startHeartbeat()
        } else if browser != nil {
            // 背面にいる間に一覧が古くなっている（いなくなった卓に招待し続けない）。見つけ直してからつなぐ。
            nearbyTables = []
            startBrowsing()
            guard let watching = watchingTableID, viewerState != .ended else { return }
            // まだ届いているなら何もしない。止まっていれば、すぐつなぎ直す。
            if viewerState == .live && Date().timeIntervalSince(lastReceivedAt) < 4 { return }
            viewerState = latest == nil ? .connecting : .reconnecting
            reconnectAttempt = 0
            reconnectTask?.cancel()
            reconnectTask = nil
            scheduleReconnect(to: watching, immediately: true)
            startHeartbeat()
            updateIdleTimer()
        }
    }

    // MARK: - 内部

    private func makeSession() -> MCSession {
        // 暗号化を必須にすると接続の確立が遅く、失敗もしやすい。送るのは卓の成績だけなので任意にする
        // （.optional なら、暗号化必須の旧版とも互いにつながる）。
        let s = MCSession(peer: myPeerID, securityIdentity: nil, encryptionPreference: .optional)
        s.delegate = self
        return s
    }

    private func invite(_ table: NearbyTable) {
        guard let s = mcSession else { return }
        let cred = Credentials.load(for: table.id)
        let context = cred.isEmpty ? nil : try? JSONEncoder().encode(cred)
        browser?.invitePeer(table.peerID, to: s, withContext: context, timeout: 10)
    }

    private func snapshotMessage(of session: TableSession) -> LiveMessage {
        .snapshot(LiveSnapshot(session: LiveSessionStore.backup(of: session), sentAt: Date(), rev: hostRev))
    }

    private func send(_ message: LiveMessage, to peers: [MCPeerID]) {
        guard !peers.isEmpty, let s = mcSession, let data = try? LiveWire.encode(message) else { return }
        try? s.send(data, toPeers: peers, with: .reliable)
    }

    /// 一覧に出す卓の情報。discoveryInfo は小さく保つ必要があるため名前は短く切る。
    nonisolated static func discoveryInfo(for session: TableSession, locked: Bool = false) -> [String: String] {
        let members = session.participants.map(\.name).joined(separator: "・")
        var info = [
            "v": protocolVersion,
            "t": session.id.uuidString,
            "g": session.displayTitle,
            "m": String(members.prefix(40)),
        ]
        if locked {
            info["l"] = "1"
            info["v"] = lockedProtocolVersion
        }
        return info
    }

    // MARK: 記録係：参加の判定

    /// 招待を受けるか。PIN ちがいの人もいったん受け入れて「ちがう」と伝える
    /// （黙って断ると、見る側は理由が分からずつなぎ直しを繰り返すため）。
    private func decideInvitation(from peer: MCPeerID, context: Data?) -> Bool {
        guard mcSession != nil else { return false }
        let cred = context.flatMap { try? JSONDecoder().decode(LiveJoin.Credential.self, from: $0) }
        let now = Date()
        recentFailures = recentFailures.filter { now.timeIntervalSince($0) < 60 }
        // PIN の総当たりを防ぐ：1分に5回まちがえたら、しばらくは PIN では入れない（QR の合言葉は通す）。
        let lockedOut = recentFailures.count >= 5
        let viaKey = cred?.key == hostKey
        if hostPinHash == nil || viaKey || (!lockedOut && LiveJoin.isAllowed(cred, key: hostKey, pinHash: hostPinHash)) {
            authorizedPeers.insert(peer)
        } else if !authorizedPeers.contains(peer) {
            recentFailures.append(now)
        }
        return true
    }

    // MARK: イベント処理（MainActor）

    private func handleStateChange(_ peer: MCPeerID, _ state: MCSessionState, in session: MCSession) {
        guard session === mcSession else { return }   // 古いセッションからの通知は無視
        switch state {
        case .connected:
            connectedPeers.insert(peer)
            guard isHosting else { return }
            if !authorizedPeers.contains(peer) {
                send(.denied, to: [peer])
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    self.mcSession?.cancelConnectPeer(peer)
                }
            } else {
                sendLatest(to: [peer])
            }
            viewerCount = viewers.count
        case .notConnected:
            connectedPeers.remove(peer)
            if isHosting {
                viewerCount = viewers.count
            } else if let watching = watchingTableID, viewerState != .ended {
                viewerState = latest == nil ? .connecting : .reconnecting
                scheduleReconnect(to: watching, immediately: false)
            }
        case .connecting:
            break
        @unknown default:
            break
        }
    }

    private func handleReceive(_ data: Data, from peer: MCPeerID, in session: MCSession) {
        guard session === mcSession, let message = try? LiveWire.decode(data) else { return }
        if isHosting {
            // 見る人から届くのは「最新をください」だけ。
            if case .resync = message, viewers.contains(peer) { sendLatest(to: [peer]) }
            return
        }
        guard watchingTableID != nil else { return }
        let now = Date()
        lastReceivedAt = now
        lastHeardAt = now
        switch message {
        case .snapshot(let snap):
            guard snap.session.id == watchingTableID else { return }
            hostAway = false
            reconnectAttempt = 0
            // 送り直しで中身が同じなら、画面を作り直さない。
            if let cur = latest, cur.session == snap.session, viewerState == .live {
                latest?.rev = snap.rev
                return
            }
            latest = snap
            viewerState = .live
        case .ping(let rev):
            hostAway = false
            if latest != nil && viewerState != .live { viewerState = .live; reconnectAttempt = 0 }
            // 手元の版が古い（途中の更新を取りこぼした）ときだけ最新をもらう。
            if latest?.rev != rev { send(.resync, to: [peer]) }
        case .away:
            hostAway = true
            awayUntil = now.addingTimeInterval(45)
        case .ended:
            viewerState = .ended
            LastWatched.clear()
        case .denied:
            // PIN ちがい。覚えていた参加情報を消して、もう一度聞く。
            guard let id = watchingTableID else { return }
            Credentials.save(.init(), for: id)
            let table = nearbyTables.first(where: { $0.id == id })
            leaveTable()
            if let table { pinPrompt = PinPrompt(table: table, wrong: true) }
        case .resync:
            break
        }
    }

    private func handleFound(_ peer: MCPeerID, info: [String: String]?) {
        guard let info, let v = info["v"], Self.readableVersions.contains(v),
              let raw = info["t"], let tableID = UUID(uuidString: raw) else { return }
        let table = NearbyTable(id: tableID, peerID: peer,
                                gameName: info["g"] ?? "",
                                members: info["m"] ?? "",
                                locked: info["l"] == "1")
        nearbyTables.removeAll { $0.id == tableID || $0.peerID == peer }
        nearbyTables.append(table)

        if watchingTableID == tableID {
            // 見ていた卓がまた見つかった（記録係が戻ってきた等）。つながっていなければすぐつなぐ。
            if viewerState == .connecting || viewerState == .reconnecting {
                scheduleReconnect(to: tableID, immediately: true)
            }
        } else if watchingTableID == nil, pendingJoinTableID == tableID {
            // QR で読んだ卓・前に見ていた卓 → 選ばなくても自動でつなぐ。
            select(table)
        }
    }

    private func handleLost(_ peer: MCPeerID) {
        nearbyTables.removeAll { $0.peerID == peer }
    }
}

// MARK: - 端末に覚えておくもの

/// 記録係：卓ごとの合言葉（QR）と PIN。共有をやめても、次に再開したとき同じ QR・PIN で入れる。
private struct HostSecrets: Codable {
    var key: String
    var pin: String?
    var pinHash: String?

    static func load(for tableID: UUID) -> HostSecrets {
        let k = "liveShare.host.\(tableID.uuidString)"
        if let data = UserDefaults.standard.data(forKey: k),
           let s = try? JSONDecoder().decode(HostSecrets.self, from: data) { return s }
        let s = HostSecrets(key: LiveJoin.makeKey(), pin: nil, pinHash: nil)
        s.save(for: tableID)
        return s
    }

    func save(for tableID: UUID) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "liveShare.host.\(tableID.uuidString)")
        }
    }
}

/// 見る側：一度通った卓の参加情報（次からは PIN を聞かない）。
private enum Credentials {
    static func load(for tableID: UUID) -> LiveJoin.Credential {
        guard let data = UserDefaults.standard.data(forKey: "liveShare.cred.\(tableID.uuidString)"),
              let c = try? JSONDecoder().decode(LiveJoin.Credential.self, from: data) else { return .init() }
        return c
    }

    static func save(_ c: LiveJoin.Credential, for tableID: UUID) {
        let k = "liveShare.cred.\(tableID.uuidString)"
        if c.isEmpty {
            UserDefaults.standard.removeObject(forKey: k)
        } else if let data = try? JSONEncoder().encode(c) {
            UserDefaults.standard.set(data, forKey: k)
        }
    }
}

/// 見る側：前に見ていた卓（6時間以内なら、開き直したとき自動でつなぐ）。
enum LastWatched {
    private static let key = "liveShare.lastWatched"
    private static let validFor: TimeInterval = 6 * 3600

    static func load() -> UUID? {
        guard let dict = UserDefaults.standard.dictionary(forKey: key),
              let raw = dict["id"] as? String, let id = UUID(uuidString: raw),
              let at = dict["at"] as? Double,
              Date().timeIntervalSince1970 - at < validFor else { return nil }
        return id
    }

    static func save(_ id: UUID) {
        UserDefaults.standard.set(["id": id.uuidString, "at": Date().timeIntervalSince1970], forKey: key)
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

// MARK: - MCSessionDelegate（別スレッドで呼ばれるので MainActor へ移す）

extension LiveShareCenter: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in self.handleStateChange(peerID, state, in: session) }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in self.handleReceive(data, from: peerID, in: session) }
    }

    nonisolated func session(_ s: MCSession, didReceive stream: InputStream, withName n: String, fromPeer p: MCPeerID) {}
    nonisolated func session(_ s: MCSession, didStartReceivingResourceWithName n: String, fromPeer p: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ s: MCSession, didFinishReceivingResourceWithName n: String, fromPeer p: MCPeerID, at url: URL?, withError e: Error?) {}
}

// MARK: - 記録係：見る人からの接続を受け入れる

extension LiveShareCenter: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                                didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?,
                                invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            let accept = self.decideInvitation(from: peerID, context: context)
            invitationHandler(accept, accept ? self.mcSession : nil)
        }
    }
}

// MARK: - 見る側：近くの卓を探す

extension LiveShareCenter: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
                             withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            guard browser === self.browser else { return }   // 作り直す前の古い探索からの通知は無視
            self.handleFound(peerID, info: info)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in
            guard browser === self.browser else { return }
            self.handleLost(peerID)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor in self.browseFailed = true }
    }
}
