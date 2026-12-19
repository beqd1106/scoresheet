import Foundation
import Network
import SwiftUI

/// 同じ部屋のスマホ同士で、卓の成績をリアルタイムに見せ合う仕組み。
///
/// ・記録係（ホスト）… 卓を「共有中」として近くに知らせ、入力のたびに卓の最新を送る。
/// ・見る人（ビューア）… 近くで共有中の卓を探し、選んだ卓（または QR で読んだ卓）の最新を受け取って表示する。
/// 入力できるのは記録係だけなので、数字の食い違いが起きない。
///
/// v1.10 で通信を MultipeerConnectivity から Network.framework（TCP で直接つなぐ）に載せ替えた
/// （遅い・つながるまで長い・切れたあと戻らない、の3つを根本から直すため）。
/// ・入力は 1 回ごとにそのまま送る。送信中に次の入力が来ても、待たせるのは最新の1件だけ。
/// ・記録係と見る人は 1 秒おきに合図を送り合い、4 秒何も届かなければ切れたとみなして、すぐつなぎ直す。
/// ・つなぎ直しは、前につながった住所へ直接 → 卓の名前で → 探し直し、の順に、間隔を短く保って試す。
/// ・記録係が一時的にほかのアプリを開いても、見る側は切らずに待つ（戻ったら最新をすぐ送る）。
/// ・前に見ていた卓は、開き直しても自動でつながる。PIN は最初の1回だけ（端末が覚える）。
@MainActor
final class LiveShareCenter: NSObject, ObservableObject {

    /// 通信内容の版。互いに読めなくなる変更をしたときだけ上げる（違う版の卓は一覧に出さない）。
    /// 3 = Network.framework 版（v1.10〜）。MultipeerConnectivity 版（1・2）とはつながらない。
    nonisolated static let protocolVersion = "3"
    nonisolated static let readableVersions: Set<String> = [protocolVersion]

    // MARK: 間隔（秒）

    /// 合図を送る間隔。
    nonisolated static let heartbeatInterval: TimeInterval = 1
    /// これだけ何も届かなければ切れたとみなす（合図 4 回ぶん）。
    nonisolated static let silenceLimit: TimeInterval = 4
    /// 記録係側：見る人からこれだけ何も届かなければ、いなくなったとみなして片づける。
    nonisolated static let viewerSilenceLimit: TimeInterval = 10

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
    private var recentFailures: [Date] = []
    private var listener: NWListener?
    private var listenerReadyAt: Date?
    private var listenerStartedAt = Date.distantPast
    /// つないできた相手（参加を認める前の人も含む）。最新を送るのは authorized の人だけ。
    private var links: [LiveLink] = []
    /// テスト用：Bonjour で知らせず、決まったポートで待ち受ける。
    private var advertiseOnNetwork = true
    /// 待ち受けているポート（テストで直接つなぐのに使う）。
    private(set) var hostPort: NWEndpoint.Port?

    // MARK: 見る側の状態

    /// 近くで共有中の卓。
    struct NearbyTable: Identifiable, Equatable {
        let id: UUID            // 卓のID
        let endpoint: NWEndpoint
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
    /// 最後に記録係から何か届いた時刻。
    @Published private(set) var lastHeardAt: Date?
    /// 記録係との往復にかかった時間（ミリ秒・直近の値）。画面に「応答 ◯ms」と出す。
    @Published private(set) var roundTripMillis: Int?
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

    private var browser: NWBrowser?
    private var viewerLink: LiveLink?
    /// 見ている卓の、前につながった住所（IP とポート）。
    private var lastGoodEndpoint: NWEndpoint?
    /// テスト用：決まった住所へつなぐ（Bonjour を使わない）。
    private var fixedEndpoint: NWEndpoint?
    private let deviceID: String

    /// deviceID はテストで「別の端末」を作るときだけ渡す。
    init(deviceID: String? = nil) {
        self.deviceID = deviceID ?? Self.loadOrMakeDeviceID()
        super.init()
    }

    var isHosting: Bool { hostingSessionID != nil }

