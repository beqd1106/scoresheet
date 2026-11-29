import XCTest
import SwiftData
@testable import ScoreSheet

/// 同点のときの着順。はじめは席順（上家が上）、手で決めたらその順。
/// 素点入力ではウマも着順どおりに付き、保存→読み込みで決めた着順が戻ること。
final class TieOrderTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([Player.self, TableSession.self, RoundResult.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        return ModelContext(container)
    }

    private func makeSession(_ context: ModelContext, mode: InputMode) -> TableSession {
        let participants = (0..<4).map { Participant(name: "P\($0)", colorHex: Theme.playerPalette[$0]) }
        let s = TableSession(gameType: .yonma, participants: participants, inputMode: mode,
                             rule: GameRule.standard(for: .yonma))
        context.insert(s)
        return s
    }

    private func rank(_ session: TableSession, _ round: Int, _ who: Int) -> Int? {
        session.sortedRounds[round].rank(for: session.participants[who].id)
    }

    // MARK: 計算

    func testRawTieDefaultsToSeatOrder() {
        let ids = (0..<4).map { _ in UUID() }
        // P1 と P2 が 25000 点で同点。席順で P1 が2着、P2 が3着。
        let s = ScoreCalculator.settle(participantIDs: ids, rawScores: [40000, 25000, 25000, 10000],
                                       yakitoriFlags: [], rule: GameRule.standard(for: .yonma))
        XCTAssertEqual(s[1].rank, 2)
        XCTAssertEqual(s[2].rank, 3)
        XCTAssertEqual(s[1].umaPoint, 10)
        XCTAssertEqual(s[2].umaPoint, -10)
    }

    func testRawTiePriorityMovesUma() {
        let ids = (0..<4).map { _ in UUID() }
        // P2 を上にする（優先度が小さいほど上）
        let s = ScoreCalculator.settle(participantIDs: ids, rawScores: [40000, 25000, 25000, 10000],
                                       yakitoriFlags: [], tiePriority: [3, 1, 0, 2],
                                       rule: GameRule.standard(for: .yonma))
        XCTAssertEqual(s[2].rank, 2)
        XCTAssertEqual(s[1].rank, 3)
        XCTAssertEqual(s[2].umaPoint, 10)
        XCTAssertEqual(s[1].umaPoint, -10)
        XCTAssertEqual(s.reduce(0) { $0 + $1.total }, 0)
        // 同点でない人の着順は変わらない
        XCTAssertEqual(s[0].rank, 1)
        XCTAssertEqual(s[3].rank, 4)
    }

    func testTiedGroupsOnlyWhenComplete() throws {
        let context = try makeContext()
        let session = makeSession(context, mode: .point)
        XCTAssertEqual(RoundPersistence.tiedGroups(row: ["20", "-10", "-10", ""], session: session), [])
        XCTAssertEqual(RoundPersistence.tiedGroups(row: ["20", "-10", "-10", "0"], session: session), [[1, 2]])
        XCTAssertEqual(RoundPersistence.tiedGroups(row: ["30", "10", "-20", "-20"], session: session), [[2, 3]])
        XCTAssertEqual(RoundPersistence.tiedGroups(row: ["30", "10", "-10", "-30"], session: session), [])
    }

    // MARK: 保存・読み込み

    func testPointModeTieOrderIsSavedAndLoaded() throws {
        let context = try makeContext()
        let session = makeSession(context, mode: .point)
        let p = session.participants
        var input = RoundPersistence.load(from: session)
        input.rows = [["30", "10", "-20", "-20"]]
        input.normalize(playerCount: 4)

        // 何も決めなければ席順：P2 が3着、P3 が4着
        XCTAssertTrue(RoundPersistence.save(input, to: session, context: context))
        XCTAssertEqual(rank(session, 0, 2), 3)
        XCTAssertEqual(rank(session, 0, 3), 4)
        XCTAssertEqual(RoundPersistence.load(from: session).tieOrder, [[p[0].id, p[1].id, p[2].id, p[3].id]])

        // P3 を上にする
        input.tieOrder = [[p[3].id, p[2].id]]
        XCTAssertTrue(RoundPersistence.save(input, to: session, context: context))
        XCTAssertEqual(rank(session, 0, 3), 3)
        XCTAssertEqual(rank(session, 0, 2), 4)
        XCTAssertEqual(rank(session, 0, 0), 1)

        // 読み込み直しても同じ着順になる
        let reloaded = RoundPersistence.load(from: session)
        XCTAssertTrue(RoundPersistence.save(reloaded, to: session, context: context))
        XCTAssertEqual(rank(session, 0, 3), 3)
        XCTAssertEqual(rank(session, 0, 2), 4)
    }

    func testRawTieOrderChangesSavedPoints() throws {
        let context = try makeContext()
        let session = makeSession(context, mode: .rawScore)
        let p = session.participants
        var input = RoundPersistence.load(from: session)
        input.rows = [["40000", "25000", "25000", "10000"]]
        input.normalize(playerCount: 4)
        input.tieOrder = [[p[2].id, p[1].id]]
        XCTAssertTrue(RoundPersistence.save(input, to: session, context: context))
        let round = session.sortedRounds[0]
        XCTAssertEqual(round.rank(for: p[2].id), 2)
        XCTAssertEqual(round.rank(for: p[1].id), 3)
        // 2着は (25000-30000)/1000 + 10 = +5、3着は -5 - 10 = -15
        XCTAssertEqual(round.point(for: p[2].id), 5)
        XCTAssertEqual(round.point(for: p[1].id), -15)
        XCTAssertEqual(RoundPersistence.load(from: session).tieOrder.first?.prefix(3).last, p[1].id)
    }

    func testNoTieKeepsTieOrderEmptyOnLoad() throws {
        let context = try makeContext()
        let session = makeSession(context, mode: .point)
        var input = RoundPersistence.load(from: session)
        input.rows = [["30", "10", "-10", "-30"]]
        input.normalize(playerCount: 4)
        XCTAssertTrue(RoundPersistence.save(input, to: session, context: context))
        XCTAssertEqual(RoundPersistence.load(from: session).tieOrder, [[]])
    }
}
