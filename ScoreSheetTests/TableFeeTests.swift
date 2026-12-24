import XCTest
@testable import ScoreSheet

/// 場代：合計を全員で均等に割って見せる（総合計には入れない）。
final class TableFeeTests: XCTestCase {

    // MARK: 割り方

    func testSplitsEvenlyWhenDivisible() {
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 1200, grandTotals: [10, -5, 30, -35]), [300, 300, 300, 300])
    }

    func testRemainderGoesToHighestTotalsFirst() {
        // 1000 ÷ 3 = 333 余り 1 → 総合計がいちばん高い C が 334
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 1000, grandTotals: [-20, 5, 15]), [333, 333, 334])
        // 1002 ÷ 4 = 250 余り 2 → 1位(B)・2位(D) が 251
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 1002, grandTotals: [-40, 60, -30, 10]), [250, 251, 250, 251])
    }

    func testTieGoesToEarlierSeat() {
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 1001, grandTotals: [0, 0, 0, 0]), [251, 250, 250, 250])
    }

    func testSharesAlwaysAddUpToFee() {
        for fee in [1, 7, 99, 1000, 12345] {
            for n in 1...5 {
                let totals = (0..<n).map { ($0 * 37) % 11 - 5 }
                let shares = ScoreCalculator.tableFeeShares(fee: fee, grandTotals: totals)
                XCTAssertEqual(shares.reduce(0, +), fee, "fee \(fee) n \(n)")
                XCTAssertLessThanOrEqual((shares.max() ?? 0) - (shares.min() ?? 0), 1)
            }
        }
    }

    func testZeroOrNoPlayers() {
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 0, grandTotals: [1, 2, 3]), [0, 0, 0])
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 500, grandTotals: []), [])
    }

    // MARK: 保存と読み込み

    func testExtrasKeepsFeeAndOldDataReadsAsZero() {
        var e = SessionExtras()
        XCTAssertEqual(e.encoded(), "")             // 何も入れていなければ空のまま
        e.tableFee = 1200
        let back = SessionExtras.decode(e.encoded())
        XCTAssertEqual(back.tableFee, 1200)
        // 場代を持たない古い版の記録
        XCTAssertEqual(SessionExtras.decode(#"{"chipMode":"stock","chipStartDefault":20}"#).tableFee, 0)
    }

    // MARK: 総合計には入れない

    func testFeeDoesNotChangeTotalsOrRanks() {
        let ps = ["A", "B", "C", "D"].map { Participant(id: UUID(), name: $0, colorHex: "333333") }
        let s = TableSession(gameType: .yonma, participants: ps)
        let r = RoundResult(roundNumber: 1, points: [
            PlayerRoundPoint(participantID: ps[0].id, rank: 1, point: 40, isAutoCalculated: false),
            PlayerRoundPoint(participantID: ps[1].id, rank: 2, point: 10, isAutoCalculated: false),
            PlayerRoundPoint(participantID: ps[2].id, rank: 3, point: -20, isAutoCalculated: false),
            PlayerRoundPoint(participantID: ps[3].id, rank: 4, point: -30, isAutoCalculated: false),
        ])
        s.rounds.append(r)

        let before = ScoreCalculator.finalResults(for: s).map { ($0.name, $0.grandTotal, $0.rank) }
        var e = s.extras
        e.tableFee = 1001
        s.extras = e
        let after = ScoreCalculator.finalResults(for: s).map { ($0.name, $0.grandTotal, $0.rank) }
        XCTAssertEqual(before.map(\.0), after.map(\.0))
        XCTAssertEqual(before.map(\.1), after.map(\.1))
        XCTAssertEqual(before.map(\.2), after.map(\.2))

        let shares = ScoreCalculator.tableFeeShares(for: s)
        XCTAssertEqual(shares[ps[0].id], 251)      // トップが端数を持つ
        XCTAssertEqual(shares[ps[3].id], 250)
        XCTAssertEqual(shares.values.reduce(0, +), 1001)
    }
}
