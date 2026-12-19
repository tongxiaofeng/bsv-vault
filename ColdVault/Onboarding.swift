import Security
import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var netGuard: NetworkGuard
    @EnvironmentObject private var modes: ModeStore

    private enum Step { case welcome, choose, backup, quiz, restore, passphrase, path, identity, pin, finish }

    @State private var step = Step.welcome
    @State private var restoring = false
    @State private var entropy = Data()
    @State private var words: [String] = []
    @State private var passphrase = ""
    @State private var coinType = SeedKernel.ownCoinType
    @State private var fingerprintText = ""
    @State private var firstAddress = ""
    @State private var pin = ""
    @State private var useBiometric = false
    @State private var saving = false
    @State private var failure: String?
    @State private var confirmingLock = false
    @State private var confirmingDiscard = false

    /// Position in the whole setup wizard; choosing the mode was step 1.
    private var stepNumber: Int {
        switch step {
        case .welcome: return 2
        case .choose: return 3
        case .backup, .restore: return 4
        case .quiz: return 5
        // Restoring has no quiz; choosing the path takes its place after the passphrase.
        case .passphrase: return restoring ? 5 : 6
        case .path: return 6
        case .identity: return 7
        case .pin: return 8
        case .finish: return 9
        }
    }

    private var headerTitle: String {
        switch step {
        case .welcome, .choose: return String(localized: "设置冷钱包")
        default: return restoring ? String(localized: "恢复钱包") : String(localized: "创建钱包")
        }
    }

    private var backAction: (() -> Void)? {
        if saving { return nil }
        switch step {
        // Until the seed is stored the device is not locked, so the other mode can still be picked.
        case .welcome: return modes.isLocked ? nil : { modes.cancelPending() }
        case .choose: return { step = .welcome }
        case .restore: return { restart() }
        // Words already shown must not be silently thrown away.
        case .backup: return { confirmingDiscard = true }
        case .quiz: return { step = .backup }
        case .passphrase: return restoring ? { confirmingDiscard = true } : { step = .backup }
        case .path: return { step = .passphrase }
        case .identity: return restoring ? { step = .path } : { step = .passphrase }
        case .pin: return { step = .identity }
        case .finish: return { step = .pin }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            WizardHeader(title: headerTitle, step: stepNumber, total: WizardSteps.coldTotal, onBack: backAction)
            if step != .welcome && netGuard.blocked {
                BlockedNotice()
            } else {
                content
            }
        }
        .alert("出错了", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: failure ?? "")
        }
        .confirmationDialog(restoring ? String(localized: "放弃已输入的助记词，重新开始？") : String(localized: "放弃这组助记词，重新开始？"), isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("放弃并重新开始", role: .destructive) { restart() }
            Button("继续当前设置", role: .cancel) {}
        } message: {
            Text(restoring ? "已输入的助记词不会保存。重新开始后需要再输入一次。" : "这组助记词还没有保存到本机。放弃后它不会再出现。")
        }
        .confirmationDialog(String(localized: "保存钱包，并把这台设备锁定为冷钱包？"), isPresented: $confirmingLock, titleVisibility: .visible) {
            Button("保存并锁定为冷钱包") { finish() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("锁定后 App 内没有切换入口。要重新选择模式，必须先擦除本机钱包。")
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome:
            WelcomeStep { step = .choose }
        case .choose:
            ChooseStep(network: $session.network) { restore in
                restoring = restore
                if restore { step = .restore } else { generate() }
            }
        case .backup:
            MnemonicPager(words: words) { step = .quiz }
        case .quiz:
            QuizStep(words: words, onPass: { step = .passphrase }, onReview: { step = .backup })
        case .restore:
            RestoreWordsStep { restored, restoredWords in
                entropy = restored
                words = restoredWords
                step = .passphrase
            }
        case .passphrase:
            PassphraseStep { value in
                passphrase = value
                // A wallet created here is always on this app's own path; only an
                // imported phrase may sit on another wallet's.
                if restoring { step = .path } else { computeIdentity() }
            }
        case .path:
            PathStep(entropy: entropy, passphrase: passphrase.bip39PassphraseData, network: session.network,
                     selected: $coinType) { computeIdentity() }
        case .identity:
            IdentityStep(fingerprint: fingerprintText, firstAddress: firstAddress, network: session.network,
                         usesPassphrase: !passphrase.isEmpty, restoring: restoring,
                         coinType: coinType, wordCount: entropy.count * 3 / 4) { step = .pin }
        case .pin:
            PinSetupStep { value in
                pin = value
                step = .finish
            }
        case .finish:
            FinishStep(useBiometric: $useBiometric, saving: saving) {
                // The lock question is only asked when this save is what locks the device.
                if modes.isLocked { finish() } else { confirmingLock = true }
            }
        }
    }

    private func restart() {
        if !entropy.isEmpty { entropy.resetBytes(in: 0..<entropy.count) }
        entropy = Data()
        words = []
        passphrase = ""
        coinType = SeedKernel.ownCoinType
        pin = ""
        fingerprintText = ""
        firstAddress = ""
        step = .choose
    }

    /// A new wallet is 256 bits from the system generator and nothing else. If the
    /// generator fails there is no wallet: no other source is tried.
    private func generate() {
        do {
            var system = Data(count: 32)
            let status = system.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
            guard status == errSecSuccess else {
                system.resetBytes(in: 0..<system.count)
                failure = String(localized: "系统随机数不可用（\(String(status))）。")
                return
            }
            entropy = system
            coinType = SeedKernel.ownCoinType
            words = try SeedKernel.mnemonic(entropy: entropy)
            step = .backup
        } catch {
            failure = error.localizedDescription
        }
    }

    private func computeIdentity() {
        do {
            let vault = try Vault(entropy: entropy, passphrase: passphrase.bip39PassphraseData, network: session.network, coinType: coinType)
            defer { vault.close() }
            fingerprintText = vault.fingerprint
            firstAddress = try vault.address(account: 0, chain: 0, index: 0)
            step = .identity
        } catch {
            failure = error.localizedDescription
        }
    }

    private func finish() {
        saving = true
        let seed = entropy, pinValue = pin, fp = fingerprintText
        let passphraseData = passphrase.bip39PassphraseData
        let biometric = useBiometric, coin = coinType
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try SecureStore.create(entropy: seed, pin: pinValue, fingerprint: fp, usesPassphrase: !passphraseData.isEmpty, coinType: coin)
            }
            DispatchQueue.main.async {
                saving = false
                switch result {
                case .success:
                    // The seed is on the device now: from here on it is a cold device for good.
                    ModeStore.shared.lock(.cold)
                    Storage.removeAll()
                    UserDefaults.standard.set(biometric, forKey: SettingsKey.biometric)
                    words = []
                    passphrase = ""
                    pin = ""
                    session.justSetUp = true
                    session.begin(entropy: seed, passphrase: passphraseData)
                case .failure(let error):
                    failure = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Steps

private struct WelcomeStep: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var netGuard: NetworkGuard
    let onContinue: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("冷钱包").font(.largeTitle.bold())
                Text("这台设备将保管你的种子并离线签名。冷钱包模式下 App 不发起任何网络连接，和热钱包之间只通过二维码交换数据。")
                VStack(alignment: .leading, spacing: 12) {
                    Text("开始之前，请让这台设备保持离线：").font(.headline)
                    Label("打开飞行模式", systemImage: "airplane")
                    Label("在“设置”里关闭 Wi-Fi 和蓝牙（控制中心的开关只是暂时断开）", systemImage: "wifi.slash")
                    Label("建议使用恢复出厂设置后的专用旧 iPhone，只安装本 App，并关闭 App 自动更新", systemImage: "iphone")
                    Label("准备纸和笔，在没有摄像头和旁人的地方操作", systemImage: "pencil.and.outline")
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                Text("iOS 不允许 App 关闭无线电，也读不到飞行模式开关。本 App 只能做到：一旦检测到任何可用网络，就拒绝创建或恢复种子、显示助记词、导出账户和签名。物理隔离要靠你自己。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                HStack {
                    Image(systemName: netGuard.online ? "wifi.exclamationmark" : "checkmark.shield.fill")
                    if netGuard.online {
                        Text("当前状态：检测到网络")
                    } else {
                        Text("当前状态：离线")
                    }
                }
                .font(.headline)
                .foregroundColor(netGuard.online ? .red : .green)
            }
            .padding(24)
        }
        // Pinned, so the button is on screen however long the text above is.
        .safeAreaInset(edge: .bottom) {
            Button("继续", action: onContinue)
                .buttonStyle(BigButtonStyle())
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.bar)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }
}

