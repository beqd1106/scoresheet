import Foundation

/// スコア計算ロジック（View から分離した純粋関数群）。
enum ScoreCalculator {

    // MARK: - 回戦

    /// トップ以外のポイント合計 × -1 でトップポイントを算出。
    /// 例) 四麻 2着+5,3着-15,4着-30 → トップ = -(5-15-30) = +40
    static func autoTopPoint(others: [Int]) -> Int {
        -others.reduce(0, +)
    }

    /// 全員のポイント合計が 0 か検証。
    static func isRoundBalanced(_ points: [Int]) -> Bool {
        points.reduce(0, +) == 0
    }

    // MARK: - チップ

    /// チップポイント = 枚数 × 1枚あたり係数（四捨五入で整数化）。
    static func chipPoint(count: Int, coefficient: Double) -> Int {
        Int((Double(count) * coefficient).rounded())
    }

    // MARK: - 場代

    /// 場代の端数をそろえる単位として選べる値。
    static let tableFeeUnits = [1, 10, 100]

    /// 実際に使う単位。トップが多く持つのは「1単位まで」にしたいので、
    /// 1人ぶんが単位に届かないときや、端数が1単位を超えるときは小さい単位に下げる。
    /// 例：10000を3人・100単位 → 3300（端数100）でOK／1000を4人・100単位 → 端数200なので10単位で250ずつ。
    static func effectiveFeeUnit(fee: Int, count: Int, unit: Int) -> Int {
        guard count > 0 else { return 1 }
        for u in tableFeeUnits.reversed() where u <= max(unit, 1) && u > 1 {
            let each = fee / count / u * u
            if each >= u && fee - each * count <= u { return u }
        }
        return 1
    }

    /// 場代の合計を人数で均等に割った、1人ぶんの額（入力と同じ並び）。
    /// 1人ぶんは `unit` 単位で切りそろえ、余った分は勝ち頭（総合計がいちばん高い人・同点は前の席）がまとめて持つ。
    /// `first` を指定すると、その人が余りを持つ（同点の勝ち頭から選んだ人）。
    /// 合計は必ず `fee` に一致する。
    static func tableFeeShares(fee: Int, grandTotals: [Int], first: Int? = nil, unit: Int = 1) -> [Int] {
        let n = grandTotals.count
        guard n > 0, fee > 0 else { return Array(repeating: 0, count: n) }
        let u = effectiveFeeUnit(fee: fee, count: n, unit: unit)
        let each = fee / n / u * u
        var top: Int = 0
        if let first, first >= 0, first < n {
            top = first
        } else {
            // 総合計がいちばん高い人（同点は前の席の人）
            for i in 1..<max(n, 1) where grandTotals[i] > grandTotals[top] { top = i }
        }
        var shares = Array(repeating: each, count: n)
        shares[top] += fee - each * n
        return shares
    }

    /// 場代の計算結果。
    struct TableFeeSplit: Equatable {
        /// 1人ぶん（入力と同じ並び）。合計は場代に一致。
        var shares: [Int]
        /// 総合計がいちばん高い人たち（同点なら2人以上）。
        var topIndices: [Int]
        /// 端数を持つ人（勝ち頭）。
        var extraIndex: Int
        /// 勝ち頭がほかの人より多く持つ額（0 なら割り切れた）。
        var extra: Int
        /// ほかの人の1人ぶん。
        var each: Int
        /// 勝ち頭に集めるときの、まとめて払う人。1人いくらのときは nil。
        var collectorIndex: Int?
        /// 勝ち頭に集めるときの「場代こみ」の値。1人いくらのときは nil。
        var adjusted: [Int]?
        /// 勝ち頭に集めるときの、各人の増減（勝ち頭は＋、ほかは−の1人ぶん）。
        var transfers: [Int]?
    }

