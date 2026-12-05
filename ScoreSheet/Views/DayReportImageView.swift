import SwiftUI
import Charts

/// その日の成績を1枚にまとめた画像の中身。ImageRenderer で PNG にする。
/// 端末がダークモードでも、LINE で見やすいよう白地で描く（呼ぶ側で .light を渡す）。
struct DayReportImageView: View {
    let report: DayReport
    var showChart = true
    var showTable = true
    var note = ""

    static let width: CGFloat = 360   // ×3 で 1080px

    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            header
            if let best { bestLine(best) }
            standingsCard
            if showChart, report.roundCount > 0 { chartCard }
            if showTable {
                ForEach(report.tables) { tableCard($0) }
            }
            footer
        }
        .padding(Space.lg + 4)
        .frame(width: Self.width, alignment: .leading)
        .background(NotePageBackground(spacing: 20))
    }

    // MARK: 見出し

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(yearText)
                .font(AppFont.number(12, weight: .medium))
                .foregroundStyle(Theme.inkFaint)
            Text(DayReport.dayTitle(report.date))
                .font(AppFont.heading(28))
                .foregroundStyle(Theme.ink)
            Text(report.summaryLine)
                .font(AppFont.label(13))
                .foregroundStyle(Theme.mutedBlue)
            let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                Text(trimmed)
                    .font(AppFont.body(14, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .padding(.top, Space.xs)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var yearText: String {
        let f = DateFormatter(); f.dateFormat = "yyyy"; return f.string(from: report.date)
    }

    // MARK: この日のベスト（いちばん勝った回戦）

    private struct Best { let name: String; let point: Int; let label: String }

    private var best: Best? {
        var found: Best?
        var x = 0
        for table in report.tables {
            for row in table.rows {
                x += 1
                for (i, cell) in row.enumerated() {
                    if case let .score(point, _) = cell, point > (found?.point ?? 0) {
                        found = Best(name: table.players[i].name, point: point, label: "\(x)回戦")
                    }
                }
            }
        }
        return found
    }

    private func bestLine(_ b: Best) -> some View {
        HStack(spacing: Space.sm) {
            Image(systemName: "star.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.accentYellow)
            Text("この日のベスト")
                .font(AppFont.label(12))
                .foregroundStyle(Theme.inkSecond)
            Text("\(b.label)  \(b.name)")
                .font(AppFont.body(13, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text(b.point.signedPointString)
                .font(AppFont.number(14, weight: .bold))
                .foregroundStyle(Theme.positive)
        }
        .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
        .background(Capsule().fill(Theme.accentYellow.opacity(0.12)))
    }

    // MARK: 順位

    private var hasChips: Bool { report.standings.contains { $0.chipPoint != 0 } }
    private var mixedKinds: Bool { Set(report.sessions.map(\.gameTypeRaw)).count > 1 }

    private var standingsCard: some View {
        NoteCard(padding: Space.md) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(report.standings.enumerated()), id: \.element.id) { i, s in
                    if i > 0 { HairlineRule().padding(.vertical, Space.sm) }
                    standingRow(s)
                }
                if mixedKinds {
                    Text("種類のちがう卓も合算しています")
                        .font(AppFont.body(10))
                        .foregroundStyle(Theme.inkFaint)
                        .padding(.top, Space.sm)
                }
            }
        }
    }

    private func standingRow(_ s: DayReport.Standing) -> some View {
        let top = s.rank == 1
        return HStack(alignment: .center, spacing: Space.md) {
            RankBadge(rank: s.rank, size: top ? 32 : 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Space.xs) {
                    PlayerDot(colorHex: s.colorHex, size: 8)
                    Text(s.name)
                        .font(AppFont.body(top ? 17 : 15, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }
                Text(detail(s))
                    .font(AppFont.body(10.5))
                    .foregroundStyle(Theme.inkSecond)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: Space.sm)
            Text(s.total.signedPointString)
                .font(AppFont.number(top ? 28 : 22, weight: .bold))
                .foregroundStyle(Theme.pointColor(s.total))
        }
    }

    private func detail(_ s: DayReport.Standing) -> String {
        var parts = ["\(s.games)回"]
        if s.games > 0 {
            parts.append("トップ\(s.topCount)")
            parts.append("平均" + String(format: "%.2f", s.averageRank) + "位")
        }
        if hasChips {
            parts.append("チップ\(s.chipPoint.signedPointString)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: グラフ

    private var colorMap: [UUID: Color] {
        Dictionary(uniqueKeysWithValues: report.players.map { ($0.id, Color(hex: $0.colorHex)) })
    }
    private var lastX: Int { report.series.map(\.x).max() ?? 0 }

    private var chartCard: some View {
        NoteCard(padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                Text(report.tables.count > 1 ? "ポイントの推移（卓を順につないでいます）" : "ポイントの推移")
                    .font(AppFont.label(12))
                    .foregroundStyle(Theme.inkSecond)
                chart
                    .frame(height: 190)
            }
        }
    }

    private var chart: some View {
        let colors = colorMap
        let ends = report.series.filter { $0.x == lastX }
        return Chart {
            RuleMark(y: .value("0", 0))
                .foregroundStyle(Theme.inkFaint.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1))
            ForEach(report.sessionBoundaries, id: \.self) { b in
                RuleMark(x: .value("卓", b))
                    .foregroundStyle(Theme.inkFaint.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            ForEach(report.series) { p in
                LineMark(x: .value("回戦", p.x), y: .value("累計", p.cumulative),
                         series: .value("人", p.playerID.uuidString))
                    .foregroundStyle(colors[p.playerID] ?? Theme.ink)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            // 線の端に名前（色だけに頼らない）
            ForEach(ends) { p in
                PointMark(x: .value("回戦", p.x), y: .value("累計", p.cumulative))
                    .foregroundStyle(colors[p.playerID] ?? Theme.ink)
                    .symbolSize(28)
                    .annotation(position: .trailing, alignment: .leading, spacing: 4) {
                        Text(p.name)
                            .font(AppFont.body(10, weight: .semibold))
                            .foregroundStyle(colors[p.playerID] ?? Theme.ink)
                            .lineLimit(1)
                            .fixedSize()
                    }
            }
        }
        .chartXScale(domain: 0...max(lastX, 1))
        .chartXAxis {
            AxisMarks(values: xTicks) { value in
                AxisGridLine().foregroundStyle(Theme.rule)
                AxisValueLabel {
                    if let n = value.as(Int.self) {
                        Text(n == 0 ? "開始" : "\(n)")
                            .font(AppFont.number(9))
                            .foregroundStyle(Theme.inkSecond)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine().foregroundStyle(Theme.rule)
                AxisValueLabel().font(AppFont.number(9)).foregroundStyle(Theme.inkSecond)
            }
        }
        .padding(.trailing, 44)   // 端の名前ぶん
    }

    private var xTicks: [Int] {
        let n = max(lastX, 1)
        let step = n <= 12 ? 1 : (n <= 24 ? 2 : 4)
        return Array(stride(from: 0, through: n, by: step))
    }

    // MARK: 回戦ごとの表

    private let numberColumn: CGFloat = 26

    private func tableCard(_ t: DayReport.Table) -> some View {
        NoteCard(padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack {
                    Text(t.title).font(AppFont.label(12)).foregroundStyle(Theme.mutedBlue)
                    Spacer()
                    Text(timeText(t.startedAt) + "〜").font(AppFont.number(11)).foregroundStyle(Theme.inkFaint)
                }
                // 名前の行
                HStack(spacing: 0) {
                    Color.clear.frame(width: numberColumn, height: 1)
                    ForEach(t.players) { p in
                        HStack(spacing: 3) {
                            PlayerDot(colorHex: p.colorHex, size: 6)
                            Text(p.name)
                                .font(AppFont.body(11, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                HairlineRule()
                ForEach(Array(t.rows.enumerated()), id: \.offset) { i, row in
                    HStack(spacing: 0) {
                        Text("\(i + 1)")
                            .font(AppFont.number(11))
                            .foregroundStyle(Theme.inkFaint)
                            .frame(width: numberColumn, alignment: .leading)
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            cellView(cell).frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 22)
                }
                HairlineRule()
                totalRow("計", t.rawTotals, bold: t.grandTotals == nil && t.chipPoints == nil)
                if let chips = t.chipPoints { totalRow("チ", chips, bold: false) }
                if let grands = t.grandTotals { totalRow("総", grands, bold: true) }
            }
        }
    }

    @ViewBuilder
    private func cellView(_ cell: DayReport.Cell) -> some View {
        switch cell {
        case let .score(point, rank):
            HStack(spacing: 3) {
                Text("\(rank)")
                    .font(AppFont.number(8.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 13, height: 13)
                    .background(RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(Theme.rankColor(rank)))
                Text(point.signedPointString)
                    .font(AppFont.number(13, weight: .semibold))
                    .foregroundStyle(Theme.pointColor(point))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        case .sitOut:
            Text("抜け").font(AppFont.body(10)).foregroundStyle(Theme.inkFaint)
        case .notJoined:
            Text("—").font(AppFont.body(11)).foregroundStyle(Theme.inkFaint)
        }
    }

    private func totalRow(_ label: String, _ values: [Int], bold: Bool) -> some View {
        HStack(spacing: 0) {
            Text(label)
                .font(AppFont.label(10))
                .foregroundStyle(Theme.inkSecond)
                .frame(width: numberColumn, alignment: .leading)
            ForEach(Array(values.enumerated()), id: \.offset) { _, v in
                Text(v.signedPointString)
                    .font(AppFont.number(bold ? 15 : 12, weight: bold ? .bold : .semibold))
                    .foregroundStyle(Theme.pointColor(v))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: bold ? 24 : 20)
    }

    private func timeText(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "H:mm"; return f.string(from: d)
    }

    // MARK: 下

    private var footer: some View {
        HStack(spacing: Space.xs) {
            Spacer()
            Image(systemName: "square.grid.3x3")
                .font(.system(size: 9, weight: .semibold))
            Text("スコアシート")
                .font(AppFont.label(10))
        }
        .foregroundStyle(Theme.inkFaint)
    }
}

// MARK: - 画像にする

enum DayReportRenderer {
    /// 画像を作る。端末の見た目設定にかかわらず白地で描く。
    @MainActor
    static func render(_ report: DayReport, showChart: Bool, showTable: Bool, note: String) -> UIImage? {
        let content = DayReportImageView(report: report, showChart: showChart, showTable: showTable, note: note)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 3
        renderer.proposedSize = ProposedViewSize(width: DayReportImageView.width, height: nil)
        renderer.isOpaque = true
        return renderer.uiImage
    }
}
