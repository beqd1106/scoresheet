import Foundation

/// チップの入れ方。
enum ChipInputMode: String, Codable, CaseIterable, Identifiable {
    case delta   // 増減を入れる（これまでの方式：+3 / -2 など）
    case stock   // 持ち枚数を入れる（最初の枚数・途中の追加・最後の枚数から増減を出す）

    var id: String { rawValue }
    var displayName: String { self == .delta ? "増減を入れる" : "持ち枚数を入れる" }
    var summary: String {
        self == .delta
        ? "各人のチップの増減（+3、-2 など）をそのまま入れます。"
        : "最初の枚数と最後に持っている枚数を入れると、増減を自動で出します。途中で枚数を追加した人も記録できます。"
    }
}

/// 場代の扱い。
enum TableFeeMode: String, Codable, CaseIterable, Identifiable {
    case off       // 場代なし（表に出さない）
    case split     // 1人いくらかを出すだけ
    case collect   // 勝ち頭に集める（勝ち頭がまとめて払い、ほかの人は勝ち頭に渡す）

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .off: return "なし"
        case .split: return "1人いくら"
        case .collect: return "勝ち頭に集める"
        }
    }
    var summary: String {
        switch self {
        case .off: return "場代の行を出しません。"
        case .split: return "場代の合計を全員で均等に割り、1人いくらかを出します。点数は変わりません。"
        case .collect: return "総合計がいちばん高い人（勝ち頭）が場代をまとめて払う形にします。ほかの人の1人ぶんを勝ち頭に足し、「場代こみ」の行に出します。総合計・順位・成績は変わりません。"
        }
    }

    /// アプリの設定で選んだ既定（新しいゲームと、場代の扱いを変えていないゲームで使う）。
    static var appDefault: TableFeeMode {
        UserDefaults.standard.string(forKey: AppSettingsKey.tableFeeMode).flatMap(TableFeeMode.init(rawValue:)) ?? .split
    }

    /// 端数をそろえる単位の既定（アプリの設定。未設定なら100）。
    static var appDefaultUnit: Int {
        let v = UserDefaults.standard.integer(forKey: AppSettingsKey.tableFeeUnit)
        return ScoreCalculator.tableFeeUnits.contains(v) ? v : 100
    }
}

/// 持ち枚数方式の、1人ぶんの記録。
struct ChipStock: Codable, Equatable {
    /// 最初の枚数。nil なら卓の既定値（全員共通）。
    var start: Int?
    /// 途中で追加した枚数（追加した回ごと）。
    var adds: [Int] = []
    /// 最後に持っている枚数。nil は「まだ数えていない」（0枚とは別）。
    var final: Int?

    init(start: Int? = nil, adds: [Int] = [], final: Int? = nil) {
        self.start = start
        self.adds = adds
        self.final = final
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decodeIfPresent(Int.self, forKey: .start)
        adds = try c.decodeIfPresent([Int].self, forKey: .adds) ?? []
        final = try c.decodeIfPresent(Int.self, forKey: .final)
    }
}

/// 卓ごとの追加の設定・記録（チップの持ち枚数、途中参加）。
/// スキーマを増やさないよう、TableSession.extrasJSON に JSON で持つ。
/// 古い版で作った卓や、項目が欠けたデータでも読めるよう、すべて省略可で読む。
struct SessionExtras: Codable, Equatable {
    var chipMode: ChipInputMode = .delta
    /// 持ち枚数方式で、最初の枚数の既定値（全員共通）。
    var chipStartDefault: Int = 20
    /// 持ち枚数方式の記録。キーは参加者IDの文字列。
    var chipStocks: [String: ChipStock] = [:]
    /// 途中から入った人と、その人が最初に入った回戦のID（参加者IDの文字列 → 回戦ID）。
    var joinedAt: [String: UUID] = [:]
    /// 場代の合計（全員で均等に割る。総合計には入れない）。0 は「入れていない」。
    var tableFee: Int = 0
    /// このゲームの場代の扱い。nil はアプリの設定に従う。
    var tableFeeMode: TableFeeMode?
    /// 勝ち頭が同点のとき、まとめて払う人（参加者ID）。nil なら前の席の人。
    var tableFeeCollectorID: UUID?
    /// 1人ぶんをそろえる単位（1・10・100）。nil はアプリの設定に従う。
    var tableFeeUnit: Int?

