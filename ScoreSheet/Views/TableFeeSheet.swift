import SwiftUI

/// 場代を入れるシート。
/// ・1人いくら：合計を全員で均等に割って見せる
/// ・勝ち頭に集める：勝ち頭がまとめて払い、ほかの人は1人ぶんを勝ち頭に渡す（場代こみの値を見せる）
/// どちらも総合計・順位・成績は変えない。
struct TableFeeSheet: View {
    struct Result {
        var fee: Int
        var mode: TableFeeMode
        var collectorID: UUID?
        var unit: Int
    }

    let participants: [Participant]
    /// 参加者と同じ並びの総合計。
    let grandTotals: [Int]
    let initialFee: Int
    let onSave: (Result) -> Void

    @State private var text: String
    @State private var mode: TableFeeMode
    @State private var collectorID: UUID?
    @State private var unit: Int
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(participants: [Participant], grandTotals: [Int], extras: SessionExtras,
         onSave: @escaping (Result) -> Void) {
        self.participants = participants
        self.grandTotals = grandTotals
        self.initialFee = extras.tableFee
        self.onSave = onSave
        _text = State(initialValue: extras.tableFee > 0 ? "\(extras.tableFee)" : "")
        let m = extras.resolvedTableFeeMode
        _mode = State(initialValue: m == .off ? .split : m)
        _collectorID = State(initialValue: extras.tableFeeCollectorID)
        _unit = State(initialValue: extras.resolvedTableFeeUnit)
    }

