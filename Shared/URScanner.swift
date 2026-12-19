import AVFoundation
import SwiftUI

/// Scans UR QR codes until one complete message of an accepted type arrives.
/// Codes of any other kind are ignored (PRD Q9).
struct URScannerView: View {
    let accept: Set<String>
    let onMessage: (_ type: String, _ message: Data) -> Void

    @StateObject private var model = ScannerModel()
    @State private var pasted = ""

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                CameraPreview(session: model.session)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                if let notice = model.cameraNotice {
                    Text(notice).multilineTextAlignment(.center).padding()
                        .foregroundStyle(.white)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 16))

            ProgressView(value: model.progress) {
                Text(model.progress > 0 ? "已接收 \(Int((model.progress * 100).rounded()))%" : "对准对方屏幕上的二维码")
                    .font(.subheadline).monospacedDigit()
            }
            if let warning = model.warning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
            }
            #if DEBUG
            HStack {
                TextField("粘贴 UR 文本（调试）", text: $pasted, axis: .vertical)
                    .lineLimit(1...3).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("导入", action: importPasted)
            }
            // On smaller phones the keyboard covers the row above, so the import is offered on the keyboard too.
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("导入", action: importPasted).disabled(pasted.isEmpty)
                }
            }
            #endif
        }
        .padding()
        .onAppear {
            model.accept = accept
            model.onMessage = onMessage
            model.start()
        }
        .onDisappear { model.stop() }
    }

    #if DEBUG
    private func importPasted() {
        // A pasted multi-line dump loses its line breaks in the field, so parts are also split at each "UR:".
        pasted.replacingOccurrences(of: "UR:", with: " UR:", options: .caseInsensitive)
            .split(whereSeparator: \.isWhitespace).forEach { model.handle(String($0)) }
        pasted = ""
        // Otherwise the keyboard stays up over the screen the import navigates to.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    #endif
}

final class ScannerModel: NSObject, ObservableObject, AVCaptureMetadataOutputObjectsDelegate {
    let session = AVCaptureSession()
    var accept: Set<String> = []
    var onMessage: ((String, Data) -> Void)?

    @Published var progress = 0.0
    @Published var warning: String?
    @Published var cameraNotice: String?

    private var decoder = URDecoder()
    private var delivered = false
    private var configured = false
    private let queue = DispatchQueue(label: "scanner.session")

    func start() {
        decoder = URDecoder()
        delivered = false
        progress = 0
        warning = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async { granted ? self.configureAndRun() : (self.cameraNotice = String(localized: "没有相机权限，请在系统设置中允许。")) }
            }
        default:
            cameraNotice = String(localized: "没有相机权限，请在系统设置中允许。")
        }
    }

    func stop() {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func configureAndRun() {
        queue.async {
            if !self.configured {
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input) else {
                    DispatchQueue.main.async { self.cameraNotice = String(localized: "此设备没有可用的相机。") }
                    return
                }
                let output = AVCaptureMetadataOutput()
                guard self.session.canAddOutput(output) else { return }
                self.session.beginConfiguration()
                self.session.addInput(input)
                self.session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                output.metadataObjectTypes = [.qr]
                self.session.commitConfiguration()
                self.configured = true
            }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        for case let code as AVMetadataMachineReadableCodeObject in objects {
            if let text = code.stringValue { handle(text) }
        }
    }

    /// Feeds one scanned string. Must be called on the main thread.
    func handle(_ text: String) {
        guard !delivered else { return }
        guard text.lowercased().hasPrefix("ur:") else {
            warning = String(localized: "这不是本应用的二维码")
            return
        }
        guard decoder.receive(text) else { return }
        if !accept.contains(decoder.type) {
            warning = String(localized: "二维码类型不对：此处不接受 \(decoder.type)")
            decoder = URDecoder()
            progress = 0
            return
        }
        warning = nil
        progress = decoder.progress
        if decoder.isComplete, let message = decoder.message {
            delivered = true
            stop()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onMessage?(decoder.type, message)
        }
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
