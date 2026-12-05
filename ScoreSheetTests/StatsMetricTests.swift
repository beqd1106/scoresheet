import XCTest
@testable import ScoreSheet

/// 追加した指標（ヤキトリ率・飛ばし・プラス率など）と、並べ替え・「この顔ぶれだけ」・よく打つ顔ぶれ。
final class StatsMetricTests: XCTestCase {

    private let a = Participant(name: "A", colorHex: "111111")
    private let b = Participant(name: "B", colorHex: "222222")
    private let c = Participant(name: "C", colorHex: "333333")
    private let d = Participant(name: "D", colorHex: "444444")
    private let e = Participant(name: "E", colorHex: "555555")

    private func entry(_ p: Participant, _ rank: Int, _ point: Int, raw: Int? = nil,
                       yakitori: Bool? = nil, buster: UUID? = nil) -> PlayerRoundPoint {
        PlayerRoundPoint(participantID: p.id, rank: rank, point: point, isAutoCalculated: false,
                         rawScore: raw, isYakitori: yakitori, busterID: buster)
    }

    private func game(_ ps: [Participant], rounds: [[PlayerRoundPoint]], grand: [Int],
                      yakitori: Bool = false, tags: [String] = []) -> StatsGame {
        let order = ps.indices.sorted { grand[$0] > grand[$1] }
        var rank: [UUID: Int] = [:]
        for (pos, i) in order.enumerated() { rank[ps[i].id] = pos + 1 }
        let totals = Dictionary(uniqueKeysWithValues: ps.map { p in
            (p.id, rounds.reduce(0) { $0 + ($1.first { $0.participantID == p.id }?.point ?? 0) })
        })
        return StatsGame(id: UUID(), date: Date(), gameType: .yonma, participants: ps, rounds: rounds,
                         grandTotals: Dictionary(uniqueKeysWithValues: zip(ps.map(\.id), grand)),
                         gameRanks: rank, roundPointTotals: totals, chipCounts: [:],
                         tags: tags, yakitoriTracked: yakitori)
    }

    /// 素点・ヤキトリあり：A は2回中1回ヤキトリ、D を1回飛ばす。
    private var tracked: StatsGame {
        game([a, b, c, d], rounds: [
            [entry(a, 4, -30, raw: 10000, yakitori: true), entry(b, 1, 40, raw: 50000, yakitori: false),
             entry(c, 2, 5, raw: 30000, yakitori: false), entry(d, 3, -15, raw: 10000, yakitori: false)],
            [entry(a, 1, 50, raw: 60000, yakitori: false), entry(b, 2, 10, raw: 30000, yakitori: false),
             entry(c, 3, -10, raw: 12000, yakitori: false), entry(d, 4, -50, raw: -2000, yakitori: true, buster: a.id)],
        ], grand: [20, 50, -5, -65], yakitori: true, tags: ["職場"])
    }

    /// ポイント入力だけのゲーム（ヤキトリ・素点の分母には入らない）。
    private var pointOnly: StatsGame {
        game([a, b, c, d], rounds: [
            [entry(a, 1, 40), entry(b, 2, 10), entry(c, 3, -20), entry(d, 4, -30)],
        ], grand: [40, 10, -20, -30], tags: ["大学"])
    }

