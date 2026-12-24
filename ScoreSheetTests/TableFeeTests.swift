import XCTest
@testable import ScoreSheet

/// 場代：1人いくら／勝ち頭に集める。端数は単位でそろえてトップが持つ。総合計・順位は変えない。
final class TableFeeTests: XCTestCase {

    // MARK: 1人いくら

    func testSplitsEvenlyWhenDivisible() {
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 1200, grandTotals: [10, -5, 30, -35], unit: 100),
                       [300, 300, 300, 300])
    }

    func testTenThousandByThreeIs3300_3300_3400WithTopPayingExtra() {
        // 10000を3人、100単位 → 3300・3300・3400（トップ＝総合計が最大の人が100多く持つ）
        let s = ScoreCalculator.tableFee(fee: 10000, grandTotals: [-3000, 10000, -7000], mode: .split, unit: 100)
        XCTAssertEqual(s?.shares, [3300, 3400, 3300])
        XCTAssertEqual(s?.extraIndex, 1)
        XCTAssertEqual(s?.extra, 100)
        XCTAssertEqual(s?.each, 3300)
        XCTAssertNil(s?.adjusted)
        XCTAssertEqual(ScoreCalculator.tableFeeExtraNote(s!, names: ["B", "A", "C"]),
                       "1人3300ずつにそろえ、端数の100はトップのAさんが持ちます。")
    }

    func testUnitOneGivesWholeRemainderToTop() {
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 1002, grandTotals: [-40, 60, -30, 10], unit: 1),
                       [250, 252, 250, 250])
    }

    func testUnitFallsBackSoTopPaysAtMostOneUnitMore() {
        // 1000を4人：100単位だと 200×3＋400 になってしまう → 10単位で 250ずつ
        XCTAssertEqual(ScoreCalculator.effectiveFeeUnit(fee: 1000, count: 4, unit: 100), 10)
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 1000, grandTotals: [5, 0, -5, 0], unit: 100), [250, 250, 250, 250])
        // 3000を4人 → 750ずつ
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 3000, grandTotals: [0, 9, 0, 0], unit: 100), [750, 750, 750, 750])
        // 1000を3人 → 300・300・400
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 1000, grandTotals: [0, 0, 9], unit: 100), [300, 300, 400])
        // 200を3人：100単位にも10単位（60×3＋端数20）にもできない → 1単位で 66・66・68
        XCTAssertEqual(ScoreCalculator.effectiveFeeUnit(fee: 200, count: 3, unit: 100), 1)
        XCTAssertEqual(ScoreCalculator.tableFeeShares(fee: 200, grandTotals: [5, 0, -5], unit: 100), [68, 66, 66])
    }

    func testTopNeverPaysMoreThanOneUnitExtraWhenUnitHolds() {
        for fee in stride(from: 1000, through: 20000, by: 500) {
            for n in 3...5 {
                let shares = ScoreCalculator.tableFeeShares(fee: fee, grandTotals: Array(0..<n), unit: 100)
                let u = ScoreCalculator.effectiveFeeUnit(fee: fee, count: n, unit: 100)
                XCTAssertLessThanOrEqual((shares.max() ?? 0) - (shares.min() ?? 0), max(u, n), "fee \(fee) n \(n)")
            }
        }
    }

    func testSharesAlwaysAddUpToFee() {
        for fee in [1, 7, 99, 1000, 10000, 12345] {
            for n in 1...5 {
                for unit in ScoreCalculator.tableFeeUnits {
                    let totals = (0..<n).map { ($0 * 37) % 11 - 5 }
                    let shares = ScoreCalculator.tableFeeShares(fee: fee, grandTotals: totals, unit: unit)
                    XCTAssertEqual(shares.reduce(0, +), fee, "fee \(fee) n \(n) unit \(unit)")
                }
            }
        }
    }

    func testOffOrZeroGivesNothing() {
        XCTAssertNil(ScoreCalculator.tableFee(fee: 3000, grandTotals: [1, 2, 3], mode: .off))
        XCTAssertNil(ScoreCalculator.tableFee(fee: 0, grandTotals: [1, 2, 3], mode: .split))
        XCTAssertNil(ScoreCalculator.tableFee(fee: 500, grandTotals: [], mode: .split))
    }

    // MARK: 勝ち頭に集める

    func testCollectMatchesUserExample() {
        // A+10000 B-7000 C-3000、場代3000 → A+12000 B-8000 C-4000（Aがまとめて払う）
        let s = ScoreCalculator.tableFee(fee: 3000, grandTotals: [10000, -7000, -3000], mode: .collect, unit: 100)
        XCTAssertEqual(s?.collectorIndex, 0)
        XCTAssertEqual(s?.transfers, [2000, -1000, -1000])
        XCTAssertEqual(s?.adjusted, [12000, -8000, -4000])
        XCTAssertEqual(s?.adjusted?.reduce(0, +), 0)
    }

    func testCollectWithRemainder() {
        // 10000を3人：Aは自分の3400ぶんを持ち、B・Cから3300ずつ受け取る
        let s = ScoreCalculator.tableFee(fee: 10000, grandTotals: [5000, -2000, -3000], mode: .collect, unit: 100)
        XCTAssertEqual(s?.shares, [3400, 3300, 3300])
        XCTAssertEqual(s?.transfers, [6600, -3300, -3300])
        XCTAssertEqual(s?.adjusted, [11600, -5300, -6300])
    }

    func testTieForTopUsesEarlierSeatUnlessChosen() {
        let ids = [UUID(), UUID(), UUID()]
        let totals = [3000, 3000, -6000]
        let auto = ScoreCalculator.tableFee(fee: 3000, grandTotals: totals, mode: .collect, ids: ids, unit: 100)
        XCTAssertEqual(auto?.topIndices, [0, 1])
        XCTAssertEqual(auto?.collectorIndex, 0)
        let chosen = ScoreCalculator.tableFee(fee: 3000, grandTotals: totals, mode: .collect, ids: ids,
                                              collectorID: ids[1], unit: 100)
        XCTAssertEqual(chosen?.collectorIndex, 1)
        XCTAssertEqual(chosen?.adjusted, [2000, 5000, -7000])
        // 勝ち頭でない人を選んでいても無視して、同点の前の席の人にする
        let wrong = ScoreCalculator.tableFee(fee: 3000, grandTotals: totals, mode: .collect, ids: ids,
                                             collectorID: ids[2], unit: 100)
        XCTAssertEqual(wrong?.collectorIndex, 0)
    }

    // MARK: 保存と読み込み

    func testExtrasKeepFeeSettingsAndOldDataReadsAsDefaults() {
        var e = SessionExtras()
        XCTAssertEqual(e.encoded(), "")             // 何も入れていなければ空のまま
        let cid = UUID()
        e.tableFee = 3000
        e.tableFeeMode = .collect
        e.tableFeeUnit = 10
        e.tableFeeCollectorID = cid
        let back = SessionExtras.decode(e.encoded())
        XCTAssertEqual(back.tableFee, 3000)
        XCTAssertEqual(back.tableFeeMode, .collect)
        XCTAssertEqual(back.tableFeeUnit, 10)
        XCTAssertEqual(back.tableFeeCollectorID, cid)
        // 場代を持たない古い版の記録
        let old = SessionExtras.decode(#"{"chipMode":"stock","chipStartDefault":20}"#)
        XCTAssertEqual(old.tableFee, 0)
        XCTAssertNil(old.tableFeeMode)
        XCTAssertNil(old.tableFeeUnit)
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

        let before = ScoreCalculator.finalResults(for: s).map { "\($0.name)\($0.grandTotal)#\($0.rank)" }
        var e = s.extras
        e.tableFee = 1000
        e.tableFeeMode = .collect
        e.tableFeeUnit = 100
        s.extras = e
        let after = ScoreCalculator.finalResults(for: s).map { "\($0.name)\($0.grandTotal)#\($0.rank)" }
        XCTAssertEqual(before, after)

        let split = ScoreCalculator.tableFee(for: s)
        XCTAssertEqual(split?.collectorIndex, 0)                // A が勝ち頭
        XCTAssertEqual(split?.shares, [250, 250, 250, 250])     // 100単位にすると端数200なので10単位
        XCTAssertEqual(split?.transfers, [750, -250, -250, -250])
    }
}
