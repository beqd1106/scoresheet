import XCTest
@testable import ScoreSheet

/// その日の成績（画像用の集計）。卓をまたいだ合算・グラフ・表・最初に選ぶ卓を確かめる。
final class DayReportTests: XCTestCase {

    private let a = Player(name: "A"), b = Player(name: "B"), c = Player(name: "C"), d = Player(name: "D")

    func testSingleSessionMatchesFinalResults() {
        let s = SampleDataService.makeYonmaSample(a, b, c, d)
        let report = DayReport(date: s.date, sessions: [s])
        let finals = ScoreCalculator.finalResults(for: s)

        XCTAssertEqual(report.standings.map(\.name), finals.map(\.name))
        XCTAssertEqual(report.standings.map(\.total), finals.map(\.grandTotal))
        XCTAssertEqual(report.standings.map(\.rank), [1, 2, 3, 4])
        XCTAssertEqual(report.roundCount, 3)
        XCTAssertEqual(report.tables.count, 1)
        XCTAssertTrue(report.sessionBoundaries.isEmpty)
        XCTAssertEqual(report.summaryLine, "四麻・3回戦")

        // グラフの最後の点 = 対局ポイント（チップ抜き）
        let lastX = report.series.map(\.x).max()
        XCTAssertEqual(lastX, 3)
        for st in report.standings {
            let end = report.series.first { $0.playerID == st.id && $0.x == 3 }
            XCTAssertEqual(end?.cumulative, st.roundPoint)
        }
        // 開始点は全員 0
        XCTAssertTrue(report.series.filter { $0.x == 0 }.allSatisfy { $0.cumulative == 0 })
    }

    func testTableRowsAndTotals() {
        let s = SampleDataService.makeYonmaSample(a, b, c, d)
        let t = DayReport(date: s.date, sessions: [s]).tables[0]
        XCTAssertEqual(t.rows.count, 3)
        // 1回戦の B は 1着 +40
        let bIndex = t.players.firstIndex { $0.name == "B" }!
        XCTAssertEqual(t.rows[0][bIndex], .score(point: 40, rank: 1))
        XCTAssertEqual(t.rawTotals[bIndex], 43)
        // チップあり・係数50なので、チップ行と総合行が出る
        XCTAssertNotNil(t.chipPoints)
        XCTAssertEqual(t.grandTotals?[bIndex], 43 * 50 + 3 * 5)
    }

    func testTwoSessionsSameMembersAreSummed() {
        let s1 = SampleDataService.makeYonmaSample(a, b, c, d)
        let s2 = SampleDataService.makeYonmaSample(a, b, c, d)
        s2.date = s1.date.addingTimeInterval(3600)
        let report = DayReport(date: s1.date, sessions: [s2, s1])   // 渡す順はばらばらでもよい

        XCTAssertEqual(report.sessions.first?.id, s1.id)            // 時刻順に並べ直す
        XCTAssertEqual(report.tables.count, 2)
        XCTAssertEqual(report.roundCount, 6)
        XCTAssertEqual(report.sessionBoundaries, [3])
        XCTAssertEqual(report.summaryLine, "四麻・2卓・6回戦")

        let single = DayReport(date: s1.date, sessions: [s1])
        for st in report.standings {
            let one = single.standings.first { $0.id == st.id }!
            XCTAssertEqual(st.total, one.total * 2)
            XCTAssertEqual(st.games, 6)
            XCTAssertEqual(st.topCount, one.topCount * 2)
            XCTAssertEqual(st.averageRank, one.averageRank, accuracy: 0.0001)
        }
        // 2卓目の最後の点も、その日の対局ポイント合計と一致する
        for st in report.standings {
            XCTAssertEqual(report.series.first { $0.playerID == st.id && $0.x == 6 }?.cumulative, st.roundPoint)
        }
    }

    func testRotationSitOutCell() {
        let ps = [a, b, c, d].map(\.participant)
        let s = TableSession(gameType: .sanma, participants: ps, pointCoefficientPer1000: 1, chipPointCoefficient: 0)
        s.rounds.append(RoundResult(roundNumber: 1, points: [
            PlayerRoundPoint(participantID: ps[0].id, rank: 1, point: 30, isAutoCalculated: true),
            PlayerRoundPoint(participantID: ps[1].id, rank: 2, point: -5, isAutoCalculated: false),
            PlayerRoundPoint(participantID: ps[2].id, rank: 3, point: -25, isAutoCalculated: false),
        ]))
        let report = DayReport(date: s.date, sessions: [s])
        XCTAssertEqual(report.tables[0].rows[0][3], .sitOut)
        XCTAssertNil(report.tables[0].chipPoints)
        XCTAssertNil(report.tables[0].grandTotals)   // 係数1・チップなしなら「計」だけ
        XCTAssertEqual(report.standings.first { $0.name == "D" }?.games, 0)
    }

