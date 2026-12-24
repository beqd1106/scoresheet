import Foundation
import Observation

/// 最終結果のソートと出力用テキストを提供。
@Observable
final class FinalResultViewModel {
    enum SortKey: String, CaseIterable, Identifiable {
        case grandTotal = "総合ポイント"
        case roundTotal = "対局ポイント"
        case topCount = "トップ回数"
        case averageRank = "平均順位"
        var id: String { rawValue }
    }

    let session: TableSession
    var sortKey: SortKey = .grandTotal

    init(session: TableSession) { self.session = session }

    var results: [FinalResult] {
        let base = ScoreCalculator.finalResults(for: session)   // 総合順で rank 付与済み
        switch sortKey {
        case .grandTotal:  return base
        case .roundTotal:  return base.sorted { $0.roundPointTotal > $1.roundPointTotal }
        case .topCount:    return base.sorted { $0.topCount > $1.topCount }
        case .averageRank: return base.sorted { $0.averageRank < $1.averageRank }
        }
    }

    func chipCount(for id: UUID) -> Int { session.chipCount(for: id) }

    /// コピー・共有用テキスト（プレーン）。
    var shareText: String {
        let df = DateFormatter()
        df.dateFormat = "yyyy/MM/dd"
        var lines: [String] = [
            "【\(session.displayTitle) 結果】\(df.string(from: session.date))　\(session.rounds.count)回戦"
        ]
        if session.inputMode == .rawScore {
            let rule = session.rule
            let uma = rule.normalizedUma(playerCount: session.gameType.playerCount)
            let umaText = uma.map { $0.signedPointString }.joined(separator: "/")
            lines.append("ルール：\(rule.startingPoints)持ち\(rule.returnPoints)返し・ウマ \(umaText)")
        }
        for r in ScoreCalculator.finalResults(for: session) {
            lines.append("\(r.rank)位 \(r.name)  総合\(r.grandTotal.signedPointString)（対局\(r.roundPointTotal.signedPointString) / チップ\(r.chipPointTotal.signedPointString)）")
        }
        if let split = ScoreCalculator.tableFee(for: session) {
            let ps = session.participants
            let fee = session.extras.tableFee
            if let c = split.collectorIndex, let adj = split.adjusted {
                lines.append("場代\(fee)：\(ps[c].name)さんがまとめて払う（場代こみ）")
                lines.append(ps.indices.map { "\(ps[$0].name) \(adj[$0].signedPointString)" }.joined(separator: "・"))
            } else {
                lines.append("場代\(fee)：" + ps.indices.map { "\(ps[$0].name) \(split.shares[$0])" }.joined(separator: "・"))
            }
            if let note = ScoreCalculator.tableFeeExtraNote(split, names: ps.map(\.name)) { lines.append(note) }
        }
        return lines.joined(separator: "\n")
    }
}