    /// 場代を割る。場代なし・0円・人がいないときは nil。
    /// collect では、勝ち頭が場代をまとめて払い、ほかの人は1人ぶんを勝ち頭に渡す。
    /// 勝ち頭の場代こみ = 総合計 ＋（場代 − 自分の1人ぶん）、ほかの人 = 総合計 − 1人ぶん（合計は変わらない）。
    static func tableFee(fee: Int, grandTotals: [Int], mode: TableFeeMode,
                         ids: [UUID] = [], collectorID: UUID? = nil, unit: Int = 1) -> TableFeeSplit? {
        let n = grandTotals.count
        guard mode != .off, fee > 0, n > 0 else { return nil }
        let best = grandTotals.max() ?? 0
        let tops: [Int] = (0..<n).filter { (i: Int) -> Bool in grandTotals[i] == best }
        // 余りを持つ人：同点の勝ち頭から選ばれた人がいればその人。いなければ前の席の人。
        var c = tops[0]
        if let cid = collectorID, ids.count == n, let k = ids.firstIndex(of: cid), tops.contains(k) { c = k }
        let shares = tableFeeShares(fee: fee, grandTotals: grandTotals, first: c, unit: unit)
        let each = n > 1 ? shares[c == 0 ? 1 : 0] : shares[c]
        let extra = shares[c] - each
        guard mode == .collect else {
            return TableFeeSplit(shares: shares, topIndices: tops, extraIndex: c, extra: extra, each: each,
                                 collectorIndex: nil, adjusted: nil, transfers: nil)
        }
        var transfers: [Int] = []
        var adjusted: [Int] = []
        for i in 0..<n {
            let t: Int = (i == c) ? (fee - shares[c]) : -shares[i]
            transfers.append(t)
            adjusted.append(grandTotals[i] + t)
        }
        return TableFeeSplit(shares: shares, topIndices: tops, extraIndex: c, extra: extra, each: each,
                             collectorIndex: c, adjusted: adjusted, transfers: transfers)
    }

    /// 端数の知らせ（例：「割り切れない100は、トップのAさんが持ちます」）。割り切れたら nil。
    static func tableFeeExtraNote(_ s: TableFeeSplit, names: [String]) -> String? {
        guard s.extra > 0, s.extraIndex < names.count else { return nil }
        return "1人\(s.each)ずつにそろえ、端数の\(s.extra)はトップの\(names[s.extraIndex])さんが持ちます。"
    }

    /// 卓の場代（参加者の並び）。場代なし・0 なら nil。
    static func tableFee(for session: TableSession) -> TableFeeSplit? {
        let e = session.extras
        guard e.tableFee > 0, !session.participants.isEmpty else { return nil }
        let results = finalResults(for: session)
        let grands = session.participants.map { p in results.first { $0.participantID == p.id }?.grandTotal ?? 0 }
        return tableFee(fee: e.tableFee, grandTotals: grands, mode: e.resolvedTableFeeMode,
                        ids: session.participants.map(\.id), collectorID: e.tableFeeCollectorID,
                        unit: e.resolvedTableFeeUnit)
    }

    // MARK: - 1000点係数（補助機能）

    /// 持ち点差からポイントを算出したい場合の補助。
    /// scoreDiffFromOrigin: 原点（例 25000）との差分。
    /// per1000: 1000点あたりのポイント係数。
    static func pointFromScore(scoreDiffFromOrigin: Int, per1000: Double) -> Int {
        Int((Double(scoreDiffFromOrigin) / 1000.0 * per1000).rounded())
    }

    // MARK: - 素点から自動計算

