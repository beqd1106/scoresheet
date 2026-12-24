import SwiftUI
import SwiftData

/// 表形式スコア入力画面。
/// 行＝回戦、列＝プレイヤー。
/// ・ポイント入力モード：計算済みのポイントを直接入力（合計 0 が目安）
/// ・素点入力モード：終局時の持ち点を入力し、ウマ・オカ・罰符込みのポイントを自動計算
/// 合計・チップ・総合計は常に画面下部に固定表示。入力は自動保存される。
struct TableScoreView: View {
    @Bindable var session: TableSession
    @Binding var path: NavigationPath
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var live: LiveShareCenter

    /// rows[roundIndex][playerIndex] = 入力テキスト（ポイント or 素点）。
    @State private var rows: [[String]] = []
    /// yakitori[roundIndex][playerIndex] = ヤキトリ該当フラグ。
    @State private var yakitori: [[Bool]] = []
    /// busters[roundIndex][playerIndex] = その人を飛ばした人（トビ罰符の受取先）。
    @State private var busters: [[UUID?]] = []
    @State private var chipText: [String] = []
    /// sitOut[roundIndex] = 回し打ちでその回戦に抜ける人（回し打ちでなければ nil）。
    @State private var sitOut: [UUID?] = []
    /// 同点の着順（回戦ごと・前の人ほど上）。空なら席順。
    @State private var tieOrder: [[UUID]] = []
    /// 同点の着順を決めるシートを開いている回戦。
    @State private var tieSheet: TieSheetTarget?
    /// チップの持ち枚数シート・途中参加シート。
    @State private var showChipStock = false
    @State private var showTableFee = false
    @State private var showJoin = false
    /// 途中から入った人 → はじめて入った回戦の番号（それより前は「参加前」）。
    @State private var joinIndex: [UUID: Int] = [:]
    /// チップの入れ方（持ち枚数なら true）。表示のたびに JSON を読まないよう覚えておく。
    @State private var chipStockMode = false
    @State private var loaded = false
    @State private var showSettings = false
    @State private var showRules = false
    @State private var showLive = false
    @State private var ruleCache: GameRule?

    // 自動保存
    @State private var lastSavedAt: Date?
    @State private var saveFailed = false

    /// 現在入力しているマス（アプリ内テンキーの対象）。
    @State private var focus: FocusTarget?

    private struct TieSheetTarget: Identifiable { let id: Int }

    /// 「誰が飛ばした？」を聞いている回戦とプレイヤー。
    private struct BusterAskTarget: Identifiable {
        let round: Int
        let player: Int
        var id: String { "\(round)-\(player)" }
    }
    @State private var busterAsk: BusterAskTarget?
    /// 一度聞いたトビ（「あとで」を選んだものを何度も聞かないため）。回戦ID＋プレイヤーIDで覚える。
    @State private var askedBusters: Set<String> = []

    /// 入力欄の位置。
    private enum FocusTarget: Hashable {
        case cell(Int, Int)
        case chip(Int)
    }

    private var participants: [Participant] { session.participants }
    private var n: Int { participants.count }
    private var isRaw: Bool { session.inputMode == .rawScore }
    private var isRotation: Bool { session.isRotation }
    /// ルールは JSON から復元するため、描画のたびに解析しないようキャッシュする。
    private var rule: GameRule { ruleCache ?? session.rule }

    private let labelW: CGFloat = 56
    private let hPad: CGFloat = Space.md
    private var rowH: CGFloat { isRaw ? 58 : 44 }