    func testYakitoriAndBustUseTheirOwnDenominator() throws {
        let stats = PlayerStatsCalculator.aggregate(games: [tracked, pointOnly])
        let sa = try XCTUnwrap(stats.first { $0.id == a.id })
        XCTAssertEqual(sa.rounds, 3)
        XCTAssertEqual(sa.yakitoriRounds, 2)
        XCTAssertEqual(sa.yakitoriCount, 1)
        XCTAssertEqual(sa.yakitoriRate ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(sa.bustCount, 1)
        XCTAssertEqual(sa.bustRate ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(StatsMetric.yakitoriRate.sampleText(sa), "1/2回")

        let sd = try XCTUnwrap(stats.first { $0.id == d.id })
        XCTAssertEqual(sd.tobiCount, 1)
        XCTAssertEqual(sd.bustCount, 0)
    }

    func testNoTrackedRoundsMeansNilNotZero() throws {
        let stats = PlayerStatsCalculator.aggregate(games: [pointOnly])
        let sa = try XCTUnwrap(stats.first { $0.id == a.id })
        XCTAssertNil(sa.yakitoriRate)
        XCTAssertNil(sa.bustRate)
        XCTAssertEqual(StatsMetric.yakitoriRate.display(sa), "—")
    }

    func testAveragesAndPlusRate() throws {
        let stats = PlayerStatsCalculator.aggregate(games: [tracked, pointOnly])
        let sa = try XCTUnwrap(stats.first { $0.id == a.id })
        XCTAssertEqual(sa.averageRoundPoint ?? 0, 60.0 / 3.0, accuracy: 0.0001)   // -30 + 50 + 40
        XCTAssertEqual(sa.averageGrand ?? 0, 30, accuracy: 0.0001)                 // (20 + 40) / 2
        XCTAssertEqual(sa.plusRate ?? 0, 1.0, accuracy: 0.0001)
        let sc = try XCTUnwrap(stats.first { $0.id == c.id })
        XCTAssertEqual(sc.plusRate ?? -1, 0.0, accuracy: 0.0001)
    }

    func testRankedSplitsSmallSamplesIntoReference() {
        let stats = PlayerStatsCalculator.aggregate(games: [tracked, pointOnly])
        // ヤキトリ率は 10回戦以上が順位の対象 → 全員「参考」
        let y = StatsMetric.ranked(stats, by: .yakitoriRate, descending: false)
        XCTAssertTrue(y.main.isEmpty)
        XCTAssertEqual(y.reference.count, 4)
        // 総合ポイントは回数で分けない。高い順。
        let g = StatsMetric.ranked(stats, by: .grandTotal, descending: true)
        // A と B は同じ 60（同点は名前順）、C -25、D -95
        XCTAssertEqual(g.main.map(\.name), ["A", "B", "C", "D"])
        XCTAssertTrue(g.reference.isEmpty)
        // 低い順に切り替えると逆になる
        let low = StatsMetric.ranked(stats, by: .grandTotal, descending: false)
        XCTAssertEqual(low.main.map(\.name), ["D", "C", "A", "B"])
    }

    func testValuelessGoesLastEvenWhenAscending() {
        let stats = PlayerStatsCalculator.aggregate(games: [pointOnly])
        let r = StatsMetric.ranked(stats, by: .tobiRate, descending: false)
        XCTAssertTrue(r.main.isEmpty)               // 素点がないので誰も出せない
        XCTAssertEqual(r.reference.count, 4)
    }

    func testExactMembersExcludesGamesWithOthers() {
        let five = game([a, b, c, e], rounds: [
            [entry(a, 1, 30), entry(b, 2, 5), entry(c, 3, -10), entry(e, 4, -25)],
        ], grand: [30, 5, -10, -25])
        var f = StatsFilter(memberIDs: [a.id, b.id, c.id, d.id])
        XCTAssertTrue(f.includes(tracked))
        XCTAssertFalse(f.includes(five))
        f = StatsFilter(memberIDs: [a.id, b.id, c.id])
        XCTAssertTrue(f.includes(five))            // 全員を含む：E がいても数える
        f.exactMembers = true
        XCTAssertFalse(f.includes(five))           // この顔ぶれだけ：E がいるので数えない
        XCTAssertFalse(f.includes(tracked))        // D がいるので数えない
    }

    func testFrequentLineups() {
        let five = game([a, b, c, e], rounds: [
            [entry(a, 1, 30), entry(b, 2, 5), entry(c, 3, -10), entry(e, 4, -25)],
        ], grand: [30, 5, -10, -25])
        let lineups = PlayerStatsCalculator.frequentLineups([tracked, pointOnly, five])
        XCTAssertEqual(lineups.count, 1)            // 2ゲーム以上そろった顔ぶれだけ
        XCTAssertEqual(Set(lineups[0].ids), Set([a.id, b.id, c.id, d.id]))
        XCTAssertEqual(lineups[0].games, 2)
    }
}