    func testEmptySessionIsSkipped() {
        let s = TableSession(gameType: .yonma, participants: [a, b, c, d].map(\.participant))
        let report = DayReport(date: s.date, sessions: [s])
        XCTAssertTrue(report.tables.isEmpty)
        XCTAssertEqual(report.roundCount, 0)
    }

    func testDefaultSelectionKeepsOtherGroupsOut() {
        let e = Player(name: "E"), f = Player(name: "F"), g = Player(name: "G"), h = Player(name: "H")
        let mine = SampleDataService.makeYonmaSample(a, b, c, d)
        let rematch = SampleDataService.makeYonmaSample(a, b, c, d)
        let other = SampleDataService.makeYonmaSample(e, f, g, h)
        let all = [mine, rematch, other]

        XCTAssertEqual(DayReportSheet.defaultSelection(all, anchorID: mine.id), [mine.id, rematch.id])
        XCTAssertEqual(DayReportSheet.defaultSelection(all, anchorID: nil), Set(all.map(\.id)))
    }

    func testSameColorsAreSpreadOut() {
        // 名簿の色がみんな同じでも、グラフ用には別々の色になる
        let s = SampleDataService.makeYonmaSample(a, b, c, d)
        let report = DayReport(date: s.date, sessions: [s])
        XCTAssertEqual(Set(report.standings.map { $0.colorHex.uppercased() }).count, 4)
        // ちがう色の人はそのまま
        let ps = [Participant(name: "x", colorHex: "E2413F"), Participant(name: "y", colorHex: "1F63E0")]
        XCTAssertEqual(DayReport.distinctColors(ps).map(\.colorHex), ["E2413F", "1F63E0"])
    }

    func testDayTitle() {
        var comps = DateComponents(); comps.year = 2026; comps.month = 12; comps.day = 5
        let date = Calendar(identifier: .gregorian).date(from: comps)!
        XCTAssertEqual(DayReport.dayTitle(date), "12月5日(土)")
    }
}

/// 画像を実際に描いて、見た目確認用に書き出す（CI ではアーティファクトとして取り出せる）。
@MainActor
final class DayReportRenderTests: XCTestCase {

    func testRenderPreviewImages() throws {
        let a = Player(name: "たろう"), b = Player(name: "はなこ"), c = Player(name: "けんじ"), d = Player(name: "みさき")
        let s1 = SampleDataService.makeYonmaSample(a, b, c, d)
        let s2 = SampleDataService.makeYonmaSample(b, c, d, a)
        s2.date = s1.date.addingTimeInterval(5400)

        let one = DayReport(date: s1.date, sessions: [s1])
        let two = DayReport(date: s1.date, sessions: [s1, s2])
        // 名前が長く、ポイントの桁が多い日（折り返しの確認用）
        let l1 = Player(name: "ながいなまえのひと"), l2 = Player(name: "Alexander"), l3 = Player(name: "さとうたろうさん"), l4 = Player(name: "みさき")
        let big = SampleDataService.makeYonmaSample(l1, l2, l3, l4)
        big.pointCoefficientPer1000 = 500
        let long = DayReport(date: big.date, sessions: [big])
        let cases: [(String, DayReport, Bool, Bool, String)] = [
            ("day_long_names", long, true, true, ""),
            ("day_single_full", one, true, true, "次回リベンジ"),
            ("day_two_tables", two, true, true, ""),
            ("day_summary_only", two, false, false, ""),
        ]
        let host = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"]
        let dir = URL(fileURLWithPath: host ?? NSTemporaryDirectory()).appendingPathComponent("scoresheet-previews")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        for (name, report, chart, table, note) in cases {
            let image = try XCTUnwrap(DayReportRenderer.render(report, showChart: chart, showTable: table, note: note))
            XCTAssertEqual(image.size.width, DayReportImageView.width, accuracy: 1)
            XCTAssertGreaterThan(image.size.height, 200)
            XCTAssertEqual(image.scale, 3)
            try image.pngData()?.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }
}