    /// 素点（終局時の持ち点）からその回戦のポイントを算出する。
    /// 返り値は入力と同じ並び順。合計は必ず 0（オカ・端数はトップで調整）。
    ///
    /// 計算順：
    ///   1) 順位を決める（点数の高い順・同点は席順が上の人が上位）
    ///   2) (持ち点 − 返し点) ÷ 1000 を端数処理
    ///   3) 順位点（ウマ）を加算
    ///   4) トビ・ヤキトリ・クビの罰符を授受
    ///   5) 合計が 0 になるよう残り（＝オカ＋端数）をトップに寄せる
    static func settle(participantIDs: [UUID],
                       rawScores: [Int],
                       yakitoriFlags: [Bool],
                       busterIDs: [UUID?] = [],
                       tiePriority: [Int]? = nil,
                       rule: GameRule) -> [RoundSettlement] {
        let n = participantIDs.count
        guard n > 0, rawScores.count == n else { return [] }
        let yakitori = yakitoriFlags.count == n ? yakitoriFlags : Array(repeating: false, count: n)

        // 1) 順位（同点は tiePriority の小さい人が上位。指定がなければ席順＝配列の前の人が上位）
        let pri: [Int] = (tiePriority?.count == n) ? (tiePriority ?? []) : Array(0..<n)
        let order: [Int] = (0..<n).sorted { (a: Int, b: Int) -> Bool in
            if rawScores[a] != rawScores[b] { return rawScores[a] > rawScores[b] }
            if pri[a] != pri[b] { return pri[a] < pri[b] }
            return a < b
        }
        var rankOf = Array(repeating: 0, count: n)
        for (pos, idx) in order.enumerated() { rankOf[idx] = pos + 1 }
        let topIndex = order[0]

        // 2) 素点差
        let base = (0..<n).map { i in
            rule.rounding.apply(Double(rawScores[i] - rule.returnPoints) / 1000.0)
        }

        // 3) ウマ
        let uma = rule.normalizedUma(playerCount: n)
        let umaPt = (0..<n).map { uma[rankOf[$0] - 1] }

        // 4) 罰符
        var penalty = Array(repeating: 0, count: n)
        let isTobi = (0..<n).map { i in
            guard rule.tobiEnabled else { return false }
            return rawScores[i] < 0 || (rule.tobiIncludesZero && rawScores[i] == 0)
        }
        // 「飛ばした人が受け取る」設定のときは、支払う人ごとに受取先が変わる。
        // 指定がない場合はトップが受け取る（入力待ちでも計算が止まらないように）。
        let busters = busterIDs.count == n ? busterIDs : Array(repeating: nil, count: n)
        var busterIndexOf: [Int: Int] = [:]
        if rule.tobiPayee == .buster {
            for i in 0..<n where isTobi[i] {
                if let bid = busters[i], let idx = participantIDs.firstIndex(of: bid), idx != i {
                    busterIndexOf[i] = idx
                }
            }
        }
        applyPenalty(&penalty, payers: (0..<n).filter { isTobi[$0] },
                     amount: rule.tobiPenalty, payee: rule.tobiPayee, unit: rule.tobiUnit,
                     topIndex: topIndex, count: n, receiverOverride: busterIndexOf)

        let isYakitori = (0..<n).map { rule.yakitoriEnabled && yakitori[$0] }
        applyPenalty(&penalty, payers: (0..<n).filter { isYakitori[$0] },
                     amount: rule.yakitoriPenalty, payee: rule.yakitoriPayee, unit: rule.yakitoriUnit,
                     topIndex: topIndex, count: n)

        let isKubi = (0..<n).map { i -> Bool in
            guard rule.kubiEnabled else { return false }
            switch rule.kubiCondition {
            case .lastPlace:      return rankOf[i] == n
            case .belowThreshold: return rawScores[i] < rule.kubiThreshold
            }
        }
        applyPenalty(&penalty, payers: (0..<n).filter { isKubi[$0] },
                     amount: rule.kubiPenalty, payee: rule.kubiPayee, unit: rule.kubiUnit,
                     topIndex: topIndex, count: n)

        // 5) オカ＋端数をトップへ
        let subtotal = (0..<n).map { base[$0] + umaPt[$0] + penalty[$0] }
        let residue = -subtotal.reduce(0, +)

        return (0..<n).map { i in
            RoundSettlement(participantID: participantIDs[i],
                            rank: rankOf[i],
                            basePoint: base[i],
                            umaPoint: umaPt[i],
                            penaltyPoint: penalty[i],
                            okaPoint: i == topIndex ? residue : 0,
                            isTobi: isTobi[i],
                            isYakitori: isYakitori[i],
                            isKubi: isKubi[i])
        }
    }

    /// 罰符の授受を penalty 配列へ加算する。
    /// ・場に払う(.pot)   … 支払う人が 1口ぶんを出し、受け取る人で分ける
    /// ・人に払う(.perPerson) … 受け取る人ごとに満額を払う（支払いは人数倍）
    /// 山分けで割り切れない分はここでは配らず、最後のトップ調整で吸収させる。
    private static func applyPenalty(_ penalty: inout [Int],
                                     payers: [Int],
                                     amount: Int,
                                     payee: PenaltyPayee,
                                     unit: PenaltyUnit,
                                     topIndex: Int,
                                     count: Int,
                                     receiverOverride: [Int: Int] = [:]) {
        guard !payers.isEmpty, amount != 0 else { return }
        let baseReceivers: [Int] = payee == .others
            ? (0..<count).filter { !payers.contains($0) }
            : [topIndex]   // .top と、受取先未指定の .buster はトップ

        for payer in payers {
            // 自分から自分へは払わない（該当者がトップだった場合など）。
            let receivers = (receiverOverride[payer].map { [$0] } ?? baseReceivers)
                .filter { $0 != payer }
            guard !receivers.isEmpty else { continue }

            switch unit {
            case .perPerson:
                for i in receivers {
                    penalty[i] += amount
                    penalty[payer] -= amount
                }
            case .pot:
                penalty[payer] -= amount
                let each = amount / receivers.count
                for i in receivers { penalty[i] += each }
            }
        }
    }