    private static func loadOrMakeDeviceID() -> String {
        let key = "liveShare.deviceID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    // MARK: - 記録係

    func startHosting(_ session: TableSession) {
        stopViewing()
        teardownHost(notify: true)
        advertiseOnNetwork = true
        beginHosting(session)
    }

    /// テスト用：Bonjour を使わず、この端末の中だけで待ち受ける。
    func startHostingForTesting(_ session: TableSession) {
        stopViewing()
        teardownHost(notify: true)
        advertiseOnNetwork = false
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
        startListener()
        startHeartbeat()
        updateIdleTimer()
    }

    /// 待ち受けを（作り直して）始める。すでにつながっている人のつながりはそのまま残る。
    private func startListener() {
        guard let session = hostedSession else { return }
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        listenerReadyAt = nil
        listenerStartedAt = Date()

        let params = LiveNet.parameters()
        let made: NWListener?
        if advertiseOnNetwork {
            made = try? NWListener(using: params)
            made?.service = NWListener.Service(name: LiveNet.serviceName(for: session.id),
                                               type: LiveNet.bonjourType,
                                               txtRecord: NWTXTRecord(Self.discoveryInfo(for: session, locked: hostPinHash != nil)))
        } else {
            params.requiredInterfaceType = .loopback
            made = try? NWListener(using: params, on: hostPort ?? .any)
        }
        guard let l = made else { return }   // 次の合図で作り直す（hostTick）
        l.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        l.stateUpdateHandler = { [weak self, weak l] state in
            MainActor.assumeIsolated {
                guard let self, let l, l === self.listener else { return }
                switch state {
                case .ready:
                    self.listenerReadyAt = Date()
                    self.hostPort = l.port
                case .failed:
                    // 次の合図で作り直す（すぐやり直すと、同じ理由でまた失敗して空回りする）。
                    self.listenerReadyAt = nil
                    self.listener = nil
                    l.cancel()
                default:
                    break
                }
            }
        }
        l.start(queue: .main)
        listener = l
    }

    private func accept(_ connection: NWConnection) {
        guard isHosting else { connection.cancel(); return }
        let link = LiveLink(connection: connection)
        link.onMessage = { [weak self, weak link] message in
            guard let self, let link else { return }
            self.hostReceive(message, from: link)
        }
        link.onClose = { [weak self, weak link] in
            guard let self, let link else { return }
            self.links.removeAll { $0 === link }
            self.updateViewerCount()
        }
        links.append(link)
        link.start()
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
        if advertiseOnNetwork { startListener() }   // 一覧の鍵マークを更新する
    }

    /// 入力のたびに呼ぶ。共有中の卓でなければ何もしない。
    /// 送るのは「いちばん新しい内容」だけ。送信中の相手には最新の1件だけを待たせる（LiveLink.sendSnapshot）。
    func publish(_ session: TableSession) {
        guard hostingSessionID == session.id else { return }
        hostedSession = session
        hostRev += 1
        // 同じ瞬間に続けて呼ばれても（保存と画面更新など）、送るのは 1 回にまとめる。
        guard !publishScheduled else { return }
        publishScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.publishScheduled = false
            self.sendLatest()
        }
    }

    private var publishScheduled = false

    /// 参加を認めた見る人（いまつながっている人だけ）。
    private var viewers: [LiveLink] { links.filter { $0.authorized && $0.isReady } }

    private func updateViewerCount() {
        // 同じ端末が二重につながっていても 1 人と数える。
        viewerCount = Set(viewers.map(\.deviceID)).count
    }

    private func sendLatest(to targets: [LiveLink]? = nil) {
        guard let hosted = hostedSession else { return }
        let targets = targets ?? viewers
        guard !targets.isEmpty, let framed = framedSnapshot(of: hosted) else { return }
        for link in targets { link.sendSnapshot(framed) }
    }

    private func framedSnapshot(of session: TableSession) -> Data? {
        let message = LiveMessage.snapshot(LiveSnapshot(session: LiveSessionStore.backup(of: session),
                                                        sentAt: Date(), rev: hostRev))
        guard let body = try? LiveNet.pack(message) else { return nil }
        return LiveNet.frame(body)
    }

