import XCTest
@testable import ScoreSheet

/// v1.8.1 のライブ共有：QR・PIN の参加判定と、前の版とつながったままでいられる通信形式。
final class LiveJoinTests: XCTestCase {

    private let table = UUID()

    // MARK: QR リンク

    func testJoinURLRoundTrip() throws {
        let url = LiveJoin.url(tableID: table, key: "abc234")
        XCTAssertEqual(url.scheme, "scoresheet")
        let parsed = try XCTUnwrap(LiveJoin.parse(url))
        XCTAssertEqual(parsed.tableID, table)
        XCTAssertEqual(parsed.key, "abc234")
    }

    func testParseRejectsOtherLinks() {
        XCTAssertNil(LiveJoin.parse(URL(string: "https://example.com/live?t=\(table.uuidString)&k=a")!))
        XCTAssertNil(LiveJoin.parse(URL(string: "scoresheet://live?t=not-a-uuid&k=a")!))
        XCTAssertNil(LiveJoin.parse(URL(string: "scoresheet://live?t=\(table.uuidString)")!))
        XCTAssertNil(LiveJoin.parse(URL(string: "scoresheet://other?t=\(table.uuidString)&k=a")!))
    }

    func testKeysAreRandomAndLongEnough() {
        let a = LiveJoin.makeKey(), b = LiveJoin.makeKey()
        XCTAssertEqual(a.count, 16)
        XCTAssertNotEqual(a, b)
    }

    // MARK: PIN

    func testPinHashDependsOnTable() {
        XCTAssertEqual(LiveJoin.pinHash("1234", tableID: table), LiveJoin.pinHash("1234", tableID: table))
        XCTAssertNotEqual(LiveJoin.pinHash("1234", tableID: table), LiveJoin.pinHash("1234", tableID: UUID()))
        XCTAssertNotEqual(LiveJoin.pinHash("1234", tableID: table), LiveJoin.pinHash("1235", tableID: table))
    }

    func testAnyoneCanJoinWithoutPIN() {
        XCTAssertTrue(LiveJoin.isAllowed(nil, key: "k", pinHash: nil))
        XCTAssertTrue(LiveJoin.isAllowed(.init(key: "wrong"), key: "k", pinHash: nil))
    }

    func testPINTableNeedsKeyOrPIN() {
        let hash = LiveJoin.pinHash("4829", tableID: table)
        XCTAssertFalse(LiveJoin.isAllowed(nil, key: "k", pinHash: hash))
        XCTAssertFalse(LiveJoin.isAllowed(.init(), key: "k", pinHash: hash))
        XCTAssertFalse(LiveJoin.isAllowed(.init(pinHash: LiveJoin.pinHash("0000", tableID: table)), key: "k", pinHash: hash))
        XCTAssertTrue(LiveJoin.isAllowed(.init(pinHash: hash), key: "k", pinHash: hash))
        // QR で来た人は PIN なしで入れる
        XCTAssertTrue(LiveJoin.isAllowed(.init(key: "k"), key: "k", pinHash: hash))
    }

    func testCredentialCodableForInviteContext() throws {
        let c = LiveJoin.Credential(key: "k", pinHash: "h")
        let back = try JSONDecoder().decode(LiveJoin.Credential.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back, c)
    }

    // MARK: 通信形式

    func testNewMessagesRoundTrip() throws {
        for m in [LiveMessage.ping(42), .away, .resync, .denied, .ended] {
            XCTAssertEqual(try LiveWire.decode(LiveWire.encode(m)), m)
        }
    }

    /// 前の版（rev を知らない）から届いた卓も読める。
    func testSnapshotWithoutRevFromOlderHost() throws {
        let backup = SessionBackup(
            id: table, date: Date(timeIntervalSince1970: 1_800_000_000), gameTypeRaw: "yonma",
            participants: [], chips: [], pointCoefficientPer1000: 1, chipPointCoefficient: 1,
            tags: [], memo: "", createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            inputModeRaw: "point", ruleJSON: "", extrasJSON: nil, rounds: [])
        let encoded = try LiveWire.encode(.snapshot(LiveSnapshot(session: backup, sentAt: backup.date)))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var snap = try XCTUnwrap(json["snapshot"] as? [String: Any])
        var inner = try XCTUnwrap(snap["_0"] as? [String: Any])
        inner.removeValue(forKey: "rev")
        snap["_0"] = inner
        json["snapshot"] = snap
        let old = try JSONSerialization.data(withJSONObject: json)
        guard case .snapshot(let got) = try LiveWire.decode(old) else { return XCTFail() }
        XCTAssertNil(got.rev)
        XCTAssertEqual(got.session.id, table)
    }

    func testAgoLabel() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(LiveViewerView.ago(from: base, now: base.addingTimeInterval(3)), "たった今 更新")
        XCTAssertEqual(LiveViewerView.ago(from: base, now: base.addingTimeInterval(25)), "25秒前に更新")
        XCTAssertEqual(LiveViewerView.ago(from: base, now: base.addingTimeInterval(180)), "3分前に更新")
    }
}