private struct ChooseStep: View {
    @Binding var network: BSVNetwork
    let onChoose: (_ restore: Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("新建还是恢复？").font(.title.bold())
                if BSVNetwork.selectable.count > 1 {
                    Text("网络（开发者选项）").font(.headline)
                    Picker("网络", selection: $network) {
                        ForEach(BSVNetwork.selectable) { Text(verbatim: $0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Button { onChoose(false) } label: {
                    Label("创建新钱包", systemImage: "plus.circle")
                }
                .buttonStyle(BigButtonStyle())
                Text("用系统安全随机数生成 24 个助记词，由你抄写在纸上保存。")
                    .font(.footnote).foregroundColor(.secondary)
                Button { onChoose(true) } label: {
                    Label("用助记词恢复", systemImage: "arrow.counterclockwise.circle")
                }
                .buttonStyle(BigButtonStyle(color: .indigo))
                Text("输入已有的 12、15、18、21 或 24 个 BIP39 助记词（以及口令，如果设置过）。也可以导入其他钱包的助记词。")
                    .font(.footnote).foregroundColor(.secondary)
            }
            .padding(24)
        }
    }
}

private struct QuizStep: View {
    let words: [String]
    let onPass: () -> Void
    let onReview: () -> Void

    private struct Question {
        let position: Int
        let choices: [String]
    }

    @State private var questions: [Question] = []
    @State private var current = 0
    @State private var wrong = false

    var body: some View {
        VStack(spacing: 18) {
            if wrong {
                Spacer()
                Image(systemName: "xmark.octagon.fill").font(.system(size: 56)).foregroundColor(.red)
                Text("选错了").font(.title.bold())
                Text("请回去对照你的抄写，确认每个词都抄对后再试一次。")
                    .multilineTextAlignment(.center)
                Spacer()
                Button("重新查看助记词", action: onReview).buttonStyle(BigButtonStyle())
            } else if current < questions.count {
                let q = questions[current]
                Text("抽查 \(current + 1) / \(questions.count)")
                    .font(.subheadline).foregroundColor(.secondary)
                Text("第 \(q.position + 1) 个词是？").font(.title.bold())
                Text("看你抄写的纸，不要凭记忆。").font(.footnote).foregroundColor(.secondary)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                    ForEach(q.choices, id: \.self) { choice in
                        Button { answer(choice, for: q) } label: {
                            Text(verbatim: choice)
                                .font(.system(.title3, design: .monospaced).weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 60)
                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
            }
        }
        .padding(24)
        .onAppear(perform: makeQuestions)
    }

    private func makeQuestions() {
        guard questions.isEmpty, !words.isEmpty else { return }
        let positions = Array(words.indices).shuffled().prefix(4).sorted()
        questions = positions.map { p in
            var choices: Set<String> = [words[p]]
            while choices.count < 6 {
                if let w = SeedKernel.wordList.randomElement() { choices.insert(w) }
            }
            return Question(position: p, choices: choices.shuffled())
        }
    }

    private func answer(_ choice: String, for question: Question) {
        guard choice == words[question.position] else {
            wrong = true
            return
        }
        current += 1
        if current == questions.count { onPass() }
    }
}

/// 24-word entry with prefix completion from the BIP39 list.
///
/// The text field holds everything typed so far and the word slots are derived from it.
/// The field is never rewritten while the user types: clearing it after each word loses
/// keystrokes that arrive before the view updates.
private struct RestoreWordsStep: View {
    let onDone: (_ entropy: Data, _ words: [String]) -> Void

    @State private var input = ""
    @State private var problem: String?
    @FocusState private var focused: Bool

    private static let known = Set(SeedKernel.wordList)

    /// Lowercase letter runs of the input, in order.
    private var tokens: [String] {
        input.lowercased().split { !($0.isASCII && $0.isLetter) }.map(String.init)
    }
    /// True while the last token may still be growing (nothing typed after it).
    private var typingLast: Bool {
        guard let last = input.last else { return false }
        return last.isASCII && last.isLetter
    }
    /// The unfinished last token, when it is not yet a word of its own.
    private var partial: String {
        guard typingLast, let last = tokens.last, !Self.known.contains(last) else { return "" }
        return last
    }
    private var suggestions: [String] {
        partial.isEmpty ? [] : Array(SeedKernel.wordList.filter { $0.hasPrefix(partial) }.prefix(8))
    }
    /// Enough to judge the phrase: a full word count, or more words than any BIP39
    /// phrase has (an Electrum seed can have 13).
    private var canValidate: Bool { tokens.count >= 12 && partial.isEmpty }
    private var slots: Int { max(12, min(24, (tokens.count + 2) / 3 * 3)) }

    private func isWrong(_ index: Int) -> Bool {
        let token = tokens[index]
        if Self.known.contains(token) { return false }
        // The word being typed is only wrong once no list word starts with it.
        if index == tokens.count - 1, typingLast { return !SeedKernel.wordList.contains { $0.hasPrefix(token) } }
        return true
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("输入助记词").font(.title.bold())
                Text("按顺序输入 12、15、18、21 或 24 个英文单词。输入前几个字母后点选候选词。")
                    .font(.callout).foregroundColor(.secondary)
                TextField("第 \(min(tokens.count + (typingLast ? 0 : 1), 24)) 个词", text: $input, axis: .vertical)
                    .lineLimit(2...6)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onChangeCompat(of: input) { _ in problem = nil }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { word in
                            Button { finishWord(word) } label: {
                                Text(verbatim: word)
                                    .font(.system(.body, design: .monospaced))
                                    .padding(.vertical, 8).padding(.horizontal, 12)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(minHeight: 40)
                if !partial.isEmpty && suggestions.isEmpty {
                    Text("词表中没有以这些字母开头的词。").font(.footnote).foregroundColor(.red)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(0..<max(slots, tokens.count), id: \.self) { i in
                        HStack(spacing: 4) {
                            Text("\(i + 1)").font(.caption).foregroundColor(.secondary).monospacedDigit()
                                .frame(width: 20, alignment: .trailing)
                            Text(verbatim: i < tokens.count ? tokens[i] : "·")
                                .font(.system(.callout, design: .monospaced))
                                .foregroundColor(i < tokens.count && isWrong(i) ? .red : .primary)
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .textSelection(.disabled)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 6).padding(.horizontal, 6)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundColor(.red)
                }
                HStack(spacing: 12) {
                    Button("删除上一个") {
                        input = tokens.dropLast().map { $0 + " " }.joined()
                    }
                    .buttonStyle(BigButtonStyle(color: .gray))
                    .disabled(tokens.isEmpty)
                    Button("校验并继续", action: validate)
                        .buttonStyle(BigButtonStyle())
                        .disabled(!canValidate)
                }
            }
            .padding(24)
        }
        .scrollDismissesKeyboard(.interactively)
        // The keyboard covers the buttons below the grid, so the main action also
        // sits right above it while typing.
        .safeAreaInset(edge: .bottom) {
            if focused && canValidate {
                Button("校验并继续", action: validate)
                    .buttonStyle(BigButtonStyle())
                    .padding(.horizontal, 24).padding(.vertical, 8)
                    .background(.bar)
            }
        }
        .onAppear { focused = true }
    }

    /// Replaces the word being typed with a suggestion. Only runs on a tap.
    private func finishWord(_ word: String) {
        input = (tokens.dropLast() + [word]).map { $0 + " " }.joined()
    }

    private func validate() {
        let words = tokens
        focused = false
        let phrase = words.joined(separator: " ")
        switch SeedKernel.problem(mnemonic: phrase) {
        case .electrum:
            problem = String(localized: "这是 Electrum / ElectrumSV 格式的种子，不是 BIP39 助记词。当前版本不支持导入这种种子。请在原钱包里把资金转到本 App 新建的钱包。")
        case .count:
            problem = String(localized: "词数不对：现在是 \(words.count) 个词。BIP39 助记词是 12、15、18、21 或 24 个词。")
        case .invalid:
            problem = String(localized: "助记词无效：某个词有误或顺序不对（校验和不匹配）。请逐个核对。如果它来自 ElectrumSV 等不使用 BIP39 的钱包，当前版本不支持导入。")
        case nil:
            do {
                onDone(try SeedKernel.entropy(mnemonic: phrase), words)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

private struct PassphraseStep: View {
    let onContinue: (_ passphrase: String) -> Void

    @State private var enabled = false
    @State private var first = ""
    @State private var second = ""

    private var ready: Bool { !enabled || (!first.isEmpty && first == second) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("BIP39 口令（可选）").font(.title.bold())
                Text("口令是助记词之外的第二因子：同一组助记词配上不同口令会得到完全不同的钱包。恢复已有钱包时，必须输入与当初完全一致的口令。")
                Toggle("使用口令", isOn: $enabled)
                if enabled {
                    SecureField("口令", text: $first)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    SecureField("再输入一次", text: $second)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    if !second.isEmpty && first != second {
                        Text("两次输入不一致。").font(.footnote).foregroundColor(.red)
                    }
                    Label("口令不会保存在本机，每次解锁都要输入。忘记口令等于丢失资金，没有任何找回办法。口令区分大小写和空格。",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundColor(.orange)
                }
                Button("继续") { onContinue(enabled ? first : "") }
                    .buttonStyle(BigButtonStyle())
                    .disabled(!ready)
            }
            .padding(24)
        }
    }
}

private struct IdentityStep: View {
    let fingerprint: String
    let firstAddress: String
    let network: BSVNetwork
    let usesPassphrase: Bool
    let restoring: Bool
    let coinType: Int
    let wordCount: Int
    let onContinue: () -> Void

    private var shouldMigrate: Bool { wordCount < 24 || coinType != SeedKernel.ownCoinType }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("记下主密钥指纹").font(.title.bold())
                FingerprintBadge(value: fingerprint)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                if restoring {
                    Text("请与你当初记录的指纹比对。不一致说明助记词或口令与原钱包不同，请点“返回”重新输入。")
                } else {
                    Text("请把这 8 个字符和助记词抄在一起。以后恢复或输入口令时，指纹一致才说明助记词和口令都没有输错。")
                }
                if usesPassphrase {
                    Label("此指纹对应“助记词 + 口令”的组合。", systemImage: "key.fill")
                        .font(.callout).foregroundColor(.secondary)
                }
                Text("首个收款地址（\(network.title) · m/44'/\(String(coinType))'/0'/0/0）").font(.headline)
                ChunkedAddress(address: firstAddress)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                if restoring {
                    Text("如果你记得原钱包的第一个地址，也可以用它来比对。")
                        .font(.footnote).foregroundColor(.secondary)
                }
                if shouldMigrate { MigrationNotice() }
                Button(restoring ? "一致，继续" : "我已抄下指纹，继续", action: onContinue)
                    .buttonStyle(BigButtonStyle())
            }
            .padding(24)
        }
    }
}

struct PinSetupStep: View {
    let onDone: (_ pin: String) -> Void

    @State private var first: String?
    @State private var message: String?

    var body: some View {
        FitOrScroll {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            if let first {
                PinPad(title: "再输入一次 PIN", message: message) { value in
                    if value == first {
                        onDone(value)
                    } else {
                        self.first = nil
                        message = String(localized: "两次输入不一致，请重新设置。")
                    }
                }
                .id("confirm")
            } else {
                PinPad(title: "设置 6 位 PIN", message: message) { value in
                    if PinSetupStep.isWeak(value) {
                        message = String(localized: "这个 PIN 太容易被猜到，请换一个。")
                    } else {
                        message = nil
                        first = value
                    }
                }
                .id("first")
            }
            Text("PIN 用于解锁本 App。连续输错会被要求等待，等待时间逐次加长，但不会擦除钱包。忘记 PIN 时只能擦除本机钱包，再用助记词恢复。")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
            Spacer(minLength: 0)
        }
        }
    }

    static func isWeak(_ pin: String) -> Bool {
        let d = pin.compactMap(\.wholeNumberValue)
        guard d.count == pin.count, d.count > 1 else { return true }
        let steps = Set(zip(d, d.dropFirst()).map { $1 - $0 })
        // All digits equal, or a straight run up or down.
        return steps == [0] || steps == [1] || steps == [-1]
    }
}

private struct FinishStep: View {
    @Binding var useBiometric: Bool
    let saving: Bool
    let onFinish: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("最后一步").font(.title.bold())
                if Biometrics.available {
                    Toggle("签名前额外验证 \(Biometrics.name)", isOn: $useBiometric)
                    Text("生物识别只是签名前多加的一道检查，不能代替 PIN。")
                        .font(.footnote).foregroundColor(.secondary)
                } else {
                    Text("这台设备没有可用的 Face ID / Touch ID，签名将只由 PIN 保护。")
                        .font(.callout).foregroundColor(.secondary)
                }
                Text("点“完成”后，种子会用 PIN 派生的密钥加密，再由本机安全芯片中的密钥包裹，存入钥匙串。它不会进入 iCloud 或任何备份。")
                    .font(.callout)
                if saving {
                    HStack { ProgressView(); Text("正在加密保存…") }
                }
                Button("完成", action: onFinish)
                    .buttonStyle(BigButtonStyle(color: .green))
                    .disabled(saving)
            }
            .padding(24)
        }
    }
}

/// Shown for a phrase that was not made here: shorter than 24 words, or on another wallet's path.
struct MigrationNotice: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("建议迁移到新金库", systemImage: "arrow.triangle.2.circlepath").font(.headline)
            Text("这组助记词来自其他钱包：它可能在联网设备上生成或显示过，少于 24 词时强度也更低。导入只用来把资金取出来。建议随后在一台专用设备上新建 24 词金库，把全部资金转过去，之后不再使用这组助记词。")
                .font(.footnote)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Restore only: which BIP44 coin type the imported phrase's funds sit under. The hot
/// wallet can look the balances up from the QR code shown here; the choice is made on
/// this device.
private struct PathStep: View {
    let entropy: Data
    let passphrase: Data
    let network: BSVNetwork
    @Binding var selected: Int
    let onContinue: () -> Void

