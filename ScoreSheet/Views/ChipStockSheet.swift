import SwiftUI

/// チップを「持ち枚数」で入れるシート。
/// 人ごとに 最初の枚数・途中の追加・最後の枚数 を入れ、増減（最後 − 最初 − 追加）を出す。
/// 最後の枚数は「未入力」と「0枚」を分けて持つ。全員そろうまで表の総合計には入れない。
struct ChipStockSheet: View {
    let participants: [Participant]
    let onSave: (SessionExtras) -> Void

    @State private var extras: SessionExtras
    @State private var addingFor: Participant?
    @State private var addText = ""
    @Environment(\.dismiss) private var dismiss

    init(participants: [Participant], extras: SessionExtras, onSave: @escaping (SessionExtras) -> Void) {
        self.participants = participants
        self.onSave = onSave
        _extras = State(initialValue: extras)
    }

    private var ids: [UUID] { participants.map(\.id) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    startDefaultCard
                    VStack(spacing: Space.md) {
                        ForEach(participants) { p in playerCard(p) }
                    }
                    summaryCard
                    Text("追加は、卓の外から枚数を足したときに使います（人どうしのやり取りは最後の枚数に表れるので入れなくて大丈夫です）。追加の数字をタップすると取り消せます。")
                        .font(AppFont.body(12)).foregroundStyle(Theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Space.lg)
            }
            .background(NotePageBackground())
            .navigationTitle("チップ（持ち枚数）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("決定") { onSave(extras); dismiss() }.fontWeight(.semibold)
                }
            }
            .alert("\(addingFor?.name ?? "")に枚数を追加", isPresented: Binding(
                get: { addingFor != nil }, set: { if !$0 { addingFor = nil } }
            )) {
                TextField("枚数", text: $addText).keyboardType(.numberPad)
                Button("キャンセル", role: .cancel) { addingFor = nil }
                Button("追加") { commitAdd() }
            } message: {
                Text("途中で足した枚数を入れてください。")
            }
        }
    }

    // MARK: 最初の枚数（全員）

    private var startDefaultCard: some View {
        NoteCard(padding: Space.lg) {
            HStack(spacing: Space.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("最初の枚数（全員）").font(AppFont.body(15, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text("人ごとに変えるときは、下の「最初」を押します").font(AppFont.body(12)).foregroundStyle(Theme.inkFaint)
                }
                Spacer()
                Text("\(extras.chipStartDefault)枚")
                    .font(AppFont.number(20, weight: .bold)).foregroundStyle(Theme.accent)
                Stepper("", value: $extras.chipStartDefault, in: 0...999, step: 5).labelsHidden()
            }
        }
    }

    // MARK: 1人ぶん

    private func playerCard(_ p: Participant) -> some View {
        let st = extras.stock(for: p.id)
        let d = extras.delta(for: p.id)
        return NoteCard(padding: Space.lg) {
            VStack(alignment: .leading, spacing: Space.md) {
                HStack(spacing: Space.sm) {
                    PlayerDot(colorHex: p.colorHex, size: 10)
                    Text(p.name).font(AppFont.body(16, weight: .semibold)).foregroundStyle(Theme.ink)
                    Spacer()
                    Text(d.map { "増減 \($0.signedPointString)" } ?? "増減 –")
                        .font(AppFont.number(16, weight: .bold))
                        .foregroundStyle(d.map { Theme.pointColor($0) } ?? Theme.inkFaint)
                }
                HStack(alignment: .top, spacing: Space.md) {
                    numberField("最初", value: Binding(
                        get: { st.start ?? extras.chipStartDefault },
                        set: { v in var s = extras.stock(for: p.id); s.start = v == extras.chipStartDefault ? nil : v; extras.setStock(s, for: p.id) }),
                        faint: st.start == nil)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("追加").font(AppFont.body(11)).foregroundStyle(Theme.inkFaint)
                        FlowLayout(spacing: Space.xs) {
                            ForEach(Array(st.adds.enumerated()), id: \.offset) { k, v in
                                Button { removeAdd(p, at: k) } label: {
                                    HStack(spacing: 2) {
                                        Text("+\(v)").font(AppFont.number(13, weight: .semibold))
                                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                                    }
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 8).frame(height: 28)
                                    .background(RoundedRectangle(cornerRadius: Radius.small).fill(Theme.accent.opacity(0.10)))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("追加 \(v)枚を取り消す")
                            }
                            Button { addText = ""; addingFor = p } label: {
                                Label("追加", systemImage: "plus")
                                    .font(AppFont.body(12, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 8).frame(height: 28)
                                    .overlay(RoundedRectangle(cornerRadius: Radius.small)
                                        .stroke(Theme.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    optionalField("最後", value: Binding(
                        get: { st.final },
                        set: { v in var s = extras.stock(for: p.id); s.final = v; extras.setStock(s, for: p.id) }))
                }
            }
        }
    }

    private func numberField(_ title: String, value: Binding<Int>, faint: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(AppFont.body(11)).foregroundStyle(Theme.inkFaint)
            TextField("0", value: value, format: .number)
                .keyboardType(.numberPad)
                .font(AppFont.number(17, weight: .semibold))
                .foregroundStyle(faint ? Theme.inkSecond : Theme.ink)
                .multilineTextAlignment(.center)
                .frame(width: 64, height: 40)
                .background(RoundedRectangle(cornerRadius: Radius.control).fill(Theme.sunken))
        }
    }

    private func optionalField(_ title: String, value: Binding<Int?>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(AppFont.body(11)).foregroundStyle(Theme.inkFaint)
            TextField("未入力", value: value, format: .number)
                .keyboardType(.numberPad)
                .font(AppFont.number(17, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .frame(width: 72, height: 40)
                .background(RoundedRectangle(cornerRadius: Radius.control).fill(Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: Radius.control)
                    .stroke(value.wrappedValue == nil ? Theme.accentYellow.opacity(0.6) : .clear, lineWidth: 1))
        }
    }

    // MARK: 合計の確認

    private var summaryCard: some View {
        let brought = ids.reduce(0) { $0 + extras.broughtIn(for: $1) }
        let finals = ids.compactMap { extras.stock(for: $0).final }
        let missing = ids.filter { extras.stock(for: $0).final == nil }
        let mismatch = extras.stockMismatch(ids)
        return NoteCard(padding: Space.lg) {
            VStack(alignment: .leading, spacing: Space.md) {
                HStack {
                    Text("最初＋追加の合計").font(AppFont.body(13)).foregroundStyle(Theme.inkSecond)
                    Spacer()
                    Text("\(brought)枚").font(AppFont.number(15, weight: .semibold)).foregroundStyle(Theme.ink)
                }
                HStack {
                    Text("最後の合計").font(AppFont.body(13)).foregroundStyle(Theme.inkSecond)
                    Spacer()
                    Text("\(finals.reduce(0, +))枚").font(AppFont.number(15, weight: .semibold)).foregroundStyle(Theme.ink)
                }
                HairlineRule()
                if let mismatch {
                    HStack(spacing: Space.sm) {
                        Image(systemName: mismatch == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(mismatch == 0 ? Theme.accent : Theme.accentRed)
                        Text(mismatch == 0 ? "枚数が合っています。増減を表に入れます。"
                             : "最後の合計が \(abs(mismatch))枚\(mismatch > 0 ? "多い" : "少ない")です。数え直してください。")
                            .font(AppFont.body(13, weight: .semibold))
                            .foregroundStyle(mismatch == 0 ? Theme.inkSecond : Theme.accentRed)
                    }
                } else {
                    Text("最後の枚数がまだの人：\(missing.compactMap { id in participants.first { $0.id == id }?.name }.joined(separator: "・"))。全員そろうと、増減が表に入ります。")
                        .font(AppFont.body(13)).foregroundStyle(Theme.inkSecond)
                        .fixedSize(horizontal: false, vertical: true)
                    if missing.count == 1, let last = missing.first {
                        Button { fillLast(last) } label: {
                            Label("残りの1人を自動で入れる", systemImage: "wand.and.stars")
                                .font(AppFont.body(14, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: 操作

    private func commitAdd() {
        guard let p = addingFor, let v = Int(addText.trimmingCharacters(in: .whitespaces)), v > 0 else {
            addingFor = nil
            return
        }
        var s = extras.stock(for: p.id)
        s.adds.append(v)
        extras.setStock(s, for: p.id)
        addingFor = nil
    }

    private func removeAdd(_ p: Participant, at k: Int) {
        var s = extras.stock(for: p.id)
        guard k < s.adds.count else { return }
        s.adds.remove(at: k)
        extras.setStock(s, for: p.id)
    }

    /// 最後の枚数がまだの1人に、合計が合う枚数を入れる（数えた値ではないので、あとで直せる）。
    private func fillLast(_ id: UUID) {
        let brought = ids.reduce(0) { $0 + extras.broughtIn(for: $1) }
        let others = ids.filter { $0 != id }.reduce(0) { $0 + (extras.stock(for: $1).final ?? 0) }
        var s = extras.stock(for: id)
        s.final = max(0, brought - others)
        extras.setStock(s, for: id)
    }
}
