import XCTest
import SwiftData
import Network
@testable import ScoreSheet

/// ライブ共有の通信を、この端末の中（127.0.0.1）で実際に流して確かめる（v1.10〜）。
/// 記録係と見る人を 1 つずつ立て、つながる・入力が届く・切れても戻る・PIN・終了 を通しで見る。
/// 時間の上限は CI の遅い環境でも通る値にしてあり、実際にかかった時間はログに出す。
@MainActor
final class LiveNetworkTests: XCTestCase {

    private var container: ModelContainer!
    private var hosts: [LiveShareCenter] = []
    private var viewers: [LiveShareCenter] = []

    override func setUp() async throws {
        let schema = Schema([Player.self, TableSession.self, RoundResult.self])
        container = try ModelContainer(for: schema,
                                       configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
    }

    override func tearDown() async throws {
        for v in viewers { v.stopViewing() }
        for h in hosts { h.stopHosting() }
        viewers = []
        hosts = []
        LastWatched.clear()
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    // MARK: 道具

    private func makeSession() -> TableSession {
        let participants = ["あきら", "ばんり", "ちひろ", "だいご"].enumerated().map { i, name in
            Participant(name: name, colorHex: Theme.playerPalette[i])
        }
        let session = TableSession(gameType: .yonma, participants: participants)
        container.mainContext.insert(session)
        return session
    }

    /// 条件がそろうまで待つ。そろうまでの秒数を返す（時間切れなら nil）。
    @discardableResult
    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) async -> TimeInterval? {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if condition() { return Date().timeIntervalSince(start) }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition() ? Date().timeIntervalSince(start) : nil
    }

    private func expect(_ timeout: TimeInterval, _ message: String,
                        file: StaticString = #filePath, line: UInt = #line,
                        _ condition: () -> Bool) async {
        if await waitUntil(timeout, condition) == nil {
            XCTFail(message.isEmpty ? "時間内にそろわない" : message, file: file, line: line)
        }
    }

    private func startHost(_ session: TableSession) async throws -> (LiveShareCenter, NWEndpoint) {
        let host = LiveShareCenter(deviceID: UUID().uuidString)
        hosts.append(host)
        host.startHostingForTesting(session)
        await expect(5, "待ち受けが始まらない") { host.hostPort != nil }
        let port = try XCTUnwrap(host.hostPort)
        return (host, .hostPort(host: "127.0.0.1", port: port))
    }

    private func startViewer(_ session: TableSession, at endpoint: NWEndpoint) -> LiveShareCenter {
        let viewer = LiveShareCenter(deviceID: UUID().uuidString)
        viewers.append(viewer)
        viewer.watchForTesting(tableID: session.id, endpoint: endpoint)
        return viewer
    }

    private func edit(_ session: TableSession, memo: String, host: LiveShareCenter) {
        session.memo = memo
        session.updatedAt = Date()
        host.publish(session)
    }

    // MARK: つながる・届く

    func testViewerConnectsAndReceivesEachInputQuickly() async throws {
        let session = makeSession()
        let (host, endpoint) = try await startHost(session)
        let viewer = startViewer(session, at: endpoint)

        let connect = await waitUntil(3) { viewer.viewerState == .live && viewer.latest != nil }
        XCTAssertNotNil(connect, "つながらない")
        print("[live] 接続から最初の表示まで: \(Int((connect ?? 0) * 1000))ms")
        XCTAssertEqual(host.viewerCount, 1)

        // 入力 1 回ごとの反映時間
        var worst: TimeInterval = 0
        for i in 1...10 {
            edit(session, memo: "入力\(i)", host: host)
            let t = await waitUntil(2) { viewer.latest?.session.memo == "入力\(i)" }
            XCTAssertNotNil(t, "入力\(i) が届かない")
            worst = max(worst, t ?? 99)
        }
        print("[live] 入力から反映まで（10回の最悪）: \(Int(worst * 1000))ms")
        XCTAssertLessThan(worst, 0.5, "入力の反映が遅い")
    }

    func testBurstOfInputsEndsOnTheNewest() async throws {
        let session = makeSession()
        let (host, endpoint) = try await startHost(session)
        let viewer = startViewer(session, at: endpoint)
        await expect(3, "") { viewer.latest != nil }

        // 連打しても、最後の入力が必ず届く（途中は飛ばしてよい）。
        for i in 0..<100 { edit(session, memo: "連打\(i)", host: host) }
        let t = await waitUntil(2) { viewer.latest?.session.memo == "連打99" }
        XCTAssertNotNil(t, "最後の入力が届かない")
        print("[live] 100回連打の最後が届くまで: \(Int((t ?? 0) * 1000))ms")
    }

    func testProbeMeasuresRoundTrip() async throws {
        let session = makeSession()
        let (_, endpoint) = try await startHost(session)
        let viewer = startViewer(session, at: endpoint)
        let t = await waitUntil(4) { viewer.roundTripMillis != nil }
        XCTAssertNotNil(t, "往復時間が測れない")
        print("[live] 往復: \(viewer.roundTripMillis ?? -1)ms")
    }

    // MARK: 切れても戻る

    func testViewerReconnectsAfterDrop() async throws {
        let session = makeSession()
        let (host, endpoint) = try await startHost(session)
        let viewer = startViewer(session, at: endpoint)
        await expect(3, "") { viewer.viewerState == .live }

        // 電波が途切れたのと同じ（終了を告げずに切る）。
        host.dropViewersForTesting()
        await expect(2, "切れたことに気づかない") { viewer.viewerState != .live }
        // 最後の点数は表示したまま
        XCTAssertNotNil(viewer.latest)

        let back = await waitUntil(5) { viewer.viewerState == .live && host.viewerCount == 1 }
        XCTAssertNotNil(back, "つながり直さない")
        print("[live] 切れてから戻るまで: \(Int((back ?? 0) * 1000))ms")

        edit(session, memo: "戻ったあと", host: host)
        await expect(2, "つながり直したあとの入力が届かない") { viewer.latest?.session.memo == "戻ったあと" }
    }

    func testReconnectingTwiceDoesNotCountTheSameViewerTwice() async throws {
        let session = makeSession()
        let (host, endpoint) = try await startHost(session)
        let viewer = startViewer(session, at: endpoint)
        await expect(3, "") { viewer.viewerState == .live }
        // 同じ卓を選び直す（つなぎ直し）→ 古いつながりは片づき、1 人のまま。
        viewer.watchForTesting(tableID: session.id, endpoint: endpoint)
        await expect(3, "") { viewer.viewerState == .live }
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(host.viewerCount, 1)
    }

    // MARK: 終了・PIN

    func testStopHostingTellsViewer() async throws {
        let session = makeSession()
        let (host, endpoint) = try await startHost(session)
        let viewer = startViewer(session, at: endpoint)
        await expect(3, "") { viewer.viewerState == .live }
        host.stopHosting()
        await expect(2, "終了が伝わらない") { viewer.viewerState == .ended }
    }

    func testWrongTableOrMissingPinIsRefused() async throws {
        let session = makeSession()
        let (host, endpoint) = try await startHost(session)

        // PIN をかける前に入った人は、そのまま見続けられる。
        let early = startViewer(session, at: endpoint)
        await expect(3, "") { early.viewerState == .live }
        host.setHostPIN("4321")
        defer { host.setHostPIN(nil) }

        // PIN を知らない人は入れない（見ていた卓から外れ、PIN を聞く準備になる）。
        LiveCredentialStore.save(.init(), for: session.id)
        let stranger = startViewer(session, at: endpoint)
        await expect(3, "PIN なしで入れてしまう") { stranger.watchingTableID == nil }
        XCTAssertNil(stranger.latest)
        XCTAssertEqual(host.viewerCount, 1)

        // 正しい PIN を覚えていれば入れる。
        LiveCredentialStore.save(.init(key: nil, pinHash: LiveJoin.pinHash("4321", tableID: session.id)),
                                 for: session.id)
        let member = startViewer(session, at: endpoint)
        await expect(3, "正しい PIN で入れない") { member.viewerState == .live }
        await expect(2, "") { host.viewerCount == 2 }
        LiveCredentialStore.save(.init(), for: session.id)

        edit(session, memo: "PINのあと", host: host)
        await expect(2, "") { early.latest?.session.memo == "PINのあと" }
    }

    // MARK: 包み方

    func testPackRoundTripAndCompression() throws {
        let session = makeSession()
        for i in 1...30 {
            let points = session.participants.enumerated().map { idx, p in
                PlayerRoundPoint(participantID: p.id, rank: idx + 1, point: [40, 10, -15, -35][idx] + i,
                                 isAutoCalculated: false)
            }
            let round = RoundResult(roundNumber: i, points: points)
            round.session = session
            session.rounds.append(round)
        }
        let message = LiveMessage.snapshot(LiveSnapshot(session: LiveSessionStore.backup(of: session),
                                                        sentAt: Date(timeIntervalSince1970: 1_800_000_000), rev: 7))
        let json = try LiveWire.encode(message)
        let packed = try LiveNet.pack(message)
        print("[live] 30回戦の卓: JSON \(json.count)B → 送る量 \(packed.count)B")
        XCTAssertLessThan(packed.count, json.count / 2, "縮んでいない")
        // 日時は送るときに秒単位へ丸まるので、受け取ったものをもう一度包んで変わらないことを確かめる。
        let once = try LiveNet.unpack(packed)
        XCTAssertEqual(try LiveNet.unpack(LiveNet.pack(once)), once)
        guard case .snapshot(let got) = once else { return XCTFail("snapshot ではない") }
        XCTAssertEqual(got.rev, 7)
        XCTAssertEqual(got.session.rounds.map(\.points), LiveSessionStore.backup(of: session).rounds.map(\.points))

        // 小さい合図は縮めない（そのまま）
        let ping = try LiveNet.pack(.ping(3))
        XCTAssertEqual(ping.first, 0)
        XCTAssertEqual(try LiveNet.unpack(ping), .ping(3))
    }

    func testFrameHeaderRejectsBrokenLengths() {
        XCTAssertEqual(LiveNet.length(ofHeader: LiveNet.frame(Data(count: 300)).prefix(4)), 300)
        XCTAssertNil(LiveNet.length(ofHeader: Data([0, 0, 0, 0])))
        XCTAssertNil(LiveNet.length(ofHeader: Data([0xff, 0xff, 0xff, 0xff])))
        XCTAssertNil(LiveNet.length(ofHeader: Data([0, 1])))
    }
}
