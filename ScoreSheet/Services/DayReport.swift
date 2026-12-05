import Foundation

/// その日の成績（1日ぶんの卓をまとめた集計）。画像にして共有するために使う。
/// 同じ人（名簿の ID が同じ）は卓をまたいで合算する。
struct DayReport {

    /// 1人ぶんの、その日の合計。
    struct Standing: Identifiable, Equatable {
        var id: UUID
        var name: String
        var colorHex: String
        var roundPoint: Int      // 対局ポイント（1000点係数をかけたあと）
        var chipPoint: Int
        var total: Int { roundPoint + chipPoint }
        var games: Int           // 打った回戦数
        var topCount: Int
        var averageRank: Double
        var rank: Int = 0
    }

    /// グラフの1点。x は その日の通し回戦（0 = 開始）。
    struct SeriesPoint: Identifiable, Equatable {
        var id: String { "\(playerID)-\(x)" }
        var playerID: UUID
        var name: String
        var x: Int
        var cumulative: Int
    }

    /// 回戦ごとの表の1マス。
    enum Cell: Equatable {
        case score(point: Int, rank: Int)
        case sitOut      // 回し打ちの抜け番
        case notJoined   // まだ入っていない／もう抜けた
    }

    /// 回戦ごとの表（卓ごと）。
    struct Table: Identifiable {
        var id: UUID
        var title: String
        var startedAt: Date
        var players: [Participant]
        var rows: [[Cell]]             // rows[回戦][人]
        var rawTotals: [Int]           // 入力した値の合計
        var chipPoints: [Int]?         // チップがあれば
        var grandTotals: [Int]?        // 係数やチップで「計」と変わるときだけ
    }

    let date: Date
    let sessions: [TableSession]
    let standings: [Standing]
    let series: [SeriesPoint]
    /// 卓の切れ目（グラフに縦線を引く x）。
    let sessionBoundaries: [Int]
    let tables: [Table]

    var roundCount: Int { tables.reduce(0) { $0 + $1.rows.count } }
    var players: [Participant] {
        standings.map { Participant(id: $0.id, name: $0.name, colorHex: $0.colorHex) }
    }