    private func hostReceive(_ message: LiveMessage, from link: LiveLink) {
        switch message {
        case .hello(let hello):
            guard hello.tableID == hostingSessionID else {
                // 別の卓を探している人（同じ名前の古い登録に来た等）。「ここではない」と伝えて切る。
                link.send(.ended)
                closeSoon(link)
                return
            }
            guard decideJoin(hello.credential) else {
                // 黙って切ると、見る側は理由が分からずつなぎ直しを繰り返す。「だめ」と伝えてから切る。
                link.send(.denied)
                closeSoon(link)
                return
            }
            link.deviceID = hello.deviceID
            link.authorized = true
            // 同じ端末の古いつながり（切れたのに気づいていないもの）を片づける。
            if !hello.deviceID.isEmpty {
                for old in links where old !== link && old.deviceID == hello.deviceID {
                    old.close()
                }
            }
            updateViewerCount()
            if hello.rev == hostRev, hostRev > 1 {
                link.send(.ping(hostRev))
            } else {
                sendLatest(to: [link])
            }
            if hostIsAway { link.send(.away) }
        case .probe(let probe):
            guard link.authorized else { return }
            link.send(.pong(probe.sentAt))
            // 手元の版が古い（途中の更新を取りこぼした）ときは最新を送る。
            if probe.rev != hostRev { sendLatest(to: [link]) }
        case .resync:
            if link.authorized { sendLatest(to: [link]) }
        default:
            break
        }
    }

