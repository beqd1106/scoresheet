import SwiftUI

/// 場代の合計を入れるシート。全員で均等に割った1人ぶんをその場で見せる。
/// 点数・総合計には入れない（割り振りを見せるだけ）。
struct TableFeeSheet: View {
    let participants: [Participant]
    /// 参加者と同じ並びの総合計（割り切れない分を誰が持つか決めるのに使う）。
    let grandTotals: [Int]
    let initialFee: Int
    let onSave: (Int) -> Void

    @State private var text: String
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(participants: [Participant], grandTotals: [Int], initialFee: Int, onSave: @escaping (Int) -> Void) {
        self.participants = participants
        self.grandTotals = grandTotals
        self.initialFee = initialFee
        self.onSave = onSave
        _text = State(initialValue: initialFee > 0 ? "\(initialFee)" : "")
    }

    /// 入力中の合計（数字以外は無視、上限 9,999,999）。
    private var fee: Int { min(Int(text.filter(\.isNumber)) ?? 0, 9_999_999) }
    private var shares: [Int] { ScoreCalculator.tableFeeShares(fee: fee, grandTotals: grandTotals) }
    private var hasRemainder: Bool { fee > 0 && !participants.isEmpty && fee % participants.count != 0 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    inputCard
                    if fee > 0 { splitCard }
                    Text("場代は割った額を見せるだけで、点数や総合計には入りません。")
                        .font(AppFont.body(12)).foregroundStyle(Theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                    if initialFee > 0 {
                        Button(role: .destructive) { onSave(0); dismiss() } label: {
                            Label("場代を消す", systemImage: "trash")
                                .font(AppFont.body(15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }
                .padding(Space.lg)
            }
            .background(NotePageBackground())
            .navigationTitle("場代")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("決定") { onSave(fee); dismiss() }
                        .fontWeight(.semibold)
                        .disabled(fee == initialFee)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: 合計を入れる

    private var inputCard: some View {
        NoteCard(padding: Space.lg) {
            VStack(alignment: .leading, spacing: Space.sm) {
                Text("場代の合計").font(AppFont.body(15, weight: .semibold)).foregroundStyle(Theme.ink)
                Text("\(participants.count)人で均等に割ります")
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

    // MARK: 1人ぶん

    private var splitCard: some View {
        NoteCard(padding: Space.lg) {
            VStack(alignment: .leading, spacing: Space.md) {
                HStack(alignment: .firstTextBaseline) {
                    Text("1人ぶん").font(AppFont.body(15, weight: .semibold)).foregroundStyle(Theme.ink)
                    Spacer()
                    Text(hasRemainder ? "\(fee / participants.count)〜\(fee / participants.count + 1)" : "\(fee / max(participants.count, 1))")
                        .font(AppFont.number(24, weight: .bold)).foregroundStyle(Theme.accent)
                }
                HairlineRule()
                ForEach(Array(participants.enumerated()), id: \.element.id) { idx, p in
                    HStack(spacing: Space.sm) {
                        PlayerDot(colorHex: p.colorHex, size: 10)
                        Text(p.name).font(AppFont.body(15)).foregroundStyle(Theme.ink)
                        Spacer()
                        Text("\(idx < shares.count ? shares[idx] : 0)")
                            .font(AppFont.number(17, weight: .semibold)).foregroundStyle(Theme.ink)
                    }
                }
                if hasRemainder {
                    Text("割り切れない \(fee % participants.count) は、総合計の高い人から1ずつ多く持ちます。")
                        .font(AppFont.body(12)).foregroundStyle(Theme.inkSecond)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