    var resolvedTableFeeUnit: Int { tableFeeUnit ?? TableFeeMode.appDefaultUnit }

    /// 実際に使う場代の扱い。
    var resolvedTableFeeMode: TableFeeMode { tableFeeMode ?? TableFeeMode.appDefault }

    static let defaultChipStart = 20

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chipMode = (try? c.decodeIfPresent(ChipInputMode.self, forKey: .chipMode)) ?? .delta
        chipStartDefault = try c.decodeIfPresent(Int.self, forKey: .chipStartDefault) ?? SessionExtras.defaultChipStart
        chipStocks = try c.decodeIfPresent([String: ChipStock].self, forKey: .chipStocks) ?? [:]
        joinedAt = try c.decodeIfPresent([String: UUID].self, forKey: .joinedAt) ?? [:]
        tableFee = max(0, try c.decodeIfPresent(Int.self, forKey: .tableFee) ?? 0)
        tableFeeMode = try? c.decodeIfPresent(TableFeeMode.self, forKey: .tableFeeMode)
        tableFeeCollectorID = try? c.decodeIfPresent(UUID.self, forKey: .tableFeeCollectorID)
        tableFeeUnit = (try? c.decodeIfPresent(Int.self, forKey: .tableFeeUnit)).flatMap { $0 }
    }

    // MARK: 持ち枚数の計算

    func stock(for id: UUID) -> ChipStock { chipStocks[id.uuidString] ?? ChipStock() }

    mutating func setStock(_ s: ChipStock, for id: UUID) { chipStocks[id.uuidString] = s }

    /// その人の最初の枚数（個別の指定がなければ既定値）。
    func startCount(for id: UUID) -> Int { stock(for: id).start ?? chipStartDefault }

    /// 最初＋追加の合計（その人が卓に持ち込んだ枚数）。
    func broughtIn(for id: UUID) -> Int { startCount(for: id) + stock(for: id).adds.reduce(0, +) }

    /// 増減（最後 − 持ち込んだ枚数）。最後が未入力なら nil。
    func delta(for id: UUID) -> Int? {
        guard let f = stock(for: id).final else { return nil }
        return f - broughtIn(for: id)
    }

    /// 全員の最後の枚数がそろっているか。
    func isStockComplete(_ ids: [UUID]) -> Bool { !ids.isEmpty && ids.allSatisfy { stock(for: $0).final != nil } }

    /// 最後の合計 − 持ち込んだ合計。0 なら数が合っている。全員そろうまで nil。
    func stockMismatch(_ ids: [UUID]) -> Int? {
        guard isStockComplete(ids) else { return nil }
        let finals = ids.reduce(0) { $0 + (stock(for: $1).final ?? 0) }
        let brought = ids.reduce(0) { $0 + broughtIn(for: $1) }
        return finals - brought
    }

    /// 表のチップ欄に入れる増減（全員そろったときだけ。そろうまでは空欄＝0扱い）。
    func chipTexts(_ ids: [UUID]) -> [String] {
        guard isStockComplete(ids) else { return ids.map { _ in "" } }
        return ids.map { id in
            let d = delta(for: id) ?? 0
            return d == 0 ? "" : "\(d)"
        }
    }

    // MARK: 途中参加

    func joinedRoundID(for id: UUID) -> UUID? { joinedAt[id.uuidString] }

    // MARK: JSON

    static func decode(_ json: String) -> SessionExtras {
        guard !json.isEmpty, let data = json.data(using: .utf8),
              let v = try? JSONDecoder().decode(SessionExtras.self, from: data) else { return SessionExtras() }
        return v
    }

    func encoded() -> String {
        guard self != SessionExtras(),
              let data = try? JSONEncoder().encode(self) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
