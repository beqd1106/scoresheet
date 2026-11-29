import SwiftUI

/// 同点のときの着順を決めるシート。
/// 同じ点数の人の組ごとに、上の着順にしたい人が上に来るよう並べ替える（ドラッグ）。
/// はじめは席順（上家が上）。素点入力ではウマ・オカもこの着順で付く。
struct TieOrderSheet: View {
    struct Group: Identifiable, Equatable {
        var id: Int { startRank }
        let value: Int          // その組の点数（素点なら持ち点）
        let startRank: Int      // その組でいちばん上の着順
        var columns: [Int]      // 列番号（上から着順の順）
    }

    let roundNumber: Int
    let participants: [Participant]
    let isRaw: Bool
    let onDone: ([[Int]]) -> Void
    let onReset: () -> Void

    @State private var groups: [Group]
    @Environment(\.dismiss) private var dismiss

    init(roundNumber: Int, participants: [Participant], isRaw: Bool, groups: [Group],
         onDone: @escaping ([[Int]]) -> Void, onReset: @escaping () -> Void) {
        self.roundNumber = roundNumber
        self.participants = participants
        self.isRaw = isRaw
        self.onDone = onDone
        self.onReset = onReset
        _groups = State(initialValue: groups)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(isRaw
                         ? "同じ持ち点の人がいます。上の着順にする人が上に来るよう、右の取っ手をドラッグして並べ替えてください。ウマ・オカもこの着順で付きます。"
                         : "同じポイントの人がいます。上の着順にする人が上に来るよう、右の取っ手をドラッグして並べ替えてください。トップ率・平均順位もこの着順で数えます。")
                        .font(AppFont.body(13))
                        .foregroundStyle(Theme.inkSecond)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 4))
                }
                ForEach($groups) { $g in
                    Section {
                        ForEach(Array(g.columns.enumerated()), id: \.element) { k, c in
                            row(rank: g.startRank + k, column: c)
                        }
                        .onMove { from, to in g.columns.move(fromOffsets: from, toOffset: to) }
                    } header: {
                        Text("\(isRaw ? "持ち点" : "ポイント") \(g.value)　同点 \(g.columns.count)人")
                            .font(AppFont.label(12))
                    }
                }
                Section {
                    Button {
                        onReset()
                        dismiss()
                    } label: {
                        Label("席順に戻す（上家が上）", systemImage: "arrow.uturn.backward")
                            .font(AppFont.body(15))
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background(NotePageBackground())
            .navigationTitle("\(roundNumber)回戦の同点の着順")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("決定") {
                        onDone(groups.map(\.columns))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(rank: Int, column c: Int) -> some View {
        HStack(spacing: Space.md) {
            RankBadge(rank: rank, size: 26)
            if c < participants.count {
                PlayerDot(colorHex: participants[c].colorHex, size: 10)
                Text(participants[c].name)
                    .font(AppFont.body(16, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }
            Spacer()
            Text("\(rank)着")
                .font(AppFont.body(13))
                .foregroundStyle(Theme.inkFaint)
        }
        .padding(.vertical, 2)
    }
}
