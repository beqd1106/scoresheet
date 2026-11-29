import XCTest
import SwiftData
@testable import ScoreSheet

/// チップの持ち枚数方式と、三麻の途中参加（3人→4人回し）。
final class ChipStockAndJoinTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([Player.self, TableSession.self, RoundResult.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        return ModelContext(container)
    }

    // MARK: 持ち枚数

    func testStockDeltaUsesStartAddsAndFinal() {
        let a = UUID(), b = UUID(), c = UUID()
        var e = SessionExtras()
        e.chipMode = .stock
        e.chipStartDefault = 20
        e.setStock(ChipStock(adds: [10], final: 35), for: a)       // 20+10 持ち込み → +5
        e.setStock(ChipStock(start: 30, final: 22), for: b)        // 30 持ち込み → -8
        XCTAssertEqual(e.delta(for: a), 5)
        XCTAssertEqual(e.delta(for: b), -8)
        XCTAssertNil(e.delta(for: c))                              // 最後が未入力
        XCTAssertFalse(e.isStockComplete([a, b, c]))
        XCTAssertNil(e.stockMismatch([a, b, c]))
        XCTAssertEqual(e.chipTexts([a, b, c]), ["", "", ""])       // そろうまで表には入れない

        e.setStock(ChipStock(final: 23), for: c)                   // 20 持ち込み → +3
        XCTAssertTrue(e.isStockComplete([a, b, c]))
        XCTAssertEqual(e.stockMismatch([a, b, c]), 0)              // 35+22+23 = 80 = 30+30+20
        XCTAssertEqual(e.chipTexts([a, b, c]), ["5", "-8", "3"])
    }

    func testFinalZeroIsNotMissing() {
        let a = UUID()
        var e = SessionExtras()
        e.setStock(ChipStock(final: 0), for: a)
        XCTAssertTrue(e.isStockComplete([a]))
        XCTAssertEqual(e.delta(for: a), -20)
    }

    func testExtrasRoundTripAndOldData() {
        var e = SessionExtras()
        e.chipMode = .stock
        e.chipStartDefault = 15
        e.setStock(ChipStock(adds: [5, 5], final: 12), for: UUID())
        XCTAssertEqual(SessionExtras.decode(e.encoded()), e)
        // 何もなければ空文字で持つ／空文字や壊れたJSONは既定値で読む
        XCTAssertEqual(SessionExtras().encoded(), "")
        XCTAssertEqual(SessionExtras.decode(""), SessionExtras())
        XCTAssertEqual(SessionExtras.decode("{broken"), SessionExtras())
        XCTAssertEqual(SessionExtras.decode("{\"chipMode\":\"stock\"}").chipStartDefault, SessionExtras.defaultChipStart)
    }

    func testBackupKeepsExtras() throws {
        let context = try makeContext()
        let s = TableSession(gameType: .yonma, participants: (0..<4).map { Participant(name: "P\($0)", colorHex: "1F63E0") })
        var e = SessionExtras(); e.chipMode = .stock
        s.extras = e
        context.insert(s)
        let backup = LiveSessionStore.backup(of: s)
        let other = try makeContext()
        let restored = LiveSessionStore.insert(backup, into: other)
        XCTAssertEqual(restored.extras.chipMode, .stock)
    }

    // MARK: 途中参加

    func testJoinKeepsPastRoundsAndMarksPreJoin() throws {
        let context = try makeContext()
        let three = (0..<3).map { Participant(name: "P\($0)", colorHex: "1F63E0") }
        let session = TableSession(gameType: .sanma, participants: three, inputMode: .point)
        context.insert(session)

        // 3人で2回戦
        var input = RoundPersistence.load(from: session)
        input.rows = [["30", "-10", "-20"], ["-15", "40", "-25"]]
        input.normalize(playerCount: 3)
        XCTAssertTrue(RoundPersistence.save(input, to: session, context: context))
        XCTAssertFalse(session.isRotation)

        // 4人目を足す → これまでの回戦はその人が抜け（記録はそのまま）
        let d = Participant(name: "D", colorHex: "E2413F")
        session.participants.append(d)
        XCTAssertTrue(session.isRotation)
        var after = RoundPersistence.load(from: session)
        XCTAssertEqual(after.sitOut, [d.id, d.id])
        XCTAssertEqual(after.rows[0], ["30", "-10", "-20", ""])

        // 次の回戦は P0 が抜けて D が打つ
        after.rows.append(["", "20", "-5", "-15"])
        after.sitOut.append(three[0].id)
        after.normalize(playerCount: 4)
        XCTAssertTrue(RoundPersistence.save(after, to: session, context: context))
        let rounds = session.sortedRounds
        XCTAssertEqual(rounds.count, 3)
        XCTAssertEqual(rounds[0].points.count, 3)
        XCTAssertEqual(rounds[0].point(for: three[0].id), 30)       // 過去の点数は変わらない
        XCTAssertNil(rounds[0].rank(for: d.id))
        XCTAssertEqual(rounds[2].rank(for: d.id), 3)
        XCTAssertNil(rounds[2].rank(for: three[0].id))

        // 入った回戦を記録すると、それより前は「参加前」
        var e = session.extras
        e.joinedAt[d.id.uuidString] = rounds[2].id
        session.extras = e
        XCTAssertTrue(session.isBeforeJoin(d.id, roundIndex: 0))
        XCTAssertTrue(session.isBeforeJoin(d.id, roundIndex: 1))
        XCTAssertFalse(session.isBeforeJoin(d.id, roundIndex: 2))
        XCTAssertFalse(session.isBeforeJoin(three[0].id, roundIndex: 0))

        // 成績は打った回戦だけ（D は1回戦ぶん）
        let results = ScoreCalculator.finalResults(for: session)
        XCTAssertEqual(results.first { $0.id == d.id }?.roundPointTotal ?? 99, -15)
    }
}
