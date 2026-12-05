import Foundation

/// 通算成績の集計に使う 1ゲーム分の値。
/// @Model から切り離しておくことで、集計ロジックを画面やデータベース抜きでテストできる。
struct StatsGame: Identifiable, Equatable {
    var id: UUID
    var date: Date
    var gameType: GameType
    var participants: [Participant]
    /// 集計に数える回戦だけ（空行・入力途中は除外済み）。回戦番号順。
    var rounds: [[PlayerRoundPoint]]
    /// そのゲームの総合ポイント（対局×1000点係数＋チップ×チップ係数）。
    var grandTotals: [UUID: Int]
    /// そのゲームでの総合順位。
    var gameRanks: [UUID: Int]
    /// 対局ポイントの生合計（係数をかける前）。
    var roundPointTotals: [UUID: Int]
    var chipCounts: [UUID: Int]
    var tags: [String] = []
    /// ヤキトリを記録できたゲームか（素点入力で、ルールにヤキトリがある）。
    var yakitoriTracked: Bool = false
}

extension StatsGame {
    init(session: TableSession) {
        let results = ScoreCalculator.finalResults(for: session)
        id = session.id
        date = session.date
        gameType = session.gameType
        participants = session.participants
        rounds = ScoreCalculator.countedRounds(session)
            .sorted { $0.roundNumber < $1.roundNumber }
            .map(\.points)
        grandTotals = Dictionary(results.map { ($0.participantID, $0.grandTotal) }, uniquingKeysWith: { a, _ in a })
        gameRanks = Dictionary(results.map { ($0.participantID, $0.rank) }, uniquingKeysWith: { a, _ in a })
        roundPointTotals = Dictionary(results.map { ($0.participantID, $0.roundPointTotal) }, uniquingKeysWith: { a, _ in a })
        chipCounts = Dictionary(session.participants.map { ($0.id, session.chipCount(for: $0.id)) },
                                uniquingKeysWith: { a, _ in a })
        tags = session.tags
        yakitoriTracked = session.inputMode == .rawScore && session.rule.yakitoriEnabled
    }
}

/// 集計の絞り込み条件。
struct StatsFilter: Equatable {
    var gameType: GameType? = nil   // nil = 三麻・四麻すべて
    var year: Int? = nil            // nil = 全期間
    var tag: String? = nil          // nil = タグを問わない
    /// メンツ。空なら全員。指定した全員が入っているゲームだけを数え、成績もこの人たちだけ出す。
    var memberIDs: [UUID] = []
    /// true なら「この顔ぶれだけ」（ほかの人が入ったゲームは数えない）。
    var exactMembers: Bool = false

    func includes(_ game: StatsGame, calendar: Calendar = .current) -> Bool {
        if let gameType, game.gameType != gameType { return false }
        if let year, calendar.component(.year, from: game.date) != year { return false }
        if let tag, !game.tags.contains(tag) { return false }
        if !memberIDs.isEmpty {
            let ids = Set(game.participants.map(\.id))
            if !memberIDs.allSatisfy(ids.contains) { return false }
            if exactMembers && ids != Set(memberIDs) { return false }
        }
        return true
    }
}

/// あるプレイヤーの 1ゲーム分の記録（推移グラフ・直近ゲーム一覧用）。
struct PlayerGameRecord: Identifiable, Equatable {
    var id: UUID            // ゲーム（TableSession）の ID
    var date: Date
    var gameType: GameType
    var grandTotal: Int
    var gameRank: Int
    var roundCount: Int
    var opponents: [String]
    var cumulative: Int     // このゲームまでの総合ポイント累計
}

/// ある相手と同卓したときの成績（見ている本人から見た値）。
struct OpponentRecord: Identifiable, Equatable {
    let id: UUID            // 相手のプレイヤー ID
    var name: String
    var colorHex: String
    var games = 0
    var rounds = 0
    /// 同卓したゲームでの自分の総合ポイント合計。
    var myGrandTotal = 0
    /// 同卓したゲームでの相手の総合ポイント合計。
    var theirGrandTotal = 0
    var myRankSum = 0
    /// 同じ回戦で相手より上の着順だった回数。
    var aboveCount = 0

    var averageRank: Double { rounds == 0 ? 0 : Double(myRankSum) / Double(rounds) }
    /// 相手より上だった割合（回戦単位）。
    var aboveRate: Double { rounds == 0 ? 0 : Double(aboveCount) / Double(rounds) }
    /// 自分 − 相手 の総合ポイント差。
    var difference: Int { myGrandTotal - theirGrandTotal }
}

/// プレイヤー 1人分の通算成績。
struct PlayerStats: Identifiable, Equatable {
    let id: UUID
    var name: String
    var colorHex: String

    var games = 0
    var gameTops = 0            // ゲーム単位の総合1位の回数
    var rounds = 0
    var rankCounts: [Int: Int] = [:]
    var lastCount = 0           // 各回戦の最下位（三麻は3着・四麻は4着）
    var grandTotal = 0
    var roundPointTotal = 0
    var chipCount = 0

