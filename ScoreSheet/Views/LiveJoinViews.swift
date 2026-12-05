import SwiftUI
import AVFoundation
import CoreImage.CIFilterBuiltins

// MARK: - QR を表示する（記録係）

/// 参加用リンクを QR コードにして表示する。
struct QRCodeImage: View {
    let url: URL

    var body: some View {
        if let image = Self.make(url.absoluteString) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .accessibilityLabel("参加用の QR コード")
        } else {
            Color.clear
        }
    }

    private static let context = CIContext()

    static func make(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - QR を読む（見る人）

/// カメラで卓の QR を読むシート。読めたらすぐ閉じて参加する。
struct LiveQRScanSheet: View {
    @EnvironmentObject private var live: LiveShareCenter
    @Environment(\.dismiss) private var dismiss
    @State private var permission = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var invalid = false

    var body: some View {
        NavigationStack {
            VStack(spacing: Space.lg) {
                Text("記録係のスマホに出ている QR コードを、枠の中に写してください。")
                    .font(AppFont.body(14))
                    .foregroundStyle(Theme.inkSecond)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)

                ZStack {
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .fill(Color.black)
                    switch permission {
                    case .authorized:
                        QRScannerView { code in handle(code) }
                            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.9), lineWidth: 3)
                            .padding(48)
                            .allowsHitTesting(false)
                    case .notDetermined:
                        ProgressView().tint(.white)
                    default:
                        deniedNote
                    }
                }
                .aspectRatio(1, contentMode: .fit)

                if invalid {
                    Label("スコアシートの卓の QR ではないようです", systemImage: "exclamationmark.triangle.fill")
                        .font(AppFont.body(13, weight: .semibold))
                        .foregroundStyle(Theme.accentRed)
                }

                Text("iPhone の「カメラ」アプリで読んでも参加できます。")
                    .font(AppFont.body(12))
                    .foregroundStyle(Theme.inkFaint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            }
            .padding(Space.lg)
            .background(NotePageBackground())
            .navigationTitle("QR コードで参加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("閉じる") { dismiss() } }
            }
            .task {
                if permission == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .video)
                    permission = AVCaptureDevice.authorizationStatus(for: .video)
                }
            }
        }
    }

    private var deniedNote: some View {
        VStack(spacing: Space.md) {
            Image(systemName: "camera.fill").font(.system(size: 28)).foregroundStyle(.white.opacity(0.8))
            Text("カメラが使えません")
                .font(AppFont.body(15, weight: .semibold)).foregroundStyle(.white)
            Text("「設定」アプリ → スコアシート →「カメラ」をオンにしてください。")
                .font(AppFont.body(12)).foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
            Button("設定を開く") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .font(AppFont.body(14, weight: .semibold))
            .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
            .background(Capsule().fill(.white))
            .foregroundStyle(Color.black)
        }
        .padding(Space.lg)
    }

    private func handle(_ code: String) {
        guard let url = URL(string: code), live.handleJoinURL(url) else {
            invalid = true
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        dismiss()
    }
}

/// カメラ映像から QR を読み取る。
private struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let vc = ScannerController()
        vc.onCode = onCode
        return vc
    }

    func updateUIViewController(_ vc: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        private let session = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        private var lastCode: String?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            view.layer.addSublayer(layer)
            preview = layer
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        /// 開始と停止は必ずこの順番どおりに実行する（閉じたあとにカメラが動き続けないように）。
        private let cameraQueue = DispatchQueue(label: "scoresheet.qr.camera")
        private var wantsRunning = false

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            setRunning(true)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            setRunning(false)
        }

        private func setRunning(_ on: Bool) {
            wantsRunning = on
            let s = session
            cameraQueue.async { [weak self] in
                let want = DispatchQueue.main.sync { self?.wantsRunning ?? false }
                if want && !s.isRunning { s.startRunning() }
                if !want && s.isRunning { s.stopRunning() }
            }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue,
                  code != lastCode else { return }
            lastCode = code
            onCode?(code)
        }
    }
}

// MARK: - PIN を入れる（見る人）

/// PIN がかかった卓に初めて入るときだけ出る。通れば端末が覚えるので、次からは聞かれない。
struct LivePINSheet: View {
    let prompt: LiveShareCenter.PinPrompt
    let onSubmit: (String) -> Void
    let onScan: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @FocusState private var focused: Bool

    private var isValid: Bool { pin.count == 4 }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Space.xl) {
                VStack(alignment: .leading, spacing: Space.sm) {
                    Text("PIN を入れてください")
                        .font(AppFont.heading(22))
                        .foregroundStyle(Theme.ink)
                    Text(prompt.table.members.isEmpty ? prompt.table.gameName : prompt.table.members)
                        .font(AppFont.body(14, weight: .semibold))
                        .foregroundStyle(Theme.inkSecond)
                    Text("記録係に4桁の PIN を聞いてください。一度入れれば、つなぎ直しても聞かれません。")
                        .font(AppFont.body(13))
                        .foregroundStyle(Theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }

                PINBoxes(pin: pin, error: prompt.wrong && pin.isEmpty)
                    .contentShape(Rectangle())
                    .onTapGesture { focused = true }
                    .overlay {
                        TextField("", text: $pin)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .focused($focused)
                            .opacity(0.02)
                            .onChange(of: pin) { _, v in
                                let digits = String(v.filter(\.isNumber).prefix(4))
                                if digits != v { pin = digits }
                            }
                    }

                if prompt.wrong {
                    Label("PIN がちがうようです。もう一度入れてください。", systemImage: "exclamationmark.circle.fill")
                        .font(AppFont.body(13, weight: .semibold))
                        .foregroundStyle(Theme.accentRed)
                }

                Button {
                    onSubmit(pin)
                } label: {
                    Text("参加する")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!isValid)
                .opacity(isValid ? 1 : 0.5)

                Button {
                    onScan()
                } label: {
                    Label("PIN のかわりに QR コードを読む", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(SecondaryButtonStyle())

                Spacer()
            }
            .padding(Space.lg)
            .background(NotePageBackground())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("閉じる") { dismiss() } }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.large])
    }
}

/// 4桁の PIN を1マスずつ見せる。
struct PINBoxes: View {
    let pin: String
    var error = false

    var body: some View {
        HStack(spacing: Space.md) {
            ForEach(0..<4, id: \.self) { i in
                let chars = Array(pin)
                let filled = i < chars.count
                Text(filled ? String(chars[i]) : "")
                    .font(AppFont.number(28, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Theme.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .strokeBorder(error ? Theme.accentRed
                                          : (i == chars.count ? Theme.accent : Theme.inkFaint.opacity(0.35)),
                                          lineWidth: i == chars.count ? 2 : 1)
                    )
            }
        }
        .animation(.easeOut(duration: 0.15), value: pin)
    }
}