    private func closeSoon(_ link: LiveLink) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            link.close()
        }
    }

    /// 参加を認めるか。PIN をかけていなければ誰でも、かけていれば合言葉（QR）か PIN が合う人だけ。
    private func decideJoin(_ cred: LiveJoin.Credential) -> Bool {
        let now = Date()
        recentFailures = recentFailures.filter { now.timeIntervalSince($0) < 60 }
        // PIN の総当たりを防ぐ：1分に5回まちがえたら、しばらくは PIN では入れない（QR の合言葉は通す）。
        let lockedOut = recentFailures.count >= 5
        if hostPinHash == nil || cred.key == hostKey { return true }
        if !lockedOut && LiveJoin.isAllowed(cred, key: hostKey, pinHash: hostPinHash) { return true }
        recentFailures.append(now)
        return false
    }

    // MARK: つながりの見張り（1 秒おき）

    private var heartbeat: Task<Void, Never>?
    private var lastReceivedAt = Date.distantPast
    private var connectingSince = Date.distantPast
    private var awayUntil = Date.distantPast
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    private var hostIsAway = false

    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.heartbeatInterval * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                if self.isHosting { self.hostTick() } else { self.viewerTick() }
            }
        }
    }

    private func stopHeartbeat() {
        heartbeat?.cancel()
        heartbeat = nil
        reconnectTask?.cancel()
        reconnectTask = nil
    }

    private func hostTick() {
        let now = Date()
        // 待ち受けが止まっていたら作り直す（背面から戻った・ネットワークが変わった等）。
        if listener == nil || (listenerReadyAt == nil && now.timeIntervalSince(listenerStartedAt) > 4) {
            startListener()
        }
        for link in links {
            let silent = now.timeIntervalSince(link.lastReceivedAt)
            if !link.authorized && now.timeIntervalSince(link.createdAt) > 6 {
                link.close()            // あいさつのないまま居座る相手
            } else if link.authorized && silent > Self.viewerSilenceLimit {
                link.close()            // 黙って消えた見る人（見る側は戻ればすぐつなぎ直してくる）
            }
        }
        let targets = viewers
        guard !targets.isEmpty else { return }
        let ping = LiveMessage.ping(hostRev)
        for link in targets { link.send(ping) }
    }

    private func viewerTick() {
        guard let watching = watchingTableID, viewerState != .ended else { return }
        let now = Date()
        if hostAway && now > awayUntil { hostAway = false }
        if let link = viewerLink, link.isReady {
            link.send(.probe(LiveProbe(rev: latest?.rev, sentAt: now.timeIntervalSince1970)))
        }
        switch viewerState {
        case .live:
            // 記録係が席を外している間は待つ。それ以外で 4 秒何も届かなければ切れたとみなす。
            if !hostAway && now.timeIntervalSince(lastReceivedAt) > Self.silenceLimit {
                viewerState = .reconnecting
                scheduleReconnect(to: watching, immediately: true)
            }
        case .connecting, .reconnecting:
            // つなぐのに時間がかかっていたら張り直す（4→5→6秒…最大8秒）。
            let limit = 4.0 + Double(min(reconnectAttempt, 4))
            if reconnectTask == nil, now.timeIntervalSince(connectingSince) > limit {
                scheduleReconnect(to: watching, immediately: true)
            }
        default:
            break
        }
    }

    /// つなぎ直しを1本だけ予約する。間隔は短く保つ（0.2→0.4→0.8→最大2秒）＋人ごとに少しずらす。
    private func scheduleReconnect(to tableID: UUID, immediately: Bool) {
        guard reconnectTask == nil else { return }
        let base = immediately ? 0.0 : min(0.2 * pow(2.0, Double(reconnectAttempt)), 2)
        let delay = base + Double.random(in: 0.05...0.3)
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.reconnectTask = nil
            guard self.watchingTableID == tableID,
                  self.viewerState == .connecting || self.viewerState == .reconnecting else { return }
            self.reconnect(to: tableID)
        }
    }

    /// 見ている卓へつなぎ直す。試す先を回数で切り替える：
    /// 前につながった住所（いちばん速い）→ 一覧で見つけた卓 → 卓の名前（Bonjour で引き直す）。
    /// 2 回続けてだめなら、一覧の探し直しも始める（記録係が待ち受けを作り直して名前が変わった等）。
    private func reconnect(to tableID: UUID) {
        let attempt = reconnectAttempt
        reconnectAttempt += 1
        if attempt >= 2 && browser == nil && fixedEndpoint == nil { startBrowsing() }
        let browsed = nearbyTables.first(where: { $0.id == tableID })?.endpoint
        let endpoint: NWEndpoint
        if let fixed = fixedEndpoint {
            endpoint = fixed
        } else if attempt % 2 == 0, let good = lastGoodEndpoint {
            endpoint = good
        } else {
            endpoint = browsed ?? LiveNet.serviceEndpoint(for: tableID)
        }
        connect(to: endpoint, tableID: tableID)
    }

    private func connect(to endpoint: NWEndpoint, tableID: UUID) {
        viewerLink?.detachAndClose()
        connectingSince = Date()
        let link = LiveLink(to: endpoint)
        link.onReady = { [weak self, weak link] in
            guard let self, let link, link === self.viewerLink else { return }
            let hello = LiveHello(tableID: tableID, credential: LiveCredentialStore.load(for: tableID),
                                  rev: self.latest?.rev, deviceID: self.deviceID)
            link.send(.hello(hello))
        }
        link.onMessage = { [weak self, weak link] message in
            guard let self, let link, link === self.viewerLink else { return }
            self.viewerReceive(message, on: link)
        }
        link.onClose = { [weak self, weak link] in
            guard let self, let link, link === self.viewerLink else { return }
            self.viewerLink = nil
            guard let watching = self.watchingTableID, self.viewerState != .ended else { return }
            if self.viewerState == .live { self.viewerState = .reconnecting }
            self.scheduleReconnect(to: watching, immediately: false)
        }
        viewerLink = link
        link.start()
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
        let closing = links
        if notify {
            for link in viewers { link.send(.ended) }
        }
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        listenerReadyAt = nil
        links = []
        // 「終了」の通知が届くよう、少し待ってから切る。
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            for link in closing { link.detachAndClose() }
        }
        hostedSession = nil
        hostingSessionID = nil
        hostPIN = nil
        joinURL = nil
        hostPort = nil
        viewerCount = 0
        hostIsAway = false
        publishScheduled = false
        stopHeartbeat()
        updateIdleTimer()
    }

    /// テスト用：見ている人のつながりを、終了を告げずにすべて切る（電波が途切れたのと同じ状態）。
    func dropViewersForTesting() {
        for link in links { link.detachAndClose() }
        links = []
        updateViewerCount()
    }

    // MARK: - 見る側

    func startViewing() {
        stopHosting()
        guard browser == nil, viewerState == .idle else { return }
        nearbyTables = []
        browseFailed = false
        watchingTableID = nil
        latest = nil
        lastHeardAt = nil
        roundTripMillis = nil
        hostAway = false
        fixedEndpoint = nil
        lastGoodEndpoint = nil
        viewerState = .searching
        startBrowsing()
        // QR を読んで来た卓は、一覧に出るのを待たずに卓の名前で直接つなぎに行く。
        // 前に見ていた卓は、一覧に出たら自動でつなぐ（もう無い卓で「つないでいます」のまま止まらないように）。
        let fromLink = pendingJoinTableID != nil
        if pendingJoinTableID == nil { pendingJoinTableID = LastWatched.load() }
        if fromLink, let pending = pendingJoinTableID {
            watch(NearbyTable(id: pending, endpoint: LiveNet.serviceEndpoint(for: pending),
                              gameName: "", members: "", locked: false))
        }
    }

    /// テスト用：Bonjour を使わず、決まった住所の卓を見る。
    func watchForTesting(tableID: UUID, endpoint: NWEndpoint) {
        stopHosting()
        fixedEndpoint = endpoint
        watch(NearbyTable(id: tableID, endpoint: endpoint, gameName: "", members: "", locked: false))
    }

    private func startBrowsing() {
        browser?.cancel()
        let br = NWBrowser(for: .bonjourWithTXTRecord(type: LiveNet.bonjourType, domain: nil),
                           using: LiveNet.browseParameters())
        br.browseResultsChangedHandler = { [weak self, weak br] results, _ in
            MainActor.assumeIsolated {
                guard let self, let br, br === self.browser else { return }
                self.updateNearby(results)
            }
        }
        br.stateUpdateHandler = { [weak self, weak br] state in
            MainActor.assumeIsolated {
                guard let self, let br, br === self.browser else { return }
                switch state {
                case .ready:
                    self.browseFailed = false
                case .failed:
                    self.browseFailed = true
                    self.browser = nil
                    br.cancel()
                case .waiting(let error):
                    // ローカルネットワークの許可がないと、ここで止まる。
                    if case .dns(let code) = error, code == -65570 {   // kDNSServiceErr_PolicyDenied
                        self.browseFailed = true
                    }
                default:
                    break
                }
            }
        }
        br.start(queue: .main)
        browser = br
    }

    private func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    private func updateNearby(_ results: Set<NWBrowser.Result>) {
        var tables: [NearbyTable] = []
        for result in results {
            guard case .bonjour(let txt) = result.metadata else { continue }
            let info = txt.dictionary
            guard let v = info["v"], Self.readableVersions.contains(v),
                  let raw = info["t"], let tableID = UUID(uuidString: raw) else { continue }
            tables.removeAll { $0.id == tableID }
            tables.append(NearbyTable(id: tableID, endpoint: result.endpoint,
                                      gameName: info["g"] ?? "", members: info["m"] ?? "",
                                      locked: info["l"] == "1"))
        }
        tables.sort { $0.gameName == $1.gameName ? $0.id.uuidString < $1.id.uuidString : $0.gameName < $1.gameName }
        let before = Set(nearbyTables.map(\.id))
        nearbyTables = tables

        for table in tables where !before.contains(table.id) {
            if watchingTableID == table.id {
                // 見ていた卓がまた見つかった（記録係が戻ってきた等）。つながっていなければすぐつなぐ。
                // （名前で直接つなぎに行った直後なら、そちらの結果を少し待つ）
                if (viewerState == .connecting || viewerState == .reconnecting),
                   viewerLink?.isReady != true, Date().timeIntervalSince(connectingSince) > 1 {
                    reconnectTask?.cancel()
                    reconnectTask = nil
                    connect(to: table.endpoint, tableID: table.id)
                }
            } else if watchingTableID == nil, pendingJoinTableID == table.id {
                select(table)
            } else if let prompt = pendingPinTableID, prompt == table.id {
                pendingPinTableID = nil
                pinPrompt = PinPrompt(table: table, wrong: true)
            }
        }
    }

    /// PIN ちがいと分かったが、一覧にまだ出ていない卓（出たら PIN を聞く）。
    private var pendingPinTableID: UUID?

    /// 一覧から卓を選んだ。PIN がかかっていて、まだ通ったことがなければ PIN を聞く。
    func select(_ table: NearbyTable) {
        if table.locked && LiveCredentialStore.load(for: table.id).isEmpty {
            pendingJoinTableID = nil
            pinPrompt = PinPrompt(table: table, wrong: false)
            return
        }
        watch(table)
    }

    /// PIN を入れた。端末に覚えて、次からは聞かない。
    func submitPIN(_ pin: String, for table: NearbyTable) {
        var cred = LiveCredentialStore.load(for: table.id)
        cred.pinHash = LiveJoin.pinHash(pin, tableID: table.id)
        LiveCredentialStore.save(cred, for: table.id)
        pinPrompt = nil
        watch(nearbyTables.first(where: { $0.id == table.id }) ?? table)
    }

    private func watch(_ table: NearbyTable) {
        if watchingTableID != table.id {
            latest = nil
            lastHeardAt = nil
            roundTripMillis = nil
            lastGoodEndpoint = nil
        }
        pendingJoinTableID = nil
        watchingTableID = table.id
        LastWatched.save(table.id)
        viewerState = latest == nil ? .connecting : .reconnecting
        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        connect(to: table.endpoint, tableID: table.id)
        startHeartbeat()
        updateIdleTimer()
    }

    private func viewerReceive(_ message: LiveMessage, on link: LiveLink) {
        guard watchingTableID != nil else { return }
        let now = Date()
        lastReceivedAt = now
        lastHeardAt = now
        switch message {
        case .snapshot(let snap):
            guard snap.session.id == watchingTableID else { return }
            becameLive(on: link)
            // 送り直しで中身が同じなら、画面を作り直さない。
            if let cur = latest, cur.session == snap.session {
                latest?.rev = snap.rev
                return
            }
            latest = snap
        case .ping(let rev):
            if latest != nil { becameLive(on: link) }
            // 手元の版が古い（途中の更新を取りこぼした）ときだけ最新をもらう。
            if latest?.rev != rev { link.send(.resync) }
        case .pong(let sentAt):
            let ms = Int((now.timeIntervalSince1970 - sentAt) * 1000)
            if ms >= 0 && ms < 60_000 { roundTripMillis = ms }
        case .away:
            hostAway = true
            awayUntil = now.addingTimeInterval(45)
        case .ended:
            viewerState = .ended
            LastWatched.clear()
            viewerLink?.detachAndClose()
            viewerLink = nil
            reconnectTask?.cancel()
            reconnectTask = nil
        case .denied:
            // PIN ちがい。覚えていた参加情報を消して、もう一度聞く。
            guard let id = watchingTableID else { return }
            LiveCredentialStore.save(.init(), for: id)
            let table = nearbyTables.first(where: { $0.id == id })
            leaveTable()
            if let table {
                pinPrompt = PinPrompt(table: table, wrong: true)
            } else {
                pendingPinTableID = id
            }
        case .resync, .hello, .probe:
            break
        }
    }

    /// 受信できる状態になった。住所を覚え、探すのはやめる（探し続けると直通の電波を余計に使い、遅くなる）。
    private func becameLive(on link: LiveLink) {
        hostAway = false
        if viewerState != .live {
            viewerState = .live
            reconnectAttempt = 0
        }
        if let ep = link.resolvedEndpoint { lastGoodEndpoint = ep }
        if browser != nil { stopBrowsing() }
    }

    /// QR・リンクで来た。合言葉を覚えて、近くの卓を見る画面へ移る。
    @discardableResult
    func handleJoinURL(_ url: URL) -> Bool {
        guard let (tableID, key) = LiveJoin.parse(url) else { return false }
        var cred = LiveCredentialStore.load(for: tableID)
        cred.key = key
        LiveCredentialStore.save(cred, for: tableID)
        if viewerState != .idle {
            if watchingTableID != nil && watchingTableID != tableID { leaveTable() }
            if watchingTableID != tableID {
                let table = nearbyTables.first(where: { $0.id == tableID })
                    ?? NearbyTable(id: tableID, endpoint: LiveNet.serviceEndpoint(for: tableID),
                                   gameName: "", members: "", locked: false)
                watch(table)
            }
        } else {
            pendingJoinTableID = tableID
        }
        openViewerRequest += 1
        return true
    }

    /// 見ている卓から抜けて一覧に戻る（自分で抜けたので、次に開いても自動ではつながない）。
    func leaveTable() {
        viewerLink?.detachAndClose()
        viewerLink = nil
        watchingTableID = nil
        pendingJoinTableID = nil
        LastWatched.clear()
        latest = nil
        lastHeardAt = nil
        roundTripMillis = nil
        hostAway = false
        lastGoodEndpoint = nil
        stopHeartbeat()
        if viewerState != .idle {
            viewerState = .searching
            if browser == nil && fixedEndpoint == nil { startBrowsing() }
        }
        updateIdleTimer()
    }

    func stopViewing() {
        guard browser != nil || viewerState != .idle else { return }
        stopBrowsing()
        viewerLink?.detachAndClose()
        viewerLink = nil
        nearbyTables = []
        watchingTableID = nil
        pendingJoinTableID = nil
        pendingPinTableID = nil
        latest = nil
        lastHeardAt = nil
        roundTripMillis = nil
        hostAway = false
        pinPrompt = nil
        fixedEndpoint = nil
        lastGoodEndpoint = nil
        viewerState = .idle
        stopHeartbeat()
        updateIdleTimer()
    }

    // MARK: - 前面・背面

    private var wentBackground = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// アプリの前面・背面の切り替え。
    /// 背面に移ったら少しのあいだ通信を保ち（LINE を見て戻る程度なら切れない）、
    /// 前面に戻ったら、止まっていた分だけ作り直す。
    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            guard !wentBackground else { return }
            wentBackground = true
            if isHosting {
                hostIsAway = true
                for link in viewers { link.send(.away) }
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
            hostIsAway = false
            // 背面で止められた待ち受けは作り直す。つながっている人には最新をすぐ送る（「席を外している」も解ける）。
            if listenerReadyAt == nil || listener == nil { startListener() }
            sendLatest()
            startHeartbeat()
        } else if let watching = watchingTableID, viewerState != .ended {
            // まだ届いているなら何もしない。止まっていれば、すぐつなぎ直す。
            startHeartbeat()
            updateIdleTimer()
            if viewerState == .live && Date().timeIntervalSince(lastReceivedAt) < 2 { return }
            viewerState = latest == nil ? .connecting : .reconnecting
            reconnectAttempt = 0
            reconnectTask?.cancel()
            reconnectTask = nil
            scheduleReconnect(to: watching, immediately: true)
        } else if viewerState == .searching {
            // 背面にいる間に一覧が古くなっている。探し直す。
            nearbyTables = []
            startBrowsing()
        }
    }

    // MARK: - 一覧に出す卓の情報

    /// Bonjour の TXT レコードに入れる卓の情報。周りの誰からも見えるので、小さく・最低限にする。
    nonisolated static func discoveryInfo(for session: TableSession, locked: Bool = false) -> [String: String] {
        let members = session.participants.map(\.name).joined(separator: "・")
        var info = [
            "v": protocolVersion,
            "t": session.id.uuidString,
            "g": session.displayTitle,
            "m": String(members.prefix(40)),
        ]
        if locked { info["l"] = "1" }
        return info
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
enum LiveCredentialStore {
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