    // 素点が残っている回戦だけで数える項目
    var rawRounds = 0
    var rawScoreSum = 0
    var tobiCount = 0
    /// 飛ばした回数（「飛ばした人」の記録がある回戦だけ）。
    var bustCount = 0
    /// ヤキトリを記録できた回戦の数と、ヤキトリになった回数。
    var yakitoriRounds = 0
    var yakitoriCount = 0
    /// 総合ポイントがプラスで終わったゲーム数。
    var plusGames = 0

    var bestRoundPoint: Int? = nil
    var worstRoundPoint: Int? = nil
    var history: [PlayerGameRecord] = []   // 日付の古い順
    /// 同卓した相手ごとの成績（キー＝相手 ID）。並べ替え済みは `opponents`。
    var opponentRecords: [UUID: OpponentRecord] = [:]

    /// 同卓回数の多い順（同数は自分のポイントが多い順）。
    var opponents: [OpponentRecord] {
        opponentRecords.values.sorted { a, b in
            if a.games != b.games { return a.games > b.games }
            if a.myGrandTotal != b.myGrandTotal { return a.myGrandTotal > b.myGrandTotal }
            return a.name < b.name
        }
    }

    // MARK: 率

    private func rate(_ count: Int) -> Double { rounds == 0 ? 0 : Double(count) / Double(rounds) }

    var averageRank: Double {
        guard rounds > 0 else { return 0 }
        let sum = rankCounts.reduce(0) { $0 + $1.key * $1.value }
        return Double(sum) / Double(rounds)
    }
    var topRate: Double { rate(rankCounts[1] ?? 0) }
    var rentaiRate: Double { rate((rankCounts[1] ?? 0) + (rankCounts[2] ?? 0)) }
    var lastRate: Double { rate(lastCount) }

    /// 素点の記録がない（ポイント入力だけ）の場合は nil。
    var tobiRate: Double? { rawRounds == 0 ? nil : Double(tobiCount) / Double(rawRounds) }
    var averageRawScore: Int? { rawRounds == 0 ? nil : Int((Double(rawScoreSum) / Double(rawRounds)).rounded()) }

    /// ヤキトリを記録できた回戦がなければ nil（0% と区別する）。
    var yakitoriRate: Double? { yakitoriRounds == 0 ? nil : Double(yakitoriCount) / Double(yakitoriRounds) }
    /// 飛ばした割合（素点の記録がある回戦あたり）。
    var bustRate: Double? { rawRounds == 0 ? nil : Double(bustCount) / Double(rawRounds) }
    /// 1回戦あたりの対局ポイント（入力した値の平均）。
    var averageRoundPoint: Double? { rounds == 0 ? nil : Double(roundPointTotal) / Double(rounds) }
    /// 1ゲームあたりの総合ポイント。
    var averageGrand: Double? { games == 0 ? nil : Double(grandTotal) / Double(games) }
    /// 総合ポイントがプラスで終わったゲームの割合。
    var plusRate: Double? { games == 0 ? nil : Double(plusGames) / Double(games) }

    var bestGame: PlayerGameRecord? { history.max { $0.grandTotal < $1.grandTotal } }
    var worstGame: PlayerGameRecord? { history.min { $0.grandTotal < $1.grandTotal } }
}

/// プレイヤー別の通算成績を集計する（純粋関数）。
enum PlayerStatsCalculator {