    /// 入力中の合計（数字以外は無視、上限 9,999,999）。
    private var fee: Int { min(Int(text.filter(\.isNumber)) ?? 0, 9_999_999) }
    private var split: ScoreCalculator.TableFeeSplit? {
        ScoreCalculator.tableFee(fee: fee, grandTotals: grandTotals, mode: mode,
                                 ids: participants.map(\.id), collectorID: collectorID, unit: unit)
    }
    private var n: Int { participants.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    inputCard
                    modeCard
                    if let split {
                        if split.topIndices.count > 1 && (mode == .collect || split.extra > 0) { tieCard(split) }
                        resultCard(split)
                    }
                    if initialFee > 0 {
                        Button(role: .destructive) {
                            onSave(Result(fee: 0, mode: mode, collectorID: collectorID, unit: unit)); dismiss()
                        } label: {
                            Label("場代を消す", systemImage: "trash")
                                .font(AppFont.body(15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                    Text("場代を使わない日は、ゲームの設定（歯車）の「場代」で「なし」にできます。")
                        .font(AppFont.body(12)).foregroundStyle(Theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Space.lg)
            }
            .background(NotePageBackground())
            .navigationTitle("場代")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("決定") {
                        onSave(Result(fee: fee, mode: mode, collectorID: collectorID, unit: unit)); dismiss()
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("閉じる") { focused = false }
                }
            }
            .onAppear { if initialFee == 0 { focused = true } }
        }
        .presentationDetents([.large])
    }

    // MARK: 合計

    private var inputCard: some View {
        NoteCard(padding: Space.lg) {
            VStack(alignment: .leading, spacing: Space.sm) {
                Text("場代の合計").font(AppFont.body(15, weight: .semibold)).foregroundStyle(Theme.ink)
                Text("\(n)人で均等に割ります")
                    .font(AppFont.body(12)).foregroundStyle(Theme.inkFaint)
                TextField("0", text: $text)
                    .keyboardType(.numberPad)
                    .focused($focused)
                    .font(AppFont.number(32, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .padding(.vertical, Space.sm)
                    .padding(.horizontal, Space.md)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                            .fill(Theme.accent.opacity(focused ? 0.08 : 0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                            .stroke(focused ? Theme.accent : Theme.rule, lineWidth: focused ? 1.5 : 1)
                    )
                    .accessibilityLabel("場代の合計")
            }
        }
    }

    // MARK: 割り方

    private var modeCard: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Picker("割り方", selection: $mode) {
                Text(TableFeeMode.split.displayName).tag(TableFeeMode.split)
                Text(TableFeeMode.collect.displayName).tag(TableFeeMode.collect)
            }
            .pickerStyle(.segmented)
            Text(mode.summary)
                .font(AppFont.body(12)).foregroundStyle(Theme.inkFaint)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.md) {
                Text("1人ぶんをそろえる単位").font(AppFont.body(13, weight: .semibold)).foregroundStyle(Theme.inkSecond)
                Spacer()
                Picker("単位", selection: $unit) {
                    ForEach(ScoreCalculator.tableFeeUnits, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 180)
            }
            .padding(.top, Space.xs)
        }
    }

    // MARK: 同点の勝ち頭

    private func tieCard(_ s: ScoreCalculator.TableFeeSplit) -> some View {
        NoteCard(padding: Space.lg) {
            VStack(alignment: .leading, spacing: Space.md) {
                Text(mode == .collect ? "勝ち頭が同点です。だれがまとめて払いますか？" : "トップが同点です。端数はだれが持ちますか？")
                    .font(AppFont.body(14, weight: .semibold)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.sm) {
                    ForEach(s.topIndices, id: \.self) { i in
                        let p = participants[i]
                        let on = s.extraIndex == i
                        Button { collectorID = p.id } label: {
                            HStack(spacing: 6) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                Text(p.name).lineLimit(1)
                            }
                            .font(AppFont.body(15, weight: .semibold))
                            .foregroundStyle(on ? Color.white : Theme.ink)
                            .padding(.horizontal, Space.md)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(on ? Theme.accent : Theme.sunken))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }
    }

    // MARK: 結果

    private func resultCard(_ s: ScoreCalculator.TableFeeSplit) -> some View {
        NoteCard(padding: Space.lg) {
            VStack(alignment: .leading, spacing: Space.md) {
                if let c = s.collectorIndex {
                    Text("\(participants[c].name)が場代\(fee)をまとめて払う")
                        .font(AppFont.body(15, weight: .semibold)).foregroundStyle(Theme.ink)
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text("1人ぶん").font(AppFont.body(15, weight: .semibold)).foregroundStyle(Theme.ink)
                        Spacer()
                        Text(s.extra == 0 ? "\(s.each)" : "\(s.each)（トップ\(s.each + s.extra)）")
                            .font(AppFont.number(24, weight: .bold)).foregroundStyle(Theme.accent)
                    }
                }
                HairlineRule()
                ForEach(Array(participants.enumerated()), id: \.element.id) { idx, p in
                    HStack(spacing: Space.sm) {
                        PlayerDot(colorHex: p.colorHex, size: 10)
                        Text(p.name).font(AppFont.body(15)).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer()
                        if let adj = s.adjusted, let t = s.transfers {
                            Text(t[idx].signedPointString)
                                .font(AppFont.number(13, weight: .semibold))
                                .foregroundStyle(Theme.inkSecond)
                            Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(Theme.inkFaint)
                            Text(adj[idx].signedPointString)
                                .font(AppFont.number(17, weight: .bold))
                                .foregroundStyle(Theme.pointColor(adj[idx]))
                                .frame(minWidth: 64, alignment: .trailing)
                        } else {
                            Text("\(s.shares[idx])")
                                .font(AppFont.number(17, weight: .semibold)).foregroundStyle(Theme.ink)
                        }
                    }
                }
                if let note = ScoreCalculator.tableFeeExtraNote(s, names: participants.map(\.name)) {
                    Label(note, systemImage: "info.circle")
                        .font(AppFont.body(13)).foregroundStyle(Theme.inkSecond)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if mode == .collect {
                    Text("左が場代のやり取り、右が場代こみの値です。総合計・順位・成績は変わりません。")
                        .font(AppFont.body(12)).foregroundStyle(Theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
