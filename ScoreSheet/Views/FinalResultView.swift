import SwiftUI
import SwiftData

struct FinalResultView: View {
    let session: TableSession
    @Binding var path: NavigationPath
    @Environment(\.modelContext) private var context

    @State private var vm: FinalResultViewModel
    @State private var shareItems: [Any] = []
    @State private var showShare = false
    @State private var showDayImage = false

    init(session: TableSession, path: Binding<NavigationPath>) {
        self.session = session
        self._path = path
        _vm = State(initialValue: FinalResultViewModel(session: session))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {

                // ランキング（総合ポイント順）
                VStack(alignment: .leading, spacing: Space.md) {
                    SectionLabel(text: "最終ランキング", systemImage: "flag.checkered")
                    VStack(spacing: Space.md) {
                        ForEach(vm.results) { r in
                            resultCard(r)
                        }
                    }
                }

                // 場代（入れたときだけ。総合計には入れない）
                if session.extras.tableFee > 0 { tableFeeCard }

                // 同じメンツの通算
                NavigationLink {
                    PlayerStatsListView(
                        initialFilter: StatsFilter(gameType: session.gameType,
                                                   memberIDs: session.participants.map(\.id)),
                        title: "このメンツの通算")
                } label: {
                    NoteCard(padding: Space.md) {
                        HStack(spacing: Space.md) {
                            Image(systemName: "person.3")
                                .font(.system(size: 16)).foregroundStyle(Theme.mutedBlue)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("このメンツの通算成績")
                                    .font(AppFont.body(15, weight: .semibold)).foregroundStyle(Theme.ink)
                                Text("同じ顔ぶれがそろったゲームをすべて合算します")
                                    .font(AppFont.body(12)).foregroundStyle(Theme.inkSecond)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.inkFaint)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(Space.lg)
        }
        .background(NotePageBackground())
        .navigationTitle("最終結果")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    StatsView(session: session)
                } label: {
                    Image(systemName: "chart.xyaxis.line")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { copyText() } label: { Label("結果をコピー", systemImage: "doc.on.doc") }
                    Button { shareText() } label: { Label("文字で共有", systemImage: "text.bubble") }
                    Button { exportCSV() } label: { Label("CSVで書き出す", systemImage: "tablecells") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: Space.md) {
                Button { startRematch() } label: {
                    Label("同じ設定で再戦", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(SecondaryButtonStyle())
                Button { showDayImage = true } label: {
                    Label("画像で共有", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .padding(Space.lg)
            .background(.ultraThinMaterial)
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: shareItems)
        }
        .sheet(isPresented: $showDayImage) {
            DayReportSheet(day: session.date, anchorID: session.id)
        }
    }

    private func resultCard(_ r: FinalResult) -> some View {
        NoteCard {
            VStack(spacing: Space.md) {
                HStack(spacing: Space.md) {
                    RankBadge(rank: r.rank, size: 34)
                    PlayerDot(colorHex: r.colorHex, size: 12)
                    Text(r.name).font(AppFont.body(18, weight: .semibold)).foregroundStyle(Theme.ink)
                    Spacer()
                    Text(r.grandTotal.signedPointString)
                        .font(AppFont.number(30, weight: .bold))
                        .foregroundStyle(Theme.pointColor(r.grandTotal))
                }
                HairlineRule()
                HStack {
                    let roundPt = ScoreCalculator.roundPoint(rawTotal: r.roundPointTotal,
                                                             per1000: session.pointCoefficientPer1000)
                    statCell("対局", roundPt.signedPointString, Theme.pointColor(roundPt))
                    divider
                    statCell("チップ", r.chipPointTotal.signedPointString, Theme.pointColor(r.chipPointTotal))
                    divider
                    statCell("トップ", "\(r.topCount)回", Theme.ink)
                    divider
                    statCell("平均順位", String(format: "%.2f", r.averageRank), Theme.ink)
                }
            }
        }
    }

    /// 場代の合計と、全員で割った1人ぶん。
    private var tableFeeCard: some View {
        let fee = session.extras.tableFee
        let shares = ScoreCalculator.tableFeeShares(for: session)
        return VStack(alignment: .leading, spacing: Space.md) {
            SectionLabel(text: "場代", systemImage: "square.split.2x2")
            NoteCard(padding: Space.lg) {
                VStack(alignment: .leading, spacing: Space.md) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("合計 \(fee)を\(session.participants.count)人で")
                            .font(AppFont.body(15, weight: .semibold)).foregroundStyle(Theme.ink)
                        Spacer()
                    }
                    HairlineRule()
                    ForEach(session.participants) { p in
                        HStack(spacing: Space.sm) {
                            PlayerDot(colorHex: p.colorHex, size: 10)
                            Text(p.name).font(AppFont.body(15)).foregroundStyle(Theme.ink)
                            Spacer()
                            Text("\(shares[p.id] ?? 0)")
                                .font(AppFont.number(17, weight: .semibold)).foregroundStyle(Theme.ink)
                        }
                    }
                }
            }
        }
    }

    private func statCell(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 3) {
            Text(title).font(AppFont.body(11)).foregroundStyle(Theme.inkFaint)
            Text(value).font(AppFont.number(15, weight: .semibold)).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity)
    }

    private var divider: some View {
        Rectangle().fill(Theme.rule).frame(width: Theme.hairline, height: 28)
    }

    // MARK: 操作

    private func copyText() {
        UIPasteboard.general.string = vm.shareText
    }

    private func shareText() {
        shareItems = [vm.shareText]
        showShare = true
    }

    private func exportCSV() {
        if let url = CSVExporter.writeTempFile(for: session) {
            shareItems = [url]
            showShare = true
        }
    }

    /// 同じメンバー・同じルールで新しいゲームを作成して開く。
    private func startRematch() {
        let next = TableSession(gameType: session.gameType,
                                participants: session.participants,
                                pointCoefficientPer1000: session.pointCoefficientPer1000,
                                chipPointCoefficient: session.chipPointCoefficient,
                                tags: session.tags,
                                memo: "",
                                inputMode: session.inputMode,
                                rule: session.rule)
        // チップの入れ方（持ち枚数なら最初の枚数も）は引き継ぎ、記録は引き継がない。
        let e = session.extras
        if e.chipMode == .stock {
            var ne = SessionExtras()
            ne.chipMode = .stock
            ne.chipStartDefault = e.chipStartDefault
            next.extras = ne
        }
        context.insert(next)
        try? context.save()
        path = NavigationPath()      // ホームまで戻してから新しいゲームを開く
        path.append(next)
    }
}

/// UIActivityViewController ラッパー（共有シート）。
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
