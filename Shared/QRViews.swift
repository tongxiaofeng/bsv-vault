import CoreImage.CIFilterBuiltins
import SwiftUI

/// User-tunable frame parameters for animated QR codes (PRD Q4).
struct QRSettings: Equatable {
    static let fragmentKey = "qr.fragmentLen"
    static let fpsKey = "qr.fps"
    /// Payload bytes per frame. Smaller frames are easier for old cameras.
    var fragmentLen: Int
    /// Frames per second.
    var fps: Double

    static var current: QRSettings {
        let d = UserDefaults.standard
        let frag = d.integer(forKey: fragmentKey)
        let fps = d.double(forKey: fpsKey)
        return QRSettings(fragmentLen: frag == 0 ? 200 : frag, fps: fps == 0 ? 8 : fps)
    }
}

enum QRImage {
    private static let context = CIContext()

    /// Renders text as a QR code. Uppercase UR strings use the dense alphanumeric mode.
    static func make(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// A static QR code for plain text such as an address.
struct QRCodeView: View {
    let text: String
    var body: some View {
        if let image = QRImage.make(text) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(12)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("二维码")
        }
    }
}

/// Shows one kernel message as a static or animated UR QR code. Raises the
/// screen brightness while visible (PRD Q9).
struct URDisplayView: View {
    let type: String
    let message: Data

    @State private var encoder: UREncoder?
    @State private var part = ""
    @State private var shown = 0
    @State private var previousBrightness: CGFloat?
    @State private var failure: String?
    @AppStorage(QRSettings.fragmentKey) private var fragmentLen = 200
    @AppStorage(QRSettings.fpsKey) private var fps = 8.0

    var body: some View {
        VStack(spacing: 10) {
            if let failure {
                Text(failure).foregroundStyle(.red)
            } else {
                QRCodeView(text: part)
                if let encoder, !encoder.isSinglePart {
                    Text("动画二维码 · 共 \(encoder.fragmentCount) 片 · 已播放 \(shown) 帧")
                        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                #if DEBUG
                if Self.debugCopyAllowed {
                    Button("复制为文本（调试）") { UIPasteboard.general.string = debugDump() }
                        .font(.footnote)
                }
                #endif
            }
        }
        .task(id: "\(message.hashValue)-\(fragmentLen)-\(fps)") { await run() }
        .onAppear {
            previousBrightness = UIScreen.main.brightness
            UIScreen.main.brightness = 1
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            if let previousBrightness { UIScreen.main.brightness = previousBrightness }
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func run() async {
        do {
            let e = try UREncoder(type: type, message: message, maxFragmentLen: fragmentLen)
            encoder = e
            shown = 0
            part = e.nextPart()
            guard !e.isSinglePart else { return }
            while !Task.isCancelled {
                try await Task.sleep(nanoseconds: UInt64(1_000_000_000 / max(fps, 1)))
                part = e.nextPart()
                shown += 1
            }
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }

    // The cold app must never touch the pasteboard on a real device (PRD C12).
    #if DEBUG
    private static var debugCopyAllowed: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return !ModeStore.isCold
        #endif
    }

    /// Every pure fragment, one per line, for pasting into the other app's scanner in a simulator.
    private func debugDump() -> String {
        guard let e = try? UREncoder(type: type, message: message, maxFragmentLen: fragmentLen) else { return "" }
        return (0..<e.fragmentCount).map { _ in e.nextPart() }.joined(separator: "\n")
    }
    #endif
}
