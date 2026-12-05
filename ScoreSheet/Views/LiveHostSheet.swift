import SwiftUI

/// 記録係が卓をみんなに共有する（やめる）シート。
struct LiveHostSheet: View {
    let session: TableSession
    @EnvironmentObject private var live: LiveShareCenter
    @Environment(\.dismiss) private var dismiss
    @State private var editingPIN = false
    @State private var pinDraft = ""
    @FocusState private var pinFocused: Bool

    private var isSharingThis: Bool { live.hostingSessionID == session.id }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("この卓をみんなに共有")
                            .font(AppFont.heading(22))
                            .foregroundStyle(Theme.ink)
                        Text("近くにいる人のスマホで、この卓の成績をリアルタイムに見られるようにします。点数を入力できるのは、このスマホだけです。")
                            .font(AppFont.body(14))
                            .foregroundStyle(Theme.inkSecond)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    statusCard

                    if isSharingThis {
                        qrCard
                        pinCard
                    }

                    if isSharingThis {
                        Button(role: .destructive) {
                            live.stopHosting()
                        } label: {
                            Label("共有をやめる", systemImage: "stop.circle")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    } else {
                        Button {
                            live.startHosting(session)
                        } label: {
                            Label("共有をはじめる", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    }

                    VStack(alignment: .leading, spacing: Space.md) {
                        SectionLabel(text: "見る人の操作", systemImage: "iphone")
                        VStack(alignment: .leading, spacing: Space.sm) {
                            guideRow(1, "上の QR コードを iPhone のカメラで読む（それだけで参加できます）")
                            guideRow(2, "またはホームの「近くの卓を見る」で、この卓をタップする")
                            guideRow(3, "一度参加すれば、切れても自動でつながり直します")
                        }
                    }

                    Text("Wi-Fi と Bluetooth をオンにして、同じ部屋で使ってください。はじめて使うときは「ローカルネットワーク」の許可を求められるので「許可」を選んでください。LINE などを少し見に行っても共有は切れません。ホームに戻ると終わります。")
                        .font(AppFont.body(12))
                        .foregroundStyle(Theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Space.lg)
            }
            .background(NotePageBackground())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    private var statusCard: some View {
        NoteCard(padding: Space.lg) {
            HStack(spacing: Space.md) {
                LiveDot(color: isSharingThis ? Theme.accent : Theme.inkFaint, pulsing: isSharingThis)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isSharingThis ? "共有中" : "共有していません")
                        .font(AppFont.body(16, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(isSharingThis
                         ? (live.viewerCount == 0 ? "見ている人を待っています" : "\(live.viewerCount)人が見ています")
                         : "共有をはじめると、近くのスマホに卓が表示されます")
                        .font(AppFont.body(13))
                        .foregroundStyle(Theme.inkSecond)
                }
                Spacer()
                if isSharingThis {
                    Text("\(live.viewerCount)")
                        .font(AppFont.number(28, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .contentTransition(.numericText())
                    Text("人").font(AppFont.body(13)).foregroundStyle(Theme.inkSecond)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: live.viewerCount)
    }

    // MARK: QR（見せるだけで参加できる）

    @ViewBuilder
    private var qrCard: some View {
        if let url = live.joinURL {
            NoteCard(padding: Space.lg) {
                HStack(alignment: .center, spacing: Space.lg) {
                    QRCodeImage(url: url)
                        .frame(width: 132, height: 132)
                        .padding(Space.sm)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Color.white))
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("見せるだけで参加")
                            .font(AppFont.body(16, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("見る人が iPhone のカメラで読むと、スコアシートが開いてすぐつながります。")
                            .font(AppFont.body(13))
                            .foregroundStyle(Theme.inkSecond)
                            .fixedSize(horizontal: false, vertical: true)
                        if live.hostPIN != nil {
                            Text("QR で入る人には PIN は聞きません。")
                                .font(AppFont.body(12))
                                .foregroundStyle(Theme.inkFaint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    // MARK: PIN（人が多い場所用・任意）

    private var pinCard: some View {
        NoteCard(padding: Space.lg) {
            VStack(alignment: .leading, spacing: Space.md) {
                HStack(spacing: Space.md) {
                    Image(systemName: live.hostPIN == nil ? "lock.open" : "lock.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(live.hostPIN == nil ? Theme.inkFaint : Theme.accent)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(live.hostPIN == nil ? "PIN なし（近くの人は誰でも見られる）" : "PIN をかけています")
                            .font(AppFont.body(15, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("お店など人が多い場所では PIN をかけられます。聞かれるのは最初の1回だけです。")
                            .font(AppFont.body(12))
                            .foregroundStyle(Theme.inkSecond)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }

                if let pin = live.hostPIN, !editingPIN {
                    HStack(spacing: Space.md) {
                        Text(pin)
                            .font(AppFont.number(30, weight: .bold))
                            .tracking(8)
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Button("変える") { startEditing() }
                            .font(AppFont.body(14, weight: .semibold))
                        Button("外す") { live.setHostPIN(nil) }
                            .font(AppFont.body(14, weight: .semibold))
                            .foregroundStyle(Theme.accentRed)
                    }
                } else if editingPIN {
                    PINBoxes(pin: pinDraft)
                        .contentShape(Rectangle())
                        .onTapGesture { pinFocused = true }
                        .overlay {
                            TextField("", text: $pinDraft)
                                .keyboardType(.numberPad)
                                .focused($pinFocused)
                                .opacity(0.02)
                                .onChange(of: pinDraft) { _, v in
                                    let digits = String(v.filter(\.isNumber).prefix(4))
                                    if digits != v { pinDraft = digits }
                                }
                        }
                    HStack(spacing: Space.md) {
                        Button("やめる") { editingPIN = false; pinFocused = false }
                            .buttonStyle(SecondaryButtonStyle())
                        Button("この PIN にする") {
                            live.setHostPIN(pinDraft)
                            editingPIN = false
                            pinFocused = false
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(pinDraft.count != 4)
                        .opacity(pinDraft.count == 4 ? 1 : 0.5)
                    }
                } else {
                    Button {
                        startEditing()
                    } label: {
                        Label("PIN をかける", systemImage: "lock")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: editingPIN)
    }

    private func startEditing() {
        // すぐ決められるよう、おぼえやすい4桁を下書きに入れておく（そのまま使っても、打ち直してもよい）。
        pinDraft = String(format: "%04d", Int.random(in: 0...9999))
        editingPIN = true
        pinFocused = true
    }

    private func guideRow(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Text("\(n)")
                .font(AppFont.number(12, weight: .bold))
                .foregroundStyle(Theme.accent)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.accent.opacity(0.10)))
            Text(text)
                .font(AppFont.body(14))
                .foregroundStyle(Theme.inkSecond)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
