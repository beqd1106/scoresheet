import SwiftUI
import SwiftData
import Photos

/// その日の成績を画像にして、LINE などで送る・写真に保存するシート。
struct DayReportSheet: View {
    let day: Date
    /// 結果画面から開いたときの卓。その卓と顔ぶれが重なる卓だけを最初に選ぶ。nil ならその日の卓をすべて選ぶ。
    let anchorID: UUID?

    @Environment(\.dismiss) private var dismiss
    @Query private var sessions: [TableSession]

    @AppStorage("dayReport.showChart") private var showChart = true
    @AppStorage("dayReport.showTable") private var showTable = true
    @State private var selected: Set<UUID> = []
    @State private var note = ""
    @State private var image: UIImage?
    @State private var shareItems: [Any] = []
    @State private var showShare = false
    @State private var saveMessage: String?
    @FocusState private var noteFocused: Bool

    init(day: Date, anchorID: UUID? = nil) {
        let start = Calendar.current.startOfDay(for: day)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
        self.day = start
        self.anchorID = anchorID
        _sessions = Query(filter: #Predicate<TableSession> { $0.date >= start && $0.date < end },
                          sort: \TableSession.date)
    }

    private var chosen: [TableSession] { sessions.filter { selected.contains($0.id) } }
    private var report: DayReport { DayReport(date: day, sessions: chosen) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    preview
                    options
                }
                .padding(Space.lg)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(NotePageBackground())
            .navigationTitle("成績を画像にする")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("閉じる") { dismiss() } }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完了") { noteFocused = false }
                }
            }
            .safeAreaInset(edge: .bottom) { actions }
            .sheet(isPresented: $showShare) { ShareSheet(items: shareItems) }
            .onAppear {
                if selected.isEmpty { selected = Self.defaultSelection(sessions, anchorID: anchorID) }
                rerender()
            }
            .onChange(of: selected) { _, _ in rerender() }
            .onChange(of: showChart) { _, _ in rerender() }
            .onChange(of: showTable) { _, _ in rerender() }
            .onChange(of: noteFocused) { _, focused in if !focused { rerender() } }
        }
    }

    // MARK: プレビュー

    private var preview: some View {
        Group {
            if chosen.isEmpty {
                NoteCard {
                    EmptyNote(title: "卓を選んでください",
                              message: "下の「入れる卓」から、画像にする卓を選びます。",
                              systemImage: "square.stack")
                }
            } else if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .stroke(Theme.rule, lineWidth: Theme.hairline))
                    .accessibilityLabel("共有する画像のプレビュー")
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
        }
    }

    // MARK: 設定

    private var options: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            VStack(alignment: .leading, spacing: Space.md) {
                SectionLabel(text: "画像に入れるもの", systemImage: "slider.horizontal.3")
                NoteCard(padding: Space.md) {
                    VStack(spacing: Space.sm) {
                        Toggle(isOn: $showChart) { optionLabel("ポイントの推移グラフ", "chart.xyaxis.line") }
                        HairlineRule()
                        Toggle(isOn: $showTable) { optionLabel("回戦ごとの表", "tablecells") }
                    }
                    .tint(Theme.accent)
                }
            }

            VStack(alignment: .leading, spacing: Space.md) {
                SectionLabel(text: "ひとこと（なくても大丈夫）", systemImage: "pencil")
                TextField("例：次回リベンジ", text: $note, axis: .vertical)
                    .lineLimit(1...3)
                    .font(AppFont.body(15))
                    .focused($noteFocused)
                    .submitLabel(.done)
                    .padding(Space.md)
                    .background(RoundedRectangle(cornerRadius: Radius.control).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: Radius.control).stroke(Theme.rule, lineWidth: Theme.hairline))
                    .onChange(of: note) { _, v in
                        if v.count > 40 { note = String(v.prefix(40)) }
                    }
            }

            if sessions.count > 1 {
                VStack(alignment: .leading, spacing: Space.md) {
                    SectionLabel(text: "入れる卓（この日 \(sessions.count) 卓）", systemImage: "square.stack")
                    NoteCard(padding: Space.sm) {
                        VStack(spacing: 0) {
                            ForEach(Array(sessions.enumerated()), id: \.element.id) { i, s in
                                if i > 0 { HairlineRule() }
                                sessionRow(s)
                            }
                        }
                    }
                    Text("同じ人は、選んだ卓をまたいで合計します。")
                        .font(AppFont.body(12))
                        .foregroundStyle(Theme.inkFaint)
                }
            }
        }
    }

    private func optionLabel(_ text: String, _ icon: String) -> some View {
        HStack(spacing: Space.sm) {
            Image(systemName: icon).font(.system(size: 14)).foregroundStyle(Theme.mutedBlue).frame(width: 22)
            Text(text).font(AppFont.body(15)).foregroundStyle(Theme.ink)
        }
    }

    private func sessionRow(_ s: TableSession) -> some View {
        let on = selected.contains(s.id)
        return Button {
            if on { selected.remove(s.id) } else { selected.insert(s.id) }
        } label: {
            HStack(spacing: Space.md) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(on ? Theme.accent : Theme.inkFaint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.participants.map(\.name).joined(separator: "・"))
                        .font(AppFont.body(14, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text("\(timeText(s.date))〜 · \(s.displayTitle) · \(ScoreCalculator.countedRounds(s).count)回戦")
                        .font(AppFont.body(12))
                        .foregroundStyle(Theme.inkSecond)
                }
                Spacer()
            }
            .padding(.vertical, Space.sm)
            .padding(.horizontal, Space.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: 送る・保存

    private var actions: some View {
        VStack(spacing: Space.sm) {
            if let saveMessage {
                Text(saveMessage)
                    .font(AppFont.body(13, weight: .semibold))
                    .foregroundStyle(Theme.inkSecond)
                    .transition(.opacity)
            }
            HStack(spacing: Space.md) {
                Button { save() } label: {
                    Label("写真に保存", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(SecondaryButtonStyle())
                Button { share() } label: {
                    Label("LINE などで送る", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .disabled(image == nil || chosen.isEmpty)
            .opacity(image == nil || chosen.isEmpty ? 0.5 : 1)
        }
        .padding(Space.lg)
        .background(.ultraThinMaterial)
    }

    private func rerender() {
        guard !chosen.isEmpty else { image = nil; return }
        image = DayReportRenderer.render(report, showChart: showChart, showTable: showTable, note: note)
    }

    private func share() {
        noteFocused = false
        rerender()
        guard let image else { return }
        // 画像そのものを渡す（LINE の共有先にいちばん確実に出る）。
        shareItems = [image]
        showShare = true
    }

    private func save() {
        noteFocused = false
        rerender()
        guard let image else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in flash("写真への保存が許可されていません（設定アプリで変えられます）") }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { ok, _ in
                Task { @MainActor in
                    flash(ok ? "写真に保存しました" : "保存できませんでした")
                    if ok { UINotificationFeedbackGenerator().notificationOccurred(.success) }
                }
            }
        }
    }

    @MainActor
    private func flash(_ text: String) {
        withAnimation(.easeOut(duration: 0.2)) { saveMessage = text }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(.easeOut(duration: 0.2)) { if saveMessage == text { saveMessage = nil } }
        }
    }

    private func timeText(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "H:mm"; return f.string(from: d)
    }

    /// 最初に選ぶ卓。結果画面からなら、その卓と1人でも同じ人がいる卓（別グループの卓は混ぜない）。
    static func defaultSelection(_ sessions: [TableSession], anchorID: UUID?) -> Set<UUID> {
        let all = Set(sessions.map(\.id))
        guard let anchorID, let anchor = sessions.first(where: { $0.id == anchorID }) else { return all }
        let members = Set(anchor.participants.map(\.id))
        return Set(sessions.filter { s in s.id == anchorID || s.participants.contains { members.contains($0.id) } }.map(\.id))
    }
}