    var body: some View {
        GeometryReader { geo in
            let usable = geo.size.width - hPad * 2
            let colW = max(52, (usable - labelW) / CGFloat(max(n, 1)))

            ScrollView {
                // プレイヤー名ヘッダーは pinnedViews で常に上部固定。
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    gameHeader
                        .padding(.bottom, Space.lg)
                    Section {
                        tableBody(colW: colW)
                        Text(hintText)
                            .font(AppFont.body(12))
                            .foregroundStyle(Theme.inkFaint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, Space.lg)
                        roundExtras
                            .padding(.top, Space.lg)
                    } header: {
                        tableHeader(colW: colW)
                    }
                }
                .padding(.horizontal, hPad)
                .padding(.top, Space.md)
                .padding(.bottom, Space.sm)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    totalsFooter(colW: colW)
                    if focus != nil { keypad }
                }
            }
        }
        .background(NotePageBackground())
        .navigationTitle(session.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showLive = true } label: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .symbolEffect(.variableColor.iterative, isActive: isSharing)
                }
                .accessibilityLabel(isSharing ? "共有中" : "みんなに共有")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { FinalResultView(session: session, path: $path) } label: {
                    Image(systemName: "flag.checkered")
                }
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: syncExtras) { GameSettingsSheet(session: session) }
        .sheet(isPresented: $showRules) { RuleSettingsSheet(session: session) }
        .sheet(isPresented: $showLive) { LiveHostSheet(session: session) }
        // 入力が保存されるたびに、共有中なら見ている人へ最新の内容を送る。
        .onChange(of: session.updatedAt) { _, _ in live.publish(session) }
        .onAppear {
            loadIfNeeded()
            // 入力途中でアプリを閉じても、次の起動でこのゲームに戻れるようにする。
            UserDefaults.standard.set(session.id.uuidString, forKey: AppSettingsKey.resumeSessionID)
        }
        .onChange(of: session.ruleJSON) { _, _ in ruleCache = session.rule }
        .onChange(of: session.inputModeRaw) { _, _ in reloadFromSession() }
        .modifier(AutoSaveTriggers(input: currentInput, loaded: loaded, scenePhase: scenePhase,
                                    onChange: scheduleSave, onLeave: saveNow))
    }

    /// 入力が変わるたびの保存と、背面移行・画面離脱時の保存。
    /// body の修飾子が長いと型チェックが終わらなくなるため、ここへまとめている。
    private struct AutoSaveTriggers: ViewModifier {
        let input: ScoreTableInput
        let loaded: Bool
        let scenePhase: ScenePhase
        let onChange: () -> Void
        let onLeave: () -> Void

        func body(content: Content) -> some View {
            content
                .onChange(of: input) { _, _ in if loaded { onChange() } }
                // アプリが背面に回る・画面を離れるタイミングでは待たずに保存する。
                .onChange(of: scenePhase) { _, phase in if phase != .active { onLeave() } }
                .onDisappear { onLeave() }
        }
    }

    // MARK: ゲームヘッダー（モード・ルール・係数・タグ）

    private var gameHeader: some View {
        VStack(spacing: Space.sm) {
            NoteCard(padding: Space.md) {
                VStack(alignment: .leading, spacing: Space.sm) {
                    HStack(spacing: Space.sm) {
                        modePill
                        if isSharing { sharingPill }
                        Spacer()
                        saveIndicator
                    }
                    if isRaw {
                        Button { showRules = true } label: {
                            HStack(spacing: Space.sm) {
                                rulePill
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.inkFaint)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    Button { showSettings = true } label: {
                        HStack(spacing: Space.md) {
                            coeffPill("1000点", Int(session.pointCoefficientPer1000))
                            coeffPill("チップ1枚", Int(session.chipPointCoefficient))
                            Spacer()
                            Image(systemName: "gearshape").font(.system(size: 14)).foregroundStyle(Theme.inkFaint)
                        }
                    }
                    .buttonStyle(.plain)
                    if !session.tags.isEmpty {
                        FlowLayout(spacing: Space.xs) {
                            ForEach(session.tags, id: \.self) { TagChip(text: $0) }
                        }
                    }
                    headerActions
                }
            }
        }
    }

    /// ゲーム中によく使う操作（みんなに共有・人を足して4人回し）。
    private var headerActions: some View {
        HStack(spacing: Space.sm) {
            if !isSharing {
                actionPill("みんなに共有", systemImage: "dot.radiowaves.left.and.right") { showLive = true }
            }
            if canJoinRotation {
                actionPill("人を足して4人回し", systemImage: "person.badge.plus") { focus = nil; showJoin = true }
            }
            Spacer(minLength: 0)
        }
        .sheet(isPresented: $showJoin) {
            JoinPlayerSheet(current: participants) { p, out in join(p, sitOutID: out) }
        }
        .sheet(isPresented: $showChipStock) {
            ChipStockSheet(participants: participants, extras: session.extras) { e in saveChipStock(e) }
        }
        .sheet(isPresented: $showTableFee) {
            TableFeeSheet(participants: participants,
                          grandTotals: (0..<n).map { grandTotal($0) },
                          extras: session.extras) { saveTableFee($0) }
        }
    }

    private func actionPill(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 12, weight: .semibold))
                Text(title).font(AppFont.body(13, weight: .semibold))
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, Space.md).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).fill(Theme.accent.opacity(0.10)))
        }
        .buttonStyle(.plain)
    }

    /// 三麻を3人で打っているときだけ、途中から人を足して4人回しにできる。
    private var canJoinRotation: Bool {
        guard let rotate = session.gameType.rotationPlayerCount else { return false }
        return n == session.seatCount && rotate > n
    }

    private var modePill: some View {
        HStack(spacing: 5) {
            Image(systemName: isRaw ? "function" : "square.and.pencil")
                .font(.system(size: 11, weight: .semibold))
            Text(session.inputMode.displayName)
                .font(AppFont.body(12, weight: .semibold))
        }
        .foregroundStyle(Theme.accent)
        .padding(.horizontal, Space.sm).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: Radius.pill).fill(Theme.accent.opacity(0.10)))
    }

    private var isSharing: Bool { live.hostingSessionID == session.id }

    /// 共有中のしるし。タップで共有の画面を開く。
    private var sharingPill: some View {
        Button { showLive = true } label: {
            HStack(spacing: 5) {
                LiveDot(color: Theme.accent, pulsing: true)
                Text(live.viewerCount == 0 ? "共有中" : "共有中・\(live.viewerCount)人")
                    .font(AppFont.body(12, weight: .semibold))
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, Space.sm).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: Radius.pill).stroke(Theme.accent.opacity(0.35), lineWidth: Theme.hairline))
        }
        .buttonStyle(.plain)
    }

    /// 自動保存の状態表示。保存できていれば時刻、失敗していれば赤で警告。
    @ViewBuilder
    private var saveIndicator: some View {
        if saveFailed {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                Text("保存できませんでした").font(AppFont.body(11, weight: .semibold))
            }
            .foregroundStyle(Theme.accentRed)
        } else if let lastSavedAt {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle").font(.system(size: 10))
                Text("自動保存 \(lastSavedAt, format: .dateTime.hour().minute())")
                    .font(AppFont.body(11))
            }
            .foregroundStyle(Theme.inkFaint)
        }
    }

    private var rulePill: some View {
        let uma = rule.normalizedUma(playerCount: session.seatCount)
        let umaText = uma.map { $0.signedPointString }.joined(separator: "/")
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(rule.startingPoints / 1000)000持ち \(rule.returnPoints / 1000)000返し")
                .font(AppFont.body(12, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("ウマ \(umaText)\(penaltySummary)")
                .font(AppFont.body(11))
                .foregroundStyle(Theme.inkSecond)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private var penaltySummary: String {
        var parts: [String] = []
        if rule.tobiEnabled { parts.append("トビ\(rule.tobiPenalty)") }
        if rule.yakitoriEnabled { parts.append("ヤキトリ\(rule.yakitoriPenalty)") }
        if rule.kubiEnabled { parts.append("クビ\(rule.kubiPenalty)") }
        return parts.isEmpty ? "" : "・" + parts.joined(separator: "・")
    }

    private func coeffPill(_ title: String, _ pt: Int) -> some View {
        HStack(spacing: 4) {
            Text(title).font(AppFont.body(11)).foregroundStyle(Theme.inkSecond)
            Text("\(pt)pt").font(AppFont.number(13, weight: .bold)).foregroundStyle(Theme.accent)
        }
        .padding(.horizontal, Space.sm).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: Radius.small).fill(Theme.sunken))
    }

    private var hintText: String {
        let rotation = (isRotation ? "「抜け」のマスをタップすると、その回戦に抜ける人を変えられます。" : "")
            + "同点のときは上家が上の着順。変えるときは回戦名をタップします。"
        guard isRaw else {
            return "マスをタップして、下のキーで入力します。各回、全員の合計が 0 になるように入力してください（1人だけ空欄なら杖のキーで自動補完）。" + rotation
        }
        return "マスをタップして、下のキーで終局時の持ち点を入力します。"
            + "全員の合計が \(session.expectedTotalScore) 点になるのが目安です（1人だけ空欄なら杖のキーで自動補完）。" + rotation
    }

    // MARK: アプリ内テンキー
    // システムのキーボードは使わず、この画面専用のキーを出す。
    // 麻雀の点数は桁が多いので 00 / 000 と、隣のマスへ移る「次へ」を用意する。

    private var keypad: some View {
        VStack(spacing: 0) {
            HairlineRule()
            HStack(spacing: Space.sm) {
                Text(focusTitle)
                    .font(AppFont.body(13, weight: .semibold))
                    .foregroundStyle(Theme.inkSecond)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                if let t = yakitoriTarget { yakitoriKey(t.0, t.1) }
                Button { focus = nil } label: {
                    HStack(spacing: 4) {
                        Text("閉じる").font(AppFont.body(14, weight: .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.sm)

            HStack(spacing: Space.xs) {
                // 数字（3列）
                VStack(spacing: Space.xs) {
                    ForEach(digitRows, id: \.self) { row in
                        HStack(spacing: Space.xs) {
                            ForEach(row, id: \.self) { key in
                                keyButton(label: key, tint: Theme.ink) { append(key) }
                            }
                        }
                    }
                }
                // 補助（1列）
                VStack(spacing: Space.xs) {
                    keyButton(systemImage: "delete.left", tint: Theme.inkSecond) { backspace() }
                    keyButton(systemImage: "plus.forwardslash.minus", tint: Theme.inkSecond) { toggleSign() }
                    keyButton(systemImage: "wand.and.stars", tint: Theme.accent) { autoBalanceFocused() }
                    keyButton(label: "次へ", tint: .white, background: Theme.accent) { moveNext() }
                }
                .frame(width: 78)
            }
            .padding(.horizontal, Space.sm)
            .padding(.top, Space.xs)
            .padding(.bottom, Space.sm)
        }
        .background(Theme.sunken)
    }

    private var digitRows: [[String]] {
        [["7", "8", "9"], ["4", "5", "6"], ["1", "2", "3"], ["0", "00", "000"]]
    }

    /// いま入力しているマスの見出し（例：2回戦　たろう　持ち点）。
    private var focusTitle: String {
        switch focus {
        case .cell(let r, let c)?:
            let name = c < n ? participants[c].name : ""
            return "\(r + 1)回戦　\(name)　" + (isRaw ? "持ち点" : "ポイント")
        case .chip(let c)?:
            let name = c < n ? participants[c].name : ""
            return "チップ　\(name)"
        case nil:
            return ""
        }
    }

    private func keyButton(label: String,
                           tint: Color,
                           background: Color = Theme.card,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(AppFont.number(label.count > 2 ? 17 : 20, weight: .semibold))
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(background))
                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .stroke(Theme.rule, lineWidth: Theme.hairline))
        }
        .buttonStyle(.plain)
    }

    private func keyButton(systemImage: String,
                           tint: Color,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .stroke(Theme.rule, lineWidth: Theme.hairline))
        }
        .buttonStyle(.plain)
    }

    // MARK: テンキーの操作

    /// 入力できる桁数。素点は 6 桁（-12300 など）、ポイントは 5 桁まで。
    private var maxDigits: Int { isRaw ? 6 : 5 }

    private func currentText() -> String {
        switch focus {
        case .cell(let r, let c)?:
            return r < rows.count && c < rows[r].count ? rows[r][c] : ""
        case .chip(let c)?:
            return c < chipText.count ? chipText[c] : ""
        case nil:
            return ""
        }
    }

    private func setCurrentText(_ text: String) {
        switch focus {
        case .cell(let r, let c)?:
            guard r < rows.count, c < rows[r].count else { return }
            rows[r][c] = text
        case .chip(let c)?:
            guard c < chipText.count else { return }
            chipText[c] = text
        case nil:
            break
        }
    }

    private func append(_ key: String) {
        let text = currentText()
        // 「0」だけの状態で数字を押したら置き換える（0 の連なりを防ぐ）。
        let base = text.filter { $0.isNumber } == "0" ? text.replacingOccurrences(of: "0", with: "") : text
        guard base.filter({ $0.isNumber }).count + key.count <= maxDigits else { return }
        setCurrentText(filter(base + key))
    }

    private func backspace() {
        let text = currentText()
        guard !text.isEmpty else { return }
        setCurrentText(String(text.dropLast()))
    }

    private func toggleSign() {
        let text = currentText()
        setCurrentText(text.hasPrefix("-") ? String(text.dropFirst()) : "-" + text)
    }

    private func autoBalanceFocused() {
        switch focus {
        case .cell(let r, _)?: autoBalance(r)
        case .chip?:           autoBalanceChips()
        case nil:              break
        }
    }

    /// 次のマスへ。行の右端まで行ったら次の回戦へ、最後はチップ行へ移る。
    private func moveNext() {
        switch focus {
        case .cell(let r, let c)?:
            // 同じ回戦の右側 → 次の回戦の左から、の順に抜け番のマスを飛ばして探す。
            if let next = activeColumns(r).first(where: { $0 > c }) {
                focus = .cell(r, next)
            } else if r + 1 < rows.count, let first = activeColumns(r + 1).first {
                focus = .cell(r + 1, first)
            } else {
                // 持ち枚数方式のチップはシートで入れるので、テンキーはここで閉じる。
                focus = chipStockMode ? nil : .chip(0)
            }
        case .chip(let c)?:
            focus = c + 1 < n ? .chip(c + 1) : nil
        case nil:
            break
        }
    }

    // MARK: スコア表（ヘッダー＋回戦行＋追加）

    /// スクロールしても上部に固定されるプレイヤー名ヘッダー。
    private func tableHeader(colW: CGFloat) -> some View {
        HStack(spacing: 0) {
            gridCell(width: labelW, height: 44, showRight: true) { Color.clear }
            ForEach(Array(participants.enumerated()), id: \.element.id) { idx, p in
                gridCell(width: colW, height: 44, showRight: idx < n - 1) {
                    VStack(spacing: 2) {
                        PlayerDot(colorHex: p.colorHex, size: 7)
                        Text(p.name)
                            .font(AppFont.body(12, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
        }
        .background(Theme.sunken)   // 不透明。スクロール時に下の行が透けない。
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: Radius.small, topTrailingRadius: Radius.small))
        .overlay(
            UnevenRoundedRectangle(topLeadingRadius: Radius.small, topTrailingRadius: Radius.small)
                .stroke(Theme.rule, lineWidth: Theme.hairline)
        )
    }

    /// 回戦行＋追加ボタン。名前ヘッダーの下に続く本体。
    private func tableBody(colW: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { r in
                roundRow(r, colW: colW)
                gridLine()
            }

            Button { addRound() } label: {
                HStack(spacing: Space.sm) {
                    Image(systemName: "plus.circle")
                    Text("回戦を追加")
                }
                .font(AppFont.body(14, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
            }
        }
        .background(Theme.card)
        .sheet(item: $tieSheet) { t in tieSheetView(t.id) }
        .sheet(item: $busterAsk) { t in busterAskSheet(t) }
        // 回戦の入力を終えて別の行へ移ったら、トビがあれば「誰が飛ばした？」を聞く。
        .onChange(of: focus) { old, new in
            guard case .cell(let r, _)? = old else { return }
            if case .cell(let nr, _)? = new, nr == r { return }
            askBusterIfNeeded(r)
        }
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: Radius.small, bottomTrailingRadius: Radius.small))
        .overlay(
            UnevenRoundedRectangle(bottomLeadingRadius: Radius.small, bottomTrailingRadius: Radius.small)
                .stroke(Theme.rule, lineWidth: Theme.hairline)
        )
    }

    private func roundRow(_ r: Int, colW: CGFloat) -> some View {
        let warn = rowWarnColor(r)   // nil＝OK、黄＝入力途中、赤＝全入力済みで不一致
        let settlements = settlements(for: r)
        return HStack(spacing: 0) {
            gridCell(width: labelW, height: rowH, showRight: true) {
                roundLabel(r, warn: warn)
            }
            ForEach(Array(participants.enumerated()), id: \.element.id) { idx, p in
                gridCell(width: colW, height: rowH, showRight: idx < n - 1) {
                    playerCell(r, idx, settlement: settlements?.first { $0.participantID == p.id })
                }
            }
        }
        .background((warn ?? .clear).opacity(warn == nil ? 0 : 0.10))
    }

    /// 1マス分。回し打ちの抜け番なら「抜け」を出す。
    @ViewBuilder
    private func playerCell(_ r: Int, _ c: Int, settlement: RoundSettlement?) -> some View {
        if isPreJoin(r, c) {
            Text("参加前")
                .font(AppFont.body(11, weight: .semibold))
                .foregroundStyle(Theme.inkFaint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.sunken.opacity(0.6))
                .accessibilityLabel("\(r + 1)回戦は\(participants[c].name)の参加前")
        } else if isSitOut(r, c) {
            sitOutCell(r)
        } else {
            cellContent(r, c, settlement: settlement)
        }
    }

    /// 回戦ラベル。タップで削除・ヤキトリ指定のメニュー。
    private func roundLabel(_ r: Int, warn: Color?) -> some View {
        Menu {
            if isRotation && !roundHasPreJoin(r) { sitOutMenuItems(r) }
            if let p = undoableJoiner(at: r) {
                Button(role: .destructive) { undoJoin(p) } label: {
                    Label("\(p.name)の追加を取り消す", systemImage: "person.badge.minus")
                }
            }
            if !tieGroups(r).isEmpty {
                Button { tieSheet = TieSheetTarget(id: r) } label: {
                    Label("同点の着順を決める", systemImage: "arrow.up.arrow.down")
                }
            }
            if isRaw && rule.tobiEnabled && rule.tobiPayee == .buster {
                ForEach(tobiIndices(r), id: \.self) { c in
                    Menu("\(participants[c].name)を飛ばした人") {
                        ForEach(Array(participants.enumerated()), id: \.element.id) { idx, p in
                            if idx != c && !isSitOut(r, idx) {
                                Button {
                                    setBuster(r, c, p.id)
                                } label: {
                                    Label(p.name, systemImage: busterAt(r, c) == p.id ? "checkmark.circle.fill" : "circle")
                                }
                            }
                        }
                        if busterAt(r, c) != nil {
                            Button(role: .destructive) { setBuster(r, c, nil) } label: {
                                Label("指定を外す", systemImage: "xmark.circle")
                            }
                        }
                    }
                }
            }
            if isRaw && rule.yakitoriEnabled {
                Section("ヤキトリ（和了なし）") {
                    ForEach(Array(participants.enumerated()), id: \.element.id) { idx, p in
                        if !isSitOut(r, idx) {
                            Button {
                                toggleYakitori(r, idx)
                            } label: {
                                Label(p.name, systemImage: isYakitori(r, idx) ? "checkmark.circle.fill" : "circle")
                            }
                        }
                    }
                }
            }
            Button(role: .destructive) { deleteRound(r) } label: {
                Label("この回戦を削除", systemImage: "trash")
            }
        } label: {
            VStack(spacing: 1) {
                Text("\(r + 1)回戦")
                    .font(AppFont.body(12, weight: .semibold))
                    .foregroundStyle(warn ?? Theme.inkSecond)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let warn {
                    Text(rowDiff(r).signedPointString)
                        .font(AppFont.number(10, weight: .bold))
                        .foregroundStyle(warn)
                        .lineLimit(1).minimumScaleFactor(0.6)
                } else if !tieGroups(r).isEmpty {
                    Text("同点")
                        .font(AppFont.body(9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.accentYellow))
                }
            }
        }
    }

    /// セル中身。素点モードは「素点（入力）＋算出ポイント」の2段。
    @ViewBuilder
    private func cellContent(_ r: Int, _ c: Int, settlement: RoundSettlement?) -> some View {
        if isRaw {
            VStack(spacing: 1) {
                inputCell(text: cellText(r, c),
                          selected: focus == .cell(r, c),
                          size: 15,
                          color: Theme.ink,
                          height: 28)
                    .onTapGesture { focus = .cell(r, c) }
                HStack(spacing: 3) {
                    if isYakitori(r, c) && rule.yakitoriEnabled {
                        Text("焼").font(AppFont.body(9, weight: .bold)).foregroundStyle(Theme.accentYellow)
                    }
                    if let s = settlement, s.isTobi {
                        // 「飛ばした人」を待っている状態は黄色で知らせる。
                        let waiting = rule.tobiPayee == .buster && busterAt(r, c) == nil
                        Text("飛").font(AppFont.body(9, weight: .bold))
                            .foregroundStyle(waiting ? Theme.accentYellow : Theme.accentRed)
                    }
                    if let s = settlement, s.isKubi {
                        Text("首").font(AppFont.body(9, weight: .bold)).foregroundStyle(Theme.accentRed)
                    }
                    if let s = settlement {
                        Text(s.total.signedPointString)
                            .font(AppFont.number(13, weight: .bold))
                            .foregroundStyle(Theme.pointColor(s.total))
                    } else {
                        Text("–").font(AppFont.number(13)).foregroundStyle(Theme.inkFaint)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.vertical, 4)
        } else {
            inputCell(text: cellText(r, c),
                      selected: focus == .cell(r, c),
                      size: 17,
                      color: Theme.pointColor(cellValue(r, c)),
                      height: rowH - 8)
                .onTapGesture { focus = .cell(r, c) }
        }
    }

    /// 回戦行の警告色。合計が想定どおりなら nil。
    private func rowWarnColor(_ r: Int) -> Color? {
        let filled = rowFilledCount(r)
        guard filled > 0, rowDiff(r) != 0 else { return nil }
        return filled == activeColumns(r).count ? Theme.accentRed : Theme.accentYellow
    }

    /// 想定合計とのズレ。ポイントモードは 0、素点モードは 配給原点×人数 が基準。
    private func rowDiff(_ r: Int) -> Int {
        guard r < rows.count else { return 0 }
        let sum = activeColumns(r).reduce(0) { $0 + (Int(rows[r][$1]) ?? 0) }
        return isRaw ? sum - session.expectedTotalScore : sum
    }

    private func rowFilledCount(_ r: Int) -> Int {
        guard r < rows.count else { return 0 }
        return activeColumns(r).filter { !rows[r][$0].trimmingCharacters(in: .whitespaces).isEmpty }.count
    }

    // MARK: 計算

    /// その回戦の精算結果。素点が全員そろっていて合計が合うときだけ算出する。
    private func settlements(for r: Int) -> [RoundSettlement]? {
        guard isRaw, r < rows.count else { return nil }
        return RoundPersistence.settlement(row: rows[r],
                                           yakitori: yakitoriRow(r),
                                           busters: busterRow(r),
                                           sitOut: sitOutAt(r),
                                           tieOrder: tieOrderRow(r),
                                           session: session)
    }

    // MARK: 同点の着順

    private func tieOrderRow(_ r: Int) -> [UUID] {
        r < tieOrder.count ? tieOrder[r] : []
    }

    /// その回戦の同点の組（着順の上から並べた列番号つき）。全員の入力がそろったときだけ。
    private func tieGroups(_ r: Int) -> [TieOrderSheet.Group] {
        guard r < rows.count else { return [] }
        let groups = RoundPersistence.tiedGroups(row: rows[r], sitOut: sitOutAt(r), session: session)
        guard !groups.isEmpty else { return [] }
        let finish = RoundPersistence.finishingOrder(row: rows[r], sitOut: sitOutAt(r),
                                                     tieOrder: tieOrderRow(r), session: session)
        return groups.map { g in
            let cols = g.sorted { (finish.firstIndex(of: $0) ?? 0) < (finish.firstIndex(of: $1) ?? 0) }
            let top = cols.compactMap { finish.firstIndex(of: $0) }.min() ?? 0
            return TieOrderSheet.Group(value: Int(rows[r][cols[0]]) ?? 0, startRank: top + 1, columns: cols)
        }
        .sorted { $0.startRank < $1.startRank }
    }

    private func setTieOrder(_ r: Int, groups: [[Int]]) {
        while tieOrder.count < rows.count { tieOrder.append([]) }
        guard r < tieOrder.count else { return }
        tieOrder[r] = groups.flatMap { $0.compactMap { $0 < n ? participants[$0].id : nil } }
    }

    private func tieSheetView(_ r: Int) -> some View {
        TieOrderSheet(roundNumber: r + 1, participants: participants, isRaw: isRaw, groups: tieGroups(r),
                      onDone: { setTieOrder(r, groups: $0) },
                      onReset: { if r < tieOrder.count { tieOrder[r] = [] } })
    }

    /// その回戦・そのプレイヤーの確定ポイント（未確定なら 0）。
    private func pointValue(_ r: Int, _ c: Int) -> Int {
        if isSitOut(r, c) { return 0 }
        if isRaw {
            let id = participants[c].id
            return settlements(for: r)?.first { $0.participantID == id }?.total ?? 0
        }
        return cellValue(r, c)
    }

    // MARK: 下部固定フッター（合計・チップ・総合計）

    private func totalsFooter(colW: CGFloat) -> some View {
        VStack(spacing: 0) {
            gridLine()
            footerRow(title: "合計", colW: colW, big: false) { idx in
                let v = playerRoundTotal(idx)
                return AnyView(Text(v.signedPointString)
                    .font(AppFont.number(15, weight: .semibold))
                    .foregroundStyle(Theme.pointColor(v)))
            }
            gridLine()
            // チップ（編集可）
            HStack(spacing: 0) {
                gridCell(width: labelW, height: 44, showRight: true) {
                    Text("チップ").font(AppFont.body(12, weight: .semibold)).foregroundStyle(Theme.inkSecond)
                }
                ForEach(Array(participants.enumerated()), id: \.element.id) { idx, _ in
                    gridCell(width: colW, height: 44, showRight: idx < n - 1) {
                        if chipStockMode {
                            stockChipCell(idx)
                        } else {
                            inputCell(text: idx < chipText.count ? chipText[idx] : "",
                                      selected: focus == .chip(idx),
                                      size: 15,
                                      color: Theme.pointColor(chipCount(idx)),
                                      height: 36,
                                      placeholder: "0")
                                .onTapGesture { focus = .chip(idx) }
                        }
                    }
                }
            }
            gridLine()
            footerRow(title: "総合計", colW: colW, big: true) { idx in
                let v = grandTotal(idx)
                return AnyView(Text(v.signedPointString)
                    .font(AppFont.number(19, weight: .bold))
                    .foregroundStyle(Theme.pointColor(v)))
            }
            if session.extras.resolvedTableFeeMode != .off {
                gridLine()
                tableFeeRow(colW: colW)
            }
        }
        .padding(.horizontal, hPad)
        .padding(.bottom, Space.xs)
        .background(Theme.card.opacity(0.98))
        .overlay(alignment: .top) { HairlineRule() }
    }

    /// 場代の行。行のどこを押しても入力シートが開く。総合計には入れない。
    /// ・1人いくら：1人ぶんを並べる
    /// ・勝ち頭に集める：場代こみの値を並べる
    private func tableFeeRow(colW: CGFloat) -> some View {
        let e = session.extras
        let mode = e.resolvedTableFeeMode
        let split = ScoreCalculator.tableFee(fee: e.tableFee, grandTotals: (0..<n).map { grandTotal($0) },
                                            mode: mode, ids: participants.map(\.id),
                                            collectorID: e.tableFeeCollectorID, unit: e.resolvedTableFeeUnit)
        let title = (split?.adjusted != nil) ? "場代こみ" : "場代"
        return Button {
            focus = nil
            showTableFee = true
        } label: {
            HStack(spacing: 0) {
                gridCell(width: labelW, height: 38, showRight: true) {
                    HStack(spacing: 3) {
                        Text(title).font(AppFont.body(12, weight: .semibold)).foregroundStyle(Theme.inkSecond)
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Image(systemName: split != nil ? "pencil" : "plus.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                }
                if let split {
                    ForEach(0..<n, id: \.self) { idx in
                        gridCell(width: colW, height: 38, showRight: idx < n - 1) {
                            if let adj = split.adjusted {
                                Text(adj[idx].signedPointString)
                                    .font(AppFont.number(15, weight: .bold))
                                    .foregroundStyle(Theme.pointColor(adj[idx]))
                                    .lineLimit(1).minimumScaleFactor(0.6)
                            } else {
                                Text("\(split.shares[idx])")
                                    .font(AppFont.number(14, weight: .semibold))
                                    .foregroundStyle(Theme.inkSecond)
                                    .lineLimit(1).minimumScaleFactor(0.6)
                            }
                        }
                    }
                } else {
                    Text(mode == .collect ? "合計を入れると、勝ち頭に集めます" : "合計を入れると、\(n)人で割ります")
                        .font(AppFont.body(12))
                        .foregroundStyle(Theme.inkFaint)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: colW * CGFloat(n), height: 38)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(split != nil ? "場代 合計\(e.tableFee)。押すと見る・直す" : "場代を入れる")
    }

    private func footerRow(title: String, colW: CGFloat, big: Bool,
                           value: @escaping (Int) -> AnyView) -> some View {
        HStack(spacing: 0) {
            gridCell(width: labelW, height: 44, showRight: true) {
                Text(title)
                    .font(AppFont.body(big ? 13 : 12, weight: big ? .bold : .semibold))
                    .foregroundStyle(big ? Theme.ink : Theme.inkSecond)
            }
            ForEach(0..<n, id: \.self) { idx in
                gridCell(width: colW, height: 44, showRight: idx < n - 1) { value(idx) }
            }
        }
    }

    // MARK: グリッド部品

    private func gridCell<V: View>(width: CGFloat, height: CGFloat, showRight: Bool,
                                   @ViewBuilder content: () -> V) -> some View {
        content()
            .frame(width: width, height: height)
            .overlay(alignment: .trailing) {
                if showRight { Rectangle().fill(Theme.grid).frame(width: 0.5) }
            }
    }

    private func gridLine() -> some View {
        Rectangle().fill(Theme.grid).frame(height: 0.5)
    }

    // MARK: バインディング・計算

    private func cellText(_ r: Int, _ c: Int) -> String {
        r < rows.count && c < rows[r].count ? rows[r][c] : ""
    }

    /// 入力マス。タップで選択し、アプリ内テンキーから入力する。
    /// 選択中は枠と薄い塗りで、どこを打っているかが分かるようにする。
    private func inputCell(text: String,
                           selected: Bool,
                           size: CGFloat,
                           color: Color,
                           height: CGFloat,
                           placeholder: String = "") -> some View {
        Text(text.isEmpty ? placeholder : text)
            .font(AppFont.number(size, weight: .semibold))
            .foregroundStyle(text.isEmpty ? Theme.inkFaint : color)
            .lineLimit(1).minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                    .fill(selected ? Theme.accent.opacity(0.12) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                    .stroke(selected ? Theme.accent : Color.clear, lineWidth: 1.5)
            )
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
    }
    /// 先頭のマイナス1つ＋数字のみ許可。
    private func filter(_ s: String) -> String {
        let neg = s.hasPrefix("-")
        let digits = s.filter { $0.isNumber }
        return (neg ? "-" : "") + digits
    }

    private func cellValue(_ r: Int, _ c: Int) -> Int {
        guard r < rows.count, c < rows[r].count else { return 0 }
        return Int(rows[r][c]) ?? 0
    }
    private func playerRoundTotal(_ c: Int) -> Int {
        rows.indices.reduce(0) { $0 + pointValue($1, c) }
    }
    private func chipCount(_ c: Int) -> Int {
        c < chipText.count ? (Int(chipText[c]) ?? 0) : 0
    }
    private func grandTotal(_ c: Int) -> Int {
        let roundPt = ScoreCalculator.roundPoint(rawTotal: playerRoundTotal(c),
                                                 per1000: session.pointCoefficientPer1000)
        let chipPt = ScoreCalculator.chipPoint(count: chipCount(c),
                                               coefficient: session.chipPointCoefficient)
        return roundPt + chipPt
    }

    // MARK: ヤキトリ

    /// テンキーでヤキトリを切り替えられるマス（素点入力・ヤキトリありのルール・その回戦に入っている人）。
    private var yakitoriTarget: (Int, Int)? {
        guard isRaw, rule.yakitoriEnabled, case .cell(let r, let c)? = focus, c < n else { return nil }
        if isSitOut(r, c) || isPreJoin(r, c) { return nil }
        return (r, c)
    }

    /// 点数を入れながら押せるヤキトリの切り替え。オンだと黄色く塗られる。
    private func yakitoriKey(_ r: Int, _ c: Int) -> some View {
        let on = isYakitori(r, c)
        return Button {
            toggleYakitori(r, c)
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14, weight: .semibold))
                Text("ヤキトリ").font(AppFont.body(13, weight: .semibold))
            }
            .foregroundStyle(on ? Color.white : Theme.inkSecond)
            .padding(.horizontal, Space.md).padding(.vertical, 6)
            .background(Capsule().fill(on ? Theme.accentYellow : Theme.card))
            .overlay(Capsule().stroke(on ? Color.clear : Theme.rule, lineWidth: Theme.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("ヤキトリ")
        .accessibilityValue(on ? "オン" : "オフ")
        .animation(.easeOut(duration: 0.15), value: on)
    }

    private func yakitoriRow(_ r: Int) -> [Bool] {
        guard r < yakitori.count, yakitori[r].count == n else { return Array(repeating: false, count: n) }
        return yakitori[r]
    }
    private func isYakitori(_ r: Int, _ c: Int) -> Bool {
        r < yakitori.count && c < yakitori[r].count ? yakitori[r][c] : false
    }
    private func toggleYakitori(_ r: Int, _ c: Int) {
        guard r < yakitori.count, c < yakitori[r].count else { return }
        yakitori[r][c].toggle()
    }

    // MARK: トビ（飛ばした人）

    private func busterRow(_ r: Int) -> [UUID?] {
        guard r < busters.count, busters[r].count == n else { return Array(repeating: nil, count: n) }
        return busters[r]
    }
    private func busterAt(_ r: Int, _ c: Int) -> UUID? {
        r < busters.count && c < busters[r].count ? busters[r][c] : nil
    }
    private func setBuster(_ r: Int, _ c: Int, _ id: UUID?) {
        guard r < busters.count, c < busters[r].count else { return }
        busters[r][c] = id
    }

    /// 回戦を入れ終えたとき、まだ決めていないトビがあれば「誰が飛ばした？」を開く。
    private func askBusterIfNeeded(_ r: Int) {
        guard isRaw, rule.tobiEnabled, rule.tobiPayee == .buster, rule.tobiAskBuster,
              busterAsk == nil, r < rows.count,
              rowFilledCount(r) == activeColumns(r).count else { return }
        guard let c = pendingBusterIndices(r).first(where: { !askedBusters.contains(askKey(r, $0)) }) else { return }
        askedBusters.insert(askKey(r, c))
        busterAsk = BusterAskTarget(round: r, player: c)
    }

    private func askKey(_ r: Int, _ c: Int) -> String { "\(r)-\(participants[c].id.uuidString)" }

    /// 「誰が飛ばした？」のシート。名前を押せば決まり、同じ回戦にほかのトビがいれば続けて聞く。
    private func busterAskSheet(_ t: BusterAskTarget) -> some View {
        let r = t.round, c = t.player
        let candidates = Array(participants.enumerated()).filter { $0.offset != c && !isSitOut(r, $0.offset) }
        return NavigationStack {
            VStack(alignment: .leading, spacing: Space.lg) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("\(r + 1)回戦でトビ")
                        .font(AppFont.body(13, weight: .semibold)).foregroundStyle(Theme.accentRed)
                    Text("\(c < n ? participants[c].name : "")を飛ばしたのは？")
                        .font(AppFont.heading(22)).foregroundStyle(Theme.ink)
                    Text("選んだ人がトビの罰符 \(rule.tobiPenalty)pt を受け取ります。")
                        .font(AppFont.body(13)).foregroundStyle(Theme.inkSecond)
                }
                VStack(spacing: Space.sm) {
                    ForEach(candidates, id: \.element.id) { _, p in
                        Button {
                            setBuster(r, c, p.id)
                            busterAsk = nil
                            // 同じ回戦にもう1人トビがいれば、閉じたあと続けて聞く。
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { askBusterIfNeeded(r) }
                        } label: {
                            HStack(spacing: Space.md) {
                                PlayerDot(colorHex: p.colorHex, size: 12)
                                Text(p.name).font(AppFont.body(17, weight: .semibold)).foregroundStyle(Theme.ink)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.inkFaint)
                            }
                            .padding(.horizontal, Space.lg).frame(height: 52)
                            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Theme.card))
                            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                                .stroke(Theme.rule, lineWidth: Theme.hairline))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button { busterAsk = nil } label: {
                    Text("あとで決める（それまではトップが受け取る）")
                        .font(AppFont.body(14, weight: .semibold)).foregroundStyle(Theme.inkSecond)
                        .frame(maxWidth: .infinity).frame(height: 44)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
            .padding(Space.lg)
            .background(NotePageBackground())
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    /// その回戦でトビになっている人の列番号。
    private func tobiIndices(_ r: Int) -> [Int] {
        guard isRaw, rule.tobiEnabled, r < rows.count else { return [] }
        return activeColumns(r).filter { c in
            guard let v = Int(rows[r][c]) else { return false }
            return v < 0 || (rule.tobiIncludesZero && v == 0)
        }
    }

    /// 「飛ばした人が受け取る」設定で、まだ相手が決まっていないもの。
    private var pendingBusters: [(round: Int, player: Int)] {
        guard isRaw, rule.tobiEnabled, rule.tobiPayee == .buster else { return [] }
        var out: [(Int, Int)] = []
        for r in rows.indices {
            for c in tobiIndices(r) where busterAt(r, c) == nil { out.append((r, c)) }
        }
        return out
    }

    /// 表の下に出す回戦ごとの設定カード。
    /// 点棒を入力 → ヤキトリを1タップでON/OFF → トビがいれば飛ばした人を選ぶ、という流れ。
    @ViewBuilder
    private var roundExtras: some View {
        let targets = extraRounds
        if !targets.isEmpty {
            VStack(alignment: .leading, spacing: Space.md) {
                SectionLabel(text: "回戦ごとの設定", systemImage: "hand.tap")
                ForEach(targets, id: \.self) { r in
                    NoteCard(padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.md) {
                            HStack(spacing: Space.sm) {
                                Text("\(r + 1)回戦")
                                    .font(AppFont.body(14, weight: .bold)).foregroundStyle(Theme.ink)
                                if !pendingBusterIndices(r).isEmpty {
                                    Text("未指定")
                                        .font(AppFont.body(11, weight: .semibold))
                                        .foregroundStyle(Theme.accentYellow)
                                }
                            }

                            if rule.yakitoriEnabled {
                                VStack(alignment: .leading, spacing: Space.sm) {
                                    Text("ヤキトリ（タップで切り替え）")
                                        .font(AppFont.body(12)).foregroundStyle(Theme.inkSecond)
                                    FlowLayout(spacing: Space.sm) {
                                        ForEach(Array(participants.enumerated()), id: \.element.id) { idx, p in
                                            if !isSitOut(r, idx) {
                                                Button { toggleYakitori(r, idx) } label: {
                                                    nameChip(p, selected: isYakitori(r, idx), tint: Theme.accentYellow)
                                                }
                                                .buttonStyle(.plain)
                                            }
                                        }
                                    }
                                }
                            }

                            if rule.tobiEnabled && rule.tobiPayee == .buster {
                                ForEach(tobiIndices(r), id: \.self) { c in
                                    VStack(alignment: .leading, spacing: Space.sm) {
                                        if c > 0 || rule.yakitoriEnabled { HairlineRule() }
                                        Text("\(participants[c].name) を飛ばしたのは？")
                                            .font(AppFont.body(12)).foregroundStyle(Theme.inkSecond)
                                        FlowLayout(spacing: Space.sm) {
                                            ForEach(Array(participants.enumerated()), id: \.element.id) { idx, p in
                                                if idx != c && !isSitOut(r, idx) {
                                                    Button {
                                                        // もう一度押したら解除。
                                                        setBuster(r, c, busterAt(r, c) == p.id ? nil : p.id)
                                                    } label: {
                                                        nameChip(p, selected: busterAt(r, c) == p.id, tint: Theme.accent)
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if !pendingBusters.isEmpty {
                    Text("飛ばした人を指定するまでは、トップが受け取る扱いで計算します。")
                        .font(AppFont.body(12)).foregroundStyle(Theme.inkFaint)
                }
            }
        }
    }

    /// 設定カードを出す回戦（何か入力がある回戦だけ）。
    private var extraRounds: [Int] {
        guard isRaw else { return [] }
        let needsYakitori = rule.yakitoriEnabled
        let needsBuster = rule.tobiEnabled && rule.tobiPayee == .buster
        guard needsYakitori || needsBuster else { return [] }
        return rows.indices.filter { r in
            if rowFilledCount(r) == 0 { return false }
            return needsYakitori || !tobiIndices(r).isEmpty
        }
    }

    /// 指定待ちのトビ（回戦単位）。
    private func pendingBusterIndices(_ r: Int) -> [Int] {
        guard rule.tobiEnabled, rule.tobiPayee == .buster else { return [] }
        return tobiIndices(r).filter { busterAt(r, $0) == nil }
    }

    /// 名前チップ。選択中は塗りつぶす。
    private func nameChip(_ p: Participant, selected: Bool, tint: Color) -> some View {
        HStack(spacing: Space.xs) {
            if selected {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
            } else {
                PlayerDot(colorHex: p.colorHex, size: 8)
            }
            Text(p.name).font(AppFont.body(14, weight: .medium))
        }
        .foregroundStyle(selected ? Color.white : Theme.inkSecond)
        .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
        .frame(minHeight: 36)
        .background(RoundedRectangle(cornerRadius: Radius.pill).fill(selected ? tint : Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Radius.pill)
            .stroke(selected ? Color.clear : Theme.rule, lineWidth: Theme.hairline))
    }

    // MARK: 行操作

    private func loadIfNeeded() {
        guard !loaded else { return }
        let input = RoundPersistence.load(from: session)
        rows = input.rows
        yakitori = input.yakitori
        busters = input.busters
        chipText = input.chips
        sitOut = input.sitOut
        tieOrder = input.tieOrder
        ruleCache = session.rule
        loaded = true
        syncExtras()
    }

    /// 入力方式が変わったときに、保存済みの内容から表を作り直す。
    private func reloadFromSession() {
        loaded = false
        loadIfNeeded()
    }

    private func addRound() {
        rows.append(Array(repeating: "", count: n))
        yakitori.append(Array(repeating: false, count: n))
        busters.append(Array(repeating: nil, count: n))
        sitOut.append(isRotation ? RoundPersistence.nextSitOut(after: sitOut.last ?? nil, participants: participants) : nil)
        tieOrder.append([])
    }

    /// その回戦で空欄がちょうど1つなら、想定合計になるよう自動補完。
    private func autoBalance(_ r: Int) {
        guard r < rows.count else { return }
        let active = activeColumns(r)
        let emptyIdx = active.filter {
            rows[r][$0].trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard emptyIdx.count == 1 else { return }
        let sumOthers = active.reduce(0) { $0 + (Int(rows[r][$1]) ?? 0) }
        let target = isRaw ? session.expectedTotalScore : 0
        rows[r][emptyIdx[0]] = "\(target - sumOthers)"
    }

    /// チップ欄が1つだけ空欄なら、合計が0になるよう自動補完。
    private func autoBalanceChips() {
        let emptyIdx = chipText.indices.filter {
            chipText[$0].trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard emptyIdx.count == 1 else { return }
        let sumOthers = chipText.reduce(0) { $0 + (Int($1) ?? 0) }
        chipText[emptyIdx[0]] = "\(-sumOthers)"
    }

    private func deleteRound(_ r: Int) {
        guard r < rows.count else { return }
        rows.remove(at: r)
        if r < yakitori.count { yakitori.remove(at: r) }
        if r < busters.count { busters.remove(at: r) }
        if r < sitOut.count { sitOut.remove(at: r) }
        if r < tieOrder.count { tieOrder.remove(at: r) }
        if rows.isEmpty {
            tieOrder = [[]]
            rows = [Array(repeating: "", count: n)]
            yakitori = [Array(repeating: false, count: n)]
            busters = [Array(repeating: nil, count: n)]
            sitOut = [isRotation ? RoundPersistence.nextSitOut(after: nil, participants: participants) : nil]
        }
    }

    // MARK: 自動保存

    /// 入力のたびにすぐ保存する。
    /// キーは1タップずつの操作で書き込みも軽いため、待ち時間を置かずに保存して
    /// 万一アプリが落ちても直前の操作が残るようにしている。
    private func scheduleSave() {
        persist()
    }

    /// 画面を離れる・バックグラウンドへ移るときの保存。
    private func saveNow() {
        guard loaded else { return }
        persist()
    }

    /// @State の内容を session へ反映して保存する。
    private func persist() {
        let ok = RoundPersistence.save(currentInput, to: session, context: context)
        if ok {
            lastSavedAt = Date()
            saveFailed = false
        } else {
            saveFailed = true
        }
    }

    private var currentInput: ScoreTableInput {
        ScoreTableInput(rows: rows, yakitori: yakitori, busters: busters, chips: chipText, sitOut: sitOut,
                        tieOrder: tieOrder)
    }

    // MARK: 途中参加・チップの持ち枚数

    /// 追加情報（チップの入れ方・途中参加）を表に合わせる。
    private func syncExtras() {
        let e = session.extras
        chipStockMode = e.chipMode == .stock
        let rounds = session.sortedRounds
        var idx: [UUID: Int] = [:]
        for p in participants {
            guard let rid = e.joinedRoundID(for: p.id) else { continue }
            if let k = rounds.firstIndex(where: { $0.id == rid }) {
                idx[p.id] = k
            } else if let k = rounds.firstIndex(where: { r in r.points.contains { $0.participantID == p.id } }) {
                idx[p.id] = k
            } else {
                idx[p.id] = rounds.count
            }
        }
        joinIndex = idx
        if chipStockMode {
            let texts = e.chipTexts(participants.map(\.id))
            if texts != chipText { chipText = texts }
        }
    }

    private func isPreJoin(_ r: Int, _ c: Int) -> Bool {
        guard c < n, let k = joinIndex[participants[c].id] else { return false }
        return r < k
    }

    private func roundHasPreJoin(_ r: Int) -> Bool {
        (0..<n).contains { isPreJoin(r, $0) }
    }

    /// 持ち枚数方式のチップ欄。増減（全員そろうまでは –）を出し、タップでシートを開く。
    private func stockChipCell(_ idx: Int) -> some View {
        let e = session.extras
        let d = e.isStockComplete(participants.map(\.id)) ? e.delta(for: participants[idx].id) : nil
        return Button { focus = nil; showChipStock = true } label: {
            Text(d.map { $0.signedPointString } ?? "–")
                .font(AppFont.number(15, weight: .semibold))
                .foregroundStyle(d.map { Theme.pointColor($0) } ?? Theme.inkFaint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: Radius.small).stroke(Theme.accent.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 3])).padding(4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(participants[idx].name)のチップ。持ち枚数を入れる")
    }

    /// 場代を保存する（合計 0 で消す）。割り方・単位はこのゲームの設定として残す。
    private func saveTableFee(_ r: TableFeeSheet.Result) {
        var e = session.extras
        e.tableFee = max(0, r.fee)
        if r.mode != e.resolvedTableFeeMode { e.tableFeeMode = r.mode }
        if r.unit != e.resolvedTableFeeUnit { e.tableFeeUnit = r.unit }
        e.tableFeeCollectorID = r.collectorID
        session.extras = e
        persist()
    }

    private func saveChipStock(_ e: SessionExtras) {
        session.extras = e
        let texts = e.chipTexts(participants.map(\.id))
        if texts != chipText { chipText = texts } else { persist() }
    }

    /// 1人足して4人回しにする。これまでの回戦はその人を「参加前」にし、次の回戦から回す。
    private func join(_ p: Participant, sitOutID: UUID) {
        guard !participants.contains(where: { $0.id == p.id }) else { return }
        persist()
        session.participants.append(p)
        try? context.save()
        reloadFromSession()          // これまでの回戦は、足した人がいない＝抜け番として読まれる
        let lastIsEmpty = rows.last?.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } ?? false
        if !lastIsEmpty { addRound() }
        if !sitOut.isEmpty { sitOut[sitOut.count - 1] = sitOutID }
        persist()
        if let first = session.sortedRounds.last {
            var e = session.extras
            e.joinedAt[p.id.uuidString] = first.id
            session.extras = e
            try? context.save()
        }
        syncExtras()
    }

    /// まだ1回も点数が入っていない途中参加の人（この回戦で入った人）なら返す。取り消せる。
    private func undoableJoiner(at r: Int) -> Participant? {
        for p in participants {
            guard let k = joinIndex[p.id], k == r else { continue }
            let played = session.rounds.contains { round in
                round.points.contains { $0.participantID == p.id && ($0.point != 0 || $0.rawScore != nil) }
            }
            if !played && session.chipCount(for: p.id) == 0 { return p }
        }
        return nil
    }

    private func undoJoin(_ p: Participant) {
        persist()
        session.participants.removeAll { $0.id == p.id }
        for round in session.rounds { round.points.removeAll { $0.participantID == p.id } }
        session.chips.removeAll { $0.participantID == p.id }
        var e = session.extras
        e.joinedAt[p.id.uuidString] = nil
        e.chipStocks[p.id.uuidString] = nil
        session.extras = e
        try? context.save()
        reloadFromSession()
        persist()
    }

    // MARK: 回し打ち（抜け番）

    private func sitOutAt(_ r: Int) -> UUID? {
        isRotation && r < sitOut.count ? sitOut[r] : nil
    }

    private func isSitOut(_ r: Int, _ c: Int) -> Bool {
        guard let id = sitOutAt(r), c < n else { return false }
        return participants[c].id == id
    }

    /// その回戦で卓についている人の列番号（抜け番を除く）。
    private func activeColumns(_ r: Int) -> [Int] {
        (0..<n).filter { !isSitOut(r, $0) }
    }

    /// 抜け番を変える。新しく抜ける人の入力は、その回戦では使わないので消しておく。
    private func setSitOut(_ r: Int, _ id: UUID) {
        guard isRotation, r < sitOut.count, sitOut[r] != id,
              let c = participants.firstIndex(where: { $0.id == id }) else { return }
        if r < rows.count, c < rows[r].count { rows[r][c] = "" }
        if r < yakitori.count, c < yakitori[r].count { yakitori[r][c] = false }
        if r < busters.count {
            for k in busters[r].indices where k == c || busters[r][k] == id { busters[r][k] = nil }
        }
        if focus == .cell(r, c) { focus = nil }
        sitOut[r] = id
    }

    /// 抜け番のマス。タップで抜ける人を選び直す。
    private func sitOutCell(_ r: Int) -> some View {
        Menu {
            sitOutMenuItems(r)
        } label: {
            VStack(spacing: 2) {
                Text("抜け")
                    .font(AppFont.body(12, weight: .semibold))
                    .foregroundStyle(Theme.inkFaint)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.inkFaint)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sunken)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(r + 1)回戦は抜け番。タップで抜ける人を変える")
    }

    @ViewBuilder
    private func sitOutMenuItems(_ r: Int) -> some View {
        Section("\(r + 1)回戦に抜ける人") {
            ForEach(participants) { p in
                Button { setSitOut(r, p.id) } label: {
                    Label(p.name, systemImage: sitOutAt(r) == p.id ? "checkmark.circle.fill" : "circle")
                }
            }
        }
    }
}

// MARK: - 安全な添字アクセス

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