    /// 素点入力が全員そろっているか。
    static func isRawRoundComplete(_ scores: [Int?]) -> Bool {
        !scores.isEmpty && scores.allSatisfy { $0 != nil }
    }

    /// 素点合計が想定どおりか（＝入力ミス検知）。
    static func isRawRoundBalanced(_ scores: [Int], rule: GameRule, playerCount: Int) -> Bool {
        scores.reduce(0, +) == rule.expectedTotalScore(playerCount: playerCount)
    }

    // MARK: - 最終集計

    /// 対局ポイント（各回の入力合計）を 1000点係数で換算した pt。
    static func roundPoint(rawTotal: Int, per1000: Double) -> Int {
        Int((Double(rawTotal) * per1000).rounded())
    }

    /// セッション全体の最終集計を算出し、総合ポイント降順で順位付けして返す。
    /// 総合ポイント = 対局ポイント合計 × 1000点係数 + チップ枚数 × チップ係数。
    static func finalResults(for session: TableSession) -> [FinalResult] {
        let coeff = session.chipPointCoefficient
        let per1000 = session.pointCoefficientPer1000

        var partials: [FinalResult] = session.participants.map { p in
            let rawTotal = session.roundTotal(for: p.id)
            let roundPt = roundPoint(rawTotal: rawTotal, per1000: per1000)
            let chipCount = session.chipCount(for: p.id)
            let chipTotal = chipPoint(count: chipCount, coefficient: coeff)

            let ranks: [Int] = countedRounds(session).compactMap { $0.rank(for: p.id) }
            let topCount = ranks.filter { $0 == 1 }.count
            let avgRank = ranks.isEmpty ? 0 : Double(ranks.reduce(0, +)) / Double(ranks.count)

            return FinalResult(
                participantID: p.id,
                name: p.name,
                colorHex: p.colorHex,
                roundPointTotal: rawTotal,   // 各回入力の生合計（合計行に表示）
                chipPointTotal: chipTotal,
                grandTotal: roundPt + chipTotal,
                topCount: topCount,
                averageRank: avgRank,
                rank: 0
            )
        }

        // 総合降順。同点は 対局ポイント → トップ回数 → 平均順位(昇順) で決定。
        partials.sort { a, b in
            if a.grandTotal != b.grandTotal { return a.grandTotal > b.grandTotal }
            if a.roundPointTotal != b.roundPointTotal { return a.roundPointTotal > b.roundPointTotal }
            if a.topCount != b.topCount { return a.topCount > b.topCount }
            return a.averageRank < b.averageRank
        }

        for i in partials.indices { partials[i].rank = i + 1 }
        return partials
    }

    /// 順位の集計に数える回戦（空行・入力途中を除く）。
    static func countedRounds(_ session: TableSession) -> [RoundResult] {
        // 回し打ちでは抜け番の人が記録に入らないため、卓の人数で判定する。
        session.rounds.filter { $0.isCounted(playerCount: session.seatCount) }
    }

    // MARK: - 推移グラフ用

    /// 回戦ごとの累計ポイント（対局のみ・チップ除く）を各プレイヤー分。
    /// roundNumber 0 = 開始点(0)。以降は各回終了時点の累計。
    static func cumulativeSeries(for session: TableSession) -> [CumulativePoint] {
        let rounds = session.sortedRounds
        var out: [CumulativePoint] = []
        for p in session.participants {
            var running = 0
            out.append(CumulativePoint(participantID: p.id, name: p.name, colorHex: p.colorHex,
                                       roundNumber: 0, cumulative: 0))
            for r in rounds {
                running += r.point(for: p.id)
                out.append(CumulativePoint(participantID: p.id, name: p.name, colorHex: p.colorHex,
                                           roundNumber: r.roundNumber, cumulative: running))
            }
        }
        return out
    }

    /// 各プレイヤーの順位分布（rank -> 回数）。
    static func rankDistribution(for session: TableSession) -> [UUID: [Int: Int]] {
        var dist: [UUID: [Int: Int]] = [:]
        for p in session.participants {
            var counts: [Int: Int] = [:]
            for r in countedRounds(session) {
                if let rank = r.rank(for: p.id) { counts[rank, default: 0] += 1 }
            }
            dist[p.id] = counts
        }
        return dist
    }
}

/// 累計推移グラフの1点。
struct CumulativePoint: Identifiable {
    let id = UUID()
    let participantID: UUID
    let name: String
    let colorHex: String
    let roundNumber: Int
    let cumulative: Int
}
