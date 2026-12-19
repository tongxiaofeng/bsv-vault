import Combine
import SwiftUI

/// Runs a PIN check off the main thread and reports on the main thread.
func checkPIN(_ pin: String, completion: @escaping (Result<Data, Error>) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
        let result = Result { try SecureStore.unlock(pin: pin) }
        DispatchQueue.main.async { completion(result) }
    }
}

struct UnlockView: View {
    @EnvironmentObject private var session: Session

    private enum Stage { case pin, verifying, passphrase }

    @State private var stage = Stage.pin
    @State private var message: String?
    @State private var lockSeconds = SecureStore.lockoutRemaining()
    @State private var pendingEntropy = Data()
    @State private var passphrase = ""
    @State private var confirmWipe = false

    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        FitOrScroll {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            Image(systemName: "lock.shield.fill").font(.system(size: 44)).foregroundColor(.accentColor)
            if !session.fingerprint.isEmpty {
                Text("钱包指纹 \(session.fingerprint.uppercased())")
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            switch stage {
            case .pin, .verifying:
                PinPad(title: "输入 PIN 解锁", message: statusText, disabled: stage == .verifying || lockSeconds > 0) { pin in
                    submit(pin)
                }
                if stage == .verifying { ProgressView() }
            case .passphrase:
                passphraseForm
            }
            Spacer(minLength: 0)
            Button("忘记 PIN？擦除本机钱包", role: .destructive) { confirmWipe = true }
                .font(.footnote)
                .padding(.bottom, 12)
        }
        }
        .onReceive(tick) { _ in
            if lockSeconds > 0 || stage == .pin { lockSeconds = SecureStore.lockoutRemaining() }
        }
        .onDisappear(perform: clearPending)
        .confirmationDialog("擦除本机钱包？", isPresented: $confirmWipe, titleVisibility: .visible) {
            Button("擦除（只能用助记词恢复）", role: .destructive) { session.wipe() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("种子、账户名称和核验记录都会从这台设备删除。没有助记词备份（以及口令）就无法找回资金。")
        }
    }

    private var statusText: String? {
        if lockSeconds > 0 { return String(localized: "错误次数过多，请在 \(SecureStore.format(seconds: lockSeconds)) 后重试。") }
        return message
    }

    private var passphraseForm: some View {
        VStack(spacing: 14) {
            Text("输入 BIP39 口令").font(.title2.bold())
            Text("这个钱包使用了口令。口令不保存在本机，每次解锁都需要输入。")
                .font(.callout).foregroundColor(.secondary).multilineTextAlignment(.center)
            SecureField("口令", text: $passphrase)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .submitLabel(.done)
                .onSubmit(submitPassphrase)
            if let message {
                Text(verbatim: message).font(.callout).foregroundColor(.red).multilineTextAlignment(.center)
            }
            Button("解锁", action: submitPassphrase)
                .buttonStyle(BigButtonStyle())
                .disabled(passphrase.isEmpty)
            Button("取消") {
                clearPending()
                message = nil
                stage = .pin
            }
        }
        .padding(.horizontal, 32)
    }

    private func submit(_ pin: String) {
        stage = .verifying
        message = nil
        checkPIN(pin) { result in
            switch result {
            case .success(let entropy):
                if session.usesPassphrase {
                    pendingEntropy = entropy
                    stage = .passphrase
                } else {
                    session.begin(entropy: entropy, passphrase: Data())
                }
            case .failure(let error):
                message = error.localizedDescription
                lockSeconds = SecureStore.lockoutRemaining()
                stage = .pin
            }
        }
    }

    private func submitPassphrase() {
        guard !passphrase.isEmpty else { return }
        let data = passphrase.bip39PassphraseData
        do {
            let vault = try Vault(entropy: pendingEntropy, passphrase: data, network: session.network, coinType: session.coinType)
            let fp = vault.fingerprint
            vault.close()
            guard fp == session.fingerprint else {
                // The fingerprint stored at setup pins the seed + passphrase pair.
                message = String(localized: "口令不正确：得到的指纹是 \(fp.uppercased())，与本钱包不符。")
                passphrase = ""
                return
            }
            let entropy = pendingEntropy
            clearPending()
            session.begin(entropy: entropy, passphrase: data)
        } catch {
            message = error.localizedDescription
        }
    }

    private func clearPending() {
        if !pendingEntropy.isEmpty { pendingEntropy.resetBytes(in: 0..<pendingEntropy.count) }
        pendingEntropy = Data()
        passphrase = ""
    }
}
