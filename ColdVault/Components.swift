import SwiftUI

struct BigButtonStyle: ButtonStyle {
    var color: Color = .accentColor
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56)
            .padding(.horizontal, 12)
            .background((isEnabled ? color : Color.gray).opacity(configuration.isPressed ? 0.7 : 1),
                        in: RoundedRectangle(cornerRadius: 16))
    }
}

/// Six-digit PIN entry on an in-app keypad, so no system keyboard sees the digits.
struct PinPad: View {
    let title: LocalizedStringKey
    var message: String?
    var disabled = false
    let onComplete: (String) -> Void

    static let length = 6
    @State private var digits = ""

    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "", "0", "⌫"]
    /// 4.7-inch screens (iPhone SE) need a shorter keypad to keep the whole screen in view.
    private let compact = UIScreen.main.bounds.height < 700
    private var keyHeight: CGFloat { compact ? 54 : 64 }

    var body: some View {
        VStack(spacing: compact ? 12 : 20) {
            Text(title).font(.title2.bold()).multilineTextAlignment(.center)
            HStack(spacing: 14) {
                ForEach(0..<PinPad.length, id: \.self) { i in
                    Circle()
                        .strokeBorder(Color.primary, lineWidth: 1.5)
                        .background(Circle().fill(i < digits.count ? Color.primary : Color.clear))
                        .frame(width: 18, height: 18)
                }
            }
            .accessibilityLabel("已输入 \(digits.count) 位")
            Text(message ?? " ")
                .font(.callout)
                .foregroundColor(.red)
                .multilineTextAlignment(.center)
                .frame(minHeight: compact ? 28 : 44)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: compact ? 10 : 14) {
                ForEach(keys, id: \.self) { key in
                    if key.isEmpty {
                        Color.clear.frame(height: keyHeight)
                    } else {
                        Button { tap(key) } label: {
                            Text(key)
                                .font(.system(size: 28, weight: .medium, design: .rounded))
                                .frame(maxWidth: .infinity, minHeight: keyHeight)
                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(key == "⌫" ? String(localized: "删除") : key)
                    }
                }
            }
            .disabled(disabled)
            .opacity(disabled ? 0.4 : 1)
        }
        .padding(.horizontal, 32)
    }

    private func tap(_ key: String) {
        if key == "⌫" {
            if !digits.isEmpty { digits.removeLast() }
            return
        }
        guard digits.count < PinPad.length else { return }
        digits += key
        if digits.count == PinPad.length {
            let pin = digits
            digits = ""
            onComplete(pin)
        }
    }
}

/// A button that fires only after being held down, to make signing deliberate.
struct HoldToConfirmButton: View {
    let title: LocalizedStringKey
    var duration: Double = 2.5
    var color: Color = .green
    var enabled = true
    let action: () -> Void

    @State private var progress: CGFloat = 0

    var body: some View {
        ZStack {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill((enabled ? color : Color.gray).opacity(0.35))
                    Rectangle().fill(color).frame(width: geo.size.width * progress)
                }
            }
            Text(title)
                .font(.title3.bold())
                .foregroundColor(.white)
                .padding(.horizontal, 8)
        }
        .frame(height: 68)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: duration, maximumDistance: 80, perform: {
            progress = 0
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            action()
        }, onPressingChanged: { pressing in
            if pressing {
                withAnimation(.linear(duration: duration)) { progress = 1 }
            } else {
                withAnimation(.easeOut(duration: 0.2)) { progress = 0 }
            }
        })
        .allowsHitTesting(enabled)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if enabled { action() } }
    }
}

/// The 24 words, four large words per page. Hides itself while the screen is captured.
struct MnemonicPager: View {
    let words: [String]
    var doneTitle: LocalizedStringKey = "我已抄写完毕"
    let onDone: () -> Void

    private let perPage = 4
    @State private var page = 0
    @State private var captured = UIScreen.main.isCaptured
    @State private var screenshotWarning = false

    private var pageCount: Int { (words.count + perPage - 1) / perPage }

    var body: some View {
        VStack(spacing: 16) {
            Label("不要截屏、拍照或存入任何联网设备。只用纸笔抄写。", systemImage: "camera.badge.ellipsis")
                .font(.callout.weight(.semibold))
                .foregroundColor(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
            if captured {
                Spacer()
                Label("屏幕正在被录制或投屏，助记词已隐藏。", systemImage: "eye.slash")
                    .font(.title3.bold())
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
                Spacer()
            } else {
                Text("第 \(page + 1) / \(pageCount) 页")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                VStack(spacing: 12) {
                    ForEach(page * perPage..<min(words.count, (page + 1) * perPage), id: \.self) { i in
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text("\(i + 1)")
                                .font(.system(.title2, design: .rounded))
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                                .frame(width: 44, alignment: .trailing)
                            Text(verbatim: words[i])
                                .font(.system(size: 34, weight: .semibold, design: .monospaced))
                                .minimumScaleFactor(0.6)
                                .lineLimit(1)
                                .textSelection(.disabled)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 14)
                        .padding(.horizontal, 12)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityElement(children: .combine)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Button("上一页") { page -= 1 }
                        .buttonStyle(BigButtonStyle(color: .gray))
                        .disabled(page == 0)
                    if page < pageCount - 1 {
                        Button("下一页") { page += 1 }
                            .buttonStyle(BigButtonStyle())
                    } else {
                        Button(doneTitle, action: onDone)
                            .buttonStyle(BigButtonStyle(color: .green))
                    }
                }
            }
        }
        .padding()
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            screenshotWarning = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            captured = UIScreen.main.isCaptured
        }
        .alert("检测到截屏", isPresented: $screenshotWarning) {
            Button("我知道了", role: .cancel) {}
        } message: {
            Text("截图里有你的助记词，并可能被同步到 iCloud 或被其他 App 读取。请立即到“照片”和“最近删除”中彻底删除它；如果这台设备曾经联网，建议改用新的助记词。")
        }
    }
}

/// A labelled row for key/value facts.
struct FactRow: View {
    let label: LocalizedStringKey
    let value: String
    var mono = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundColor(.secondary)
            Spacer(minLength: 12)
            Text(verbatim: value)
                .font(mono ? .system(.body, design: .monospaced) : .body)
                .multilineTextAlignment(.trailing)
                .textSelection(.disabled)
        }
    }
}

/// The master fingerprint in large grouped type.
struct FingerprintBadge: View {
    let value: String

    var body: some View {
        Text(verbatim: value.uppercased().enumerated().map { $0.offset == 4 ? " \($0.element)" : "\($0.element)" }.joined())
            .font(.system(size: 36, weight: .bold, design: .monospaced))
            .minimumScaleFactor(0.5)
            .lineLimit(1)
            .textSelection(.disabled)
            .accessibilityLabel("主密钥指纹 \(value)")
    }
}

/// Lays content out to fill the screen, and scrolls only when it does not fit
/// (small screens, large text). Content that overflows a plain stack pushes the
/// whole screen, banner included, up under the status bar.
struct FitOrScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                content().frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .bounceOnlyIfNeeded()
        }
    }
}

private extension View {
    @ViewBuilder func bounceOnlyIfNeeded() -> some View {
        if #available(iOS 16.4, *) { scrollBounceBehavior(.basedOnSize) } else { self }
    }
}