    private struct Candidate: Identifiable {
        let coin: Int
        let firstAddress: String
        var id: Int { coin }
    }

    @State private var candidates: [Candidate] = []
    @State private var probe: Data?
    @State private var showingProbe = false
    @State private var failure: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("选择派生路径").font(.title.bold())
                Text("同一组助记词在不同钱包里会走不同的路径，地址也就不同。本 App 创建的钱包都在第一条；从其他钱包导入的助记词，资金可能在另外两条上。")
                    .font(.callout).foregroundColor(.secondary)
                ForEach(candidates) { candidate in
                    Button { selected = candidate.coin } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(verbatim: "m/44'/\(candidate.coin)'/0'").font(.system(.headline, design: .monospaced))
                                Spacer()
                                Image(systemName: selected == candidate.coin ? "checkmark.circle.fill" : "circle")
                                    .font(.title3).foregroundColor(selected == candidate.coin ? .accentColor : .secondary)
                            }
                            Text(Self.label(candidate.coin)).font(.subheadline).foregroundColor(.secondary)
                            Text("首个地址").font(.caption).foregroundColor(.secondary)
                            ChunkedAddress(address: candidate.firstAddress)
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected == candidate.coin ? Color.accentColor : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundColor(.red)
                }
                if probe != nil {
                    Button { showingProbe = true } label: {
                        Label("不确定？让热钱包查余额", systemImage: "qrcode")
                    }
                    Text("热钱包扫描二维码后，会查询每条路径前若干个地址的余额和使用记录，并告诉你资金在哪一条上。二维码里只有这三个账户的公钥，没有私钥。")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
            .padding(24)
        }
        .safeAreaInset(edge: .bottom) {
            WizardFooter {
                Button("使用这条路径，继续", action: onContinue)
                    .buttonStyle(WizardPrimaryButtonStyle())
                    .disabled(candidates.isEmpty)
            }
        }
        .onAppear(perform: load)
        .sheet(isPresented: $showingProbe) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 14) {
                        Text("在热钱包的初始向导或“设置”里选择“查找资金所在路径”，扫描这个二维码。")
                            .font(.subheadline).foregroundColor(.secondary)
                        if let probe {
                            URDisplayView(type: URType.paths, message: probe)
                        }
                    }
                    .padding()
                }
                .navigationTitle("路径查询")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showingProbe = false } } }
            }
        }
    }

    static func label(_ coin: Int) -> String {
        switch coin {
        case SeedKernel.ownCoinType: return String(localized: "BSV 标准路径（本 App 创建的钱包）")
        case 0: return String(localized: "比特币（BTC）路径，部分早期 BSV 钱包沿用")
        case 145: return String(localized: "比特币现金（BCH）路径，分叉前的钱包沿用")
        default: return ""
        }
    }

    private func load() {
        guard candidates.isEmpty else { return }
        do {
            var found: [Candidate] = []
            for coin in SeedKernel.probeCoinTypes {
                let vault = try Vault(entropy: entropy, passphrase: passphrase, network: network, coinType: coin)
                defer { vault.close() }
                found.append(Candidate(coin: coin, firstAddress: try vault.address(account: 0, chain: 0, index: 0)))
                if probe == nil { probe = try vault.exportPathProbe() }
            }
            candidates = found
        } catch {
            failure = error.localizedDescription
        }
    }
}
