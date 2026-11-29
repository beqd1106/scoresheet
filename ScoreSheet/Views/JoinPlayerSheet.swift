import SwiftUI
import SwiftData

/// 三麻の途中から1人足して「4人回し」にするシート。
/// これまでの回戦は、足した人を「参加前」として扱う（抜けには数えない）。
/// 次の回戦で抜ける人を選び、そこから抜け番を回す。
struct JoinPlayerSheet: View {
    let current: [Participant]
    /// 足す人と、次の回戦で抜ける人。
    let onJoin: (Participant, UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Player.createdAt) private var roster: [Player]

    @State private var pickedID: UUID?
    @State private var newName = ""
    @State private var sitOutID: UUID?

    private var candidates: [Player] {
        let ids = Set(current.map(\.id))
        return roster.filter { !ids.contains($0.id) }
    }

    private var picked: Participant? {
        candidates.first { $0.id == pickedID }?.participant
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("人を足して4人回しにする")
                            .font(AppFont.heading(22)).foregroundStyle(Theme.ink)
                        Text("次の回戦から4人で回します。これまでの回戦の点数はそのままで、足した人は「参加前」になります（抜けには数えません）。")
                            .font(AppFont.body(14)).foregroundStyle(Theme.inkSecond)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: Space.md) {
                        SectionLabel(text: "足す人")
                        if !candidates.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(Array(candidates.enumerated()), id: \.element.id) { k, p in
                                    if k > 0 { HairlineRule().padding(.leading, Space.lg) }
                                    Button { pickedID = p.id; newName = "" } label: {
                                        HStack(spacing: Space.md) {
                                            PlayerDot(colorHex: p.colorHex, size: 10)
                                            Text(p.name).font(AppFont.body(16)).foregroundStyle(Theme.ink)
                                            Spacer()
                                            Image(systemName: pickedID == p.id ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 20))
                                                .foregroundStyle(pickedID == p.id ? Theme.accent : Theme.inkFaint)
                                        }
                                        .padding(.horizontal, Space.lg).padding(.vertical, 13)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Theme.card))
                            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(Theme.rule, lineWidth: Theme.hairline))
                        }
                        HStack(spacing: Space.sm) {
                            TextField("新しい人の名前", text: $newName)
                                .textFieldStyle(.plain).padding(Space.md)
                                .background(RoundedRectangle(cornerRadius: Radius.control).fill(Theme.sunken))
                                .onSubmit(addNew)
                            Button(action: addNew) {
                                Image(systemName: "plus").font(.system(size: 16, weight: .semibold))
                                    .frame(width: 44, height: 44).foregroundStyle(.white)
                                    .background(RoundedRectangle(cornerRadius: Radius.control).fill(Theme.mutedBlue))
                            }
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }

                    VStack(alignment: .leading, spacing: Space.md) {
                        SectionLabel(text: "次の回戦で抜ける人")
                        FlowLayout(spacing: Space.sm) {
                            ForEach(current) { p in
                                Button { sitOutID = p.id } label: {
                                    HStack(spacing: Space.xs) {
                                        if sitOutID == p.id {
                                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                                        } else {
                                            PlayerDot(colorHex: p.colorHex, size: 8)
                                        }
                                        Text(p.name).font(AppFont.body(14, weight: .medium))
                                    }
                                    .foregroundStyle(sitOutID == p.id ? Color.white : Theme.inkSecond)
                                    .padding(.horizontal, Space.md).frame(minHeight: 36)
                                    .background(RoundedRectangle(cornerRadius: Radius.pill).fill(sitOutID == p.id ? Theme.accent : Theme.sunken))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Text("足した人は次の回戦から打ちます。抜ける人は、あとから表の「抜け」のマスでも変えられます。")
                            .font(AppFont.body(12)).foregroundStyle(Theme.inkFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(Space.lg)
            }
            .background(NotePageBackground())
            .safeAreaInset(edge: .bottom) {
                Button {
                    if let p = picked, let s = sitOutID { onJoin(p, s); dismiss() }
                } label: {
                    Text("4人回しにする")
                }
                .buttonStyle(PrimaryButtonStyle(enabled: picked != nil && sitOutID != nil))
                .disabled(picked == nil || sitOutID == nil)
                .padding(Space.lg)
                .background(.ultraThinMaterial)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
            .onAppear { if sitOutID == nil { sitOutID = current.first?.id } }
        }
    }

    private func addNew() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let color = Theme.playerPalette[roster.count % Theme.playerPalette.count]
        let p = Player(name: name, colorHex: color)
        context.insert(p)
        try? context.save()
        pickedID = p.id
        newName = ""
    }
}