    init(date: Date, sessions: [TableSession]) {
        self.date = date
        let ordered = sessions.sorted { $0.date < $1.date }
        self.sessions = ordered

        // 登場順に人を並べる（グラフの色・凡例の順番を安定させる）。
        var order: [Participant] = []
        for s in ordered {
            for p in s.participants where !order.contains(where: { $0.id == p.id }) { order.append(p) }
        }
        order = Self.distinctColors(order)

        var roundPt: [UUID: Int] = [:]
        var chipPt: [UUID: Int] = [:]
        var ranks: [UUID: [Int]] = [:]
        var series: [SeriesPoint] = order.map { SeriesPoint(playerID: $0.id, name: $0.name, x: 0, cumulative: 0) }
        var boundaries: [Int] = []
        var tables: [Table] = []
        var x = 0

        for s in ordered {
            let per1000 = s.pointCoefficientPer1000
            let rounds = ScoreCalculator.countedRounds(s).sorted { $0.roundNumber < $1.roundNumber }
            let allSorted = s.sortedRounds
            if x > 0, !rounds.isEmpty { boundaries.append(x) }

            // 卓に入る前までの、その日の累計。
            let base = roundPt
            var rawRunning: [UUID: Int] = [:]
            var rows: [[Cell]] = []

            for r in rounds {
                x += 1
                for p in s.participants {
                    if let pt = r.points.first(where: { $0.participantID == p.id }) {
                        rawRunning[p.id, default: 0] += pt.point
                        ranks[p.id, default: []].append(pt.rank)
                    }
                }
                for p in order {
                    let now = (base[p.id] ?? 0)
                        + ScoreCalculator.roundPoint(rawTotal: rawRunning[p.id] ?? 0, per1000: per1000)
                    series.append(SeriesPoint(playerID: p.id, name: p.name, x: x, cumulative: now))
                }
                let index = allSorted.firstIndex { $0.id == r.id } ?? 0
                rows.append(s.participants.map { p in
                    if let pt = r.points.first(where: { $0.participantID == p.id }) {
                        return .score(point: pt.point, rank: pt.rank)
                    }
                    if s.isBeforeJoin(p.id, roundIndex: index) { return .notJoined }
                    return s.isRotation ? .sitOut : .notJoined
                })
            }

            var rawTotals: [Int] = []
            var chips: [Int] = []
            var grands: [Int] = []
            for p in s.participants {
                let raw = s.roundTotal(for: p.id)
                let converted = ScoreCalculator.roundPoint(rawTotal: raw, per1000: per1000)
                let chip = ScoreCalculator.chipPoint(count: s.chipCount(for: p.id), coefficient: s.chipPointCoefficient)
                roundPt[p.id, default: 0] += converted
                chipPt[p.id, default: 0] += chip
                rawTotals.append(raw)
                chips.append(chip)
                grands.append(converted + chip)
            }
            let hasChips = chips.contains { $0 != 0 }
            let differs = grands != rawTotals

            if !rounds.isEmpty || hasChips {
                tables.append(Table(id: s.id, title: s.displayTitle, startedAt: s.date,
                                    players: s.participants, rows: rows, rawTotals: rawTotals,
                                    chipPoints: hasChips ? chips : nil,
                                    grandTotals: differs ? grands : nil))
            }
        }

        var standings: [Standing] = order.map { p in
            let list = ranks[p.id] ?? []
            return Standing(id: p.id, name: p.name, colorHex: p.colorHex,
                            roundPoint: roundPt[p.id] ?? 0, chipPoint: chipPt[p.id] ?? 0,
                            games: list.count, topCount: list.filter { $0 == 1 }.count,
                            averageRank: list.isEmpty ? 0 : Double(list.reduce(0, +)) / Double(list.count))
        }
        // 総合の高い順。同点はトップ回数 → 平均順位 → 打った数の多い順。
        standings.sort { a, b in
            if a.total != b.total { return a.total > b.total }
            if a.topCount != b.topCount { return a.topCount > b.topCount }
            if a.averageRank != b.averageRank { return a.averageRank < b.averageRank }
            return a.games > b.games
        }
        for i in standings.indices { standings[i].rank = i + 1 }

        self.standings = standings
        self.series = series
        self.sessionBoundaries = boundaries
        self.tables = tables
    }

    /// 同じ色の人がいたら、2人目からは空いている色に振り直す（グラフの線を見分けられるように）。
    static func distinctColors(_ people: [Participant]) -> [Participant] {
        var used: Set<String> = []
        var out: [Participant] = []
        for var p in people {
            let key = p.colorHex.uppercased()
            if used.contains(key) {
                let free = Theme.playerPalette.first { !used.contains($0.uppercased()) }
                    ?? Self.extraColors.first { !used.contains($0.uppercased()) }
                if let free { p.colorHex = free }
            }
            used.insert(p.colorHex.uppercased())
            out.append(p)
        }
        return out
    }

    /// 6色で足りないときの予備（落ち着いた色）。
    static let extraColors = ["4A5568", "B4546E", "5B8C3A", "2B8BB0", "C2703D", "7A6BB8"]

    // MARK: 文字

    /// 「12月5日(土)」
    static func dayTitle(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M月d日(E)"
        return f.string(from: date)
    }

    /// 「四麻・8回戦」「四麻／三麻・2卓・12回戦」
    var summaryLine: String {
        var kinds: [String] = []
        for s in sessions where !kinds.contains(s.displayTitle) { kinds.append(s.displayTitle) }
        var parts = [kinds.joined(separator: "／")]
        if tables.count > 1 { parts.append("\(tables.count)卓") }
        parts.append("\(roundCount)回戦")
        return parts.joined(separator: "・")
    }
}
