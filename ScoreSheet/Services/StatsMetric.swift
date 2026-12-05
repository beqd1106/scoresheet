import Foundation

/// プレイヤー別成績の一覧で「何で並べるか」。
/// 率の指標は、その指標を出せる回数（分母）も持ち、回数が少ない人は「参考」に分ける。
enum StatsMetric: String, CaseIterable, Identifiable {
    // 基本
    case grandTotal, averageRoundPoint, averageGrand, plusRate, averageRank, topRate, rentaiRate, lastRate
    // 特殊（ネタ）
    case yakitoriRate, tobiRate, bustRate, averageRawScore, chip

    var id: String { rawValue }

    enum Group: String, CaseIterable { case basic = "基本の成績", fun = "ヤキトリ・トビなど" }

    var group: Group {
        switch self {
        case .yakitoriRate, .tobiRate, .bustRate, .averageRawScore, .chip: return .fun
        default: return .basic
        }
    }

    var title: String {
        switch self {
        case .grandTotal: return "総合ポイント"
        case .averageRoundPoint: return "平均ポイント（1回戦）"
        case .averageGrand: return "平均総合（1ゲーム）"
        case .plusRate: return "プラス率（ゲーム）"
        case .averageRank: return "平均順位"
        case .topRate: return "トップ率"
        case .rentaiRate: return "連対率"
        case .lastRate: return "ラス率"
        case .yakitoriRate: return "ヤキトリ率"
        case .tobiRate: return "トビ率"
        case .bustRate: return "飛ばし率"
        case .averageRawScore: return "平均素点"
        case .chip: return "チップ"
        }
    }

    /// 短い見出し（一覧の行に出す）。
    var shortTitle: String {
        switch self {
        case .averageRoundPoint: return "平均pt"
        case .averageGrand: return "平均総合"
        case .plusRate: return "プラス率"
        default: return title
        }
    }

    /// 高いほうがよい指標か（並べ替えの初期の向き）。平均順位・ラス率・ヤキトリ率・トビ率は低いほうがよい。
    var higherIsBetter: Bool {
        switch self {
        case .averageRank, .lastRate, .yakitoriRate, .tobiRate: return false
        default: return true
        }
    }

    /// 値。出せないとき（分母 0）は nil。
    func value(_ s: PlayerStats) -> Double? {
        switch self {
        case .grandTotal: return Double(s.grandTotal)
        case .averageRoundPoint: return s.averageRoundPoint
        case .averageGrand: return s.averageGrand
        case .plusRate: return s.plusRate
        case .averageRank: return s.rounds == 0 ? nil : s.averageRank
        case .topRate: return s.rounds == 0 ? nil : s.topRate
        case .rentaiRate: return s.rounds == 0 ? nil : s.rentaiRate
        case .lastRate: return s.rounds == 0 ? nil : s.lastRate
        case .yakitoriRate: return s.yakitoriRate
        case .tobiRate: return s.tobiRate
        case .bustRate: return s.bustRate
        case .averageRawScore: return s.averageRawScore.map(Double.init)
        case .chip: return Double(s.chipCount)
        }
    }

    /// 値の表示（出せないときは「—」）。
    func display(_ s: PlayerStats) -> String {
        guard let v = value(s) else { return "—" }
        switch self {
        case .grandTotal: return s.grandTotal.signedPointString
        case .averageRoundPoint, .averageGrand: return String(format: "%+.1f", v)
        case .averageRank: return String(format: "%.2f", v)
        case .plusRate, .topRate, .rentaiRate, .lastRate, .yakitoriRate, .tobiRate, .bustRate: return v.percentString
        case .averageRawScore: return "\(Int(v))"
        case .chip: return "\(s.chipCount.signedPointString)枚"
        }
    }

    /// その指標を出した回数（分母）。
    func sampleSize(_ s: PlayerStats) -> Int {
        switch self {
        case .grandTotal, .chip, .averageGrand, .plusRate: return s.games
        case .averageRoundPoint, .averageRank, .topRate, .rentaiRate, .lastRate: return s.rounds
        case .yakitoriRate: return s.yakitoriRounds
        case .tobiRate, .bustRate, .averageRawScore: return s.rawRounds
        }
    }

    /// 回数の添え書き（例：「2/16回」「16回戦」「5ゲーム」）。
    func sampleText(_ s: PlayerStats) -> String {
        switch self {
        case .yakitoriRate: return "\(s.yakitoriCount)/\(s.yakitoriRounds)回"
        case .tobiRate: return "\(s.tobiCount)/\(s.rawRounds)回"
        case .bustRate: return "\(s.bustCount)/\(s.rawRounds)回"
        case .topRate: return "\(s.rankCounts[1] ?? 0)/\(s.rounds)回"
        case .lastRate: return "\(s.lastCount)/\(s.rounds)回"
        case .rentaiRate: return "\((s.rankCounts[1] ?? 0) + (s.rankCounts[2] ?? 0))/\(s.rounds)回"
        case .plusRate: return "\(s.plusGames)/\(s.games)ゲーム"
        case .averageRoundPoint, .averageRank, .averageRawScore: return "\(sampleSize(s))回戦"
        case .grandTotal, .chip, .averageGrand: return "\(s.games)ゲーム"
        }
    }

    /// 分母の単位（「10回戦以上」「3ゲーム以上」）。
    var sampleUnit: String {
        switch self {
        case .grandTotal, .chip, .averageGrand, .plusRate: return "ゲーム"
        default: return "回戦"
        }
    }

    /// これより回数が少ない人は「参考」に分ける。合計で比べる指標は分けない。
    var minimumSample: Int {
        switch self {
        case .grandTotal, .chip: return 0
        case .averageGrand, .plusRate: return 3
        default: return 10
        }
    }

    /// 並べ替え。回数が足りない人・値が出せない人は reference に回す。
    static func ranked(_ stats: [PlayerStats], by metric: StatsMetric, descending: Bool)
        -> (main: [PlayerStats], reference: [PlayerStats]) {
        func order(_ a: PlayerStats, _ b: PlayerStats) -> Bool {
            let va = metric.value(a), vb = metric.value(b)
            switch (va, vb) {
            case let (x?, y?) where x != y: return descending ? x > y : x < y
            case (nil, _?): return false
            case (_?, nil): return true
            default:
                if a.grandTotal != b.grandTotal { return a.grandTotal > b.grandTotal }
                return a.name < b.name
            }
        }
        let enough = stats.filter { metric.value($0) != nil && metric.sampleSize($0) >= metric.minimumSample }
        let ids = Set(enough.map(\.id))
        let rest = stats.filter { !ids.contains($0.id) }
        return (enough.sorted(by: order), rest.sorted(by: order))
    }
}