    /// - Parameters:
    ///   - games: 全ゲーム
    ///   - filter: 種別・年の絞り込み
    ///   - roster: 名簿の最新の名前と色（改名後の名前で表示するため）。名簿にいない人は記録時の名前を使う
    /// - Returns: 総合ポイントの高い順
    static func aggregate(games: [StatsGame],
                          filter: StatsFilter = StatsFilter(),
                          roster: [UUID: (name: String, colorHex: String)] = [:],
                          calendar: Calendar = .current) -> [PlayerStats] {
        let target = games
            .filter { filter.includes($0, calendar: calendar) && !$0.rounds.isEmpty }
            .sorted { $0.date < $1.date }

        var stats: [UUID: PlayerStats] = [:]
        let members = Set(filter.memberIDs)

        for game in target {
            let n = game.gameType.playerCount   // ラスの判定は卓の人数で（回し打ちでも 3 or 4）
            for p in game.participants where members.isEmpty || members.contains(p.id) {
                var s = stats[p.id] ?? PlayerStats(id: p.id,
                                                   name: roster[p.id]?.name ?? p.name,
                                                   colorHex: roster[p.id]?.colorHex ?? p.colorHex)
                if roster[p.id] == nil {
                    // 名簿にいない人は、いちばん新しい記録の名前・色で表示する。
                    s.name = p.name
                    s.colorHex = p.colorHex
                }

                let grand = game.grandTotals[p.id] ?? 0
                let gameRank = game.gameRanks[p.id] ?? 0
                s.games += 1
                if gameRank == 1 { s.gameTops += 1 }
                if grand > 0 { s.plusGames += 1 }
                s.grandTotal += grand
                s.roundPointTotal += game.roundPointTotals[p.id] ?? 0
                s.chipCount += game.chipCounts[p.id] ?? 0

                for round in game.rounds {
                    guard let entry = round.first(where: { $0.participantID == p.id }) else { continue }
                    s.rounds += 1
                    s.rankCounts[entry.rank, default: 0] += 1
                    if entry.rank == n { s.lastCount += 1 }
                    s.bestRoundPoint = max(s.bestRoundPoint ?? entry.point, entry.point)
                    s.worstRoundPoint = min(s.worstRoundPoint ?? entry.point, entry.point)
                    if let raw = entry.rawScore {
                        s.rawRounds += 1
                        s.rawScoreSum += raw
                        if raw < 0 { s.tobiCount += 1 }
                        if game.yakitoriTracked {
                            s.yakitoriRounds += 1
                            if entry.isYakitori == true { s.yakitoriCount += 1 }
                        }
                    }
                    s.bustCount += round.filter { $0.participantID != p.id && $0.busterID == p.id }.count
                }

                // 同卓した相手ごとの集計
                for q in game.participants where q.id != p.id {
                    var o = s.opponentRecords[q.id] ?? OpponentRecord(
                        id: q.id,
                        name: roster[q.id]?.name ?? q.name,
                        colorHex: roster[q.id]?.colorHex ?? q.colorHex)
                    if roster[q.id] == nil {
                        o.name = q.name
                        o.colorHex = q.colorHex
                    }
                    o.games += 1
                    o.myGrandTotal += grand
                    o.theirGrandTotal += game.grandTotals[q.id] ?? 0
                    for round in game.rounds {
                        guard let mine = round.first(where: { $0.participantID == p.id }),
                              let theirs = round.first(where: { $0.participantID == q.id }) else { continue }
                        o.rounds += 1
                        o.myRankSum += mine.rank
                        if mine.rank < theirs.rank { o.aboveCount += 1 }
                    }
                    s.opponentRecords[q.id] = o
                }

                let cumulative = (s.history.last?.cumulative ?? 0) + grand
                s.history.append(PlayerGameRecord(
                    id: game.id,
                    date: game.date,
                    gameType: game.gameType,
                    grandTotal: grand,
                    gameRank: gameRank,
                    roundCount: game.rounds.count,
                    opponents: game.participants.filter { $0.id != p.id }.map { roster[$0.id]?.name ?? $0.name },
                    cumulative: cumulative
                ))
                stats[p.id] = s
            }
        }

        return stats.values.sorted { a, b in
            if a.grandTotal != b.grandTotal { return a.grandTotal > b.grandTotal }
            if a.averageRank != b.averageRank { return a.averageRank < b.averageRank }
            return a.name < b.name
        }
    }

    /// 絞り込みの選択肢に出す年（新しい順）。
    static func availableYears(_ games: [StatsGame], calendar: Calendar = .current) -> [Int] {
        Array(Set(games.map { calendar.component(.year, from: $0.date) })).sorted(by: >)
    }

    /// 絞り込みの選択肢に出すタグ（使われている回数の多い順）。
    static func availableTags(_ games: [StatsGame]) -> [String] {
        var counts: [String: Int] = [:]
        for g in games { for t in Set(g.tags) { counts[t, default: 0] += 1 } }
        return counts.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }.map(\.key)
    }

    /// よく打つ顔ぶれ（ゲーム数の多い順）。2ゲーム以上そろった顔ぶれだけ。
    static func frequentLineups(_ games: [StatsGame], limit: Int = 3) -> [(ids: [UUID], games: Int)] {
        var counts: [Set<UUID>: Int] = [:]
        var order: [Set<UUID>: [UUID]] = [:]
        for g in games where !g.rounds.isEmpty {
            let key = Set(g.participants.map(\.id))
            counts[key, default: 0] += 1
            if order[key] == nil { order[key] = g.participants.map(\.id) }
        }
        return counts.filter { $0.value >= 2 }
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map { (ids: order[$0.key] ?? Array($0.key), games: $0.value) }
    }

    /// メンツ選びの候補（記録に出てくる人だけ）。名簿の人を名簿順に先に、名簿にいない人を後ろに並べる。
    static func memberCandidates(_ games: [StatsGame],
                                 roster: [(id: UUID, name: String, colorHex: String)]) -> [Participant] {
        let appeared = Set(games.flatMap { $0.participants.map(\.id) })
        var list = roster.filter { appeared.contains($0.id) }
            .map { Participant(id: $0.id, name: $0.name, colorHex: $0.colorHex) }
        var seen = Set(list.map(\.id))
        for g in games.sorted(by: { $0.date > $1.date }) {
            for p in g.participants where !seen.contains(p.id) {
                list.append(p)
                seen.insert(p.id)
            }
        }
        return list
    }
}

extension Double {
    /// 0.253 → "25.3%"
    var percentString: String { String(format: "%.1f%%", self * 100) }
}
