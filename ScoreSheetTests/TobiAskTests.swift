import XCTest
@testable import ScoreSheet

/// トビの受け取りは「飛ばした人」が既定・その場で聞くのが既定。古い保存データは保存値のまま読む。
final class TobiAskTests: XCTestCase {

    func testDefaultsAskBuster() {
        let r = GameRule()
        XCTAssertEqual(r.tobiPayee, .buster)
        XCTAssertTrue(r.tobiAskBuster)
    }

    func testOldDataKeepsSavedPayeeAndAsksByDefault() throws {
        let json = #"{"tobiEnabled":true,"tobiPayee":"top"}"#
        let r = try JSONDecoder().decode(GameRule.self, from: Data(json.utf8))
        XCTAssertEqual(r.tobiPayee, .top)
        XCTAssertTrue(r.tobiAskBuster)
    }

    func testAskSettingRoundTrips() throws {
        var r = GameRule()
        r.tobiAskBuster = false
        let back = try JSONDecoder().decode(GameRule.self, from: JSONEncoder().encode(r))
        XCTAssertFalse(back.tobiAskBuster)
    }

    /// 飛ばした人が未指定のあいだは、トップが受け取る（計算が止まらない）。
    func testUnassignedBusterFallsBackToTop() {
        var rule = GameRule()
        rule.tobiEnabled = true
        rule.tobiPenalty = 20
        let ids = (0..<4).map { _ in UUID() }
        let s = ScoreCalculator.settle(participantIDs: ids, rawScores: [61000, 30000, 10000, -1000],
                                       yakitoriFlags: Array(repeating: false, count: 4), rule: rule)
        XCTAssertEqual(s[3].penaltyPoint, -20)
        XCTAssertEqual(s[0].penaltyPoint, 20)
    }
}
