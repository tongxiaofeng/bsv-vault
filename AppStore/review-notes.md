# App Review notes

Paste the section below into App Store Connect → App Review Information → Notes.
No sign-in is needed, so leave the demo account fields empty.

---

BSV Vault is a self-custody wallet for BSV (Bitcoin SV) designed for two iPhones:

- Cold wallet: creates and holds the keys, and works only while the device is fully offline. It refuses to create or show the recovery phrase, export an account or sign while any network (Wi-Fi, cellular, Bluetooth tethering) is available; a red banner explains this. This is the app's main safety feature, not a malfunction.
- Hot wallet: holds only a public key (watch-only). It shows balances, creates receive addresses and builds unsigned transactions, and broadcasts transactions the cold wallet signed.

The two devices exchange data only by scanning QR codes from each other's screens. There is no server, account or sign-in, and no data is collected.

How to test with one device: https://bsv.money/review/
- Hot wallet: choose "Hot Wallet · Online" and scan the demo QR code on that page (a watch-only demo account with no funds).
- Cold wallet: turn on Airplane Mode, turn off Wi-Fi and Bluetooth in Control Center, then choose "Cold Wallet · Offline" and "Create a New Wallet".
Each install keeps the mode chosen at setup; to try the other mode, delete and reinstall the app and choose "Erase Wallet and Start Over".

Guideline 3.1.5(b): the app is a wallet for storing virtual currency, offered by an organization (Novolink). It does not mine, exchange or sell cryptocurrency, and has no in-app purchases.

Network use (hot wallet only): public blockchain data from WhatsOnChain (api.whatsonchain.com) over HTTPS, queried one address at a time, and broadcasting signed transactions there.

Encryption: the app encrypts data only with what iOS provides (CryptoKit AES-GCM, Keychain, Secure Enclave, HTTPS through URLSession); otherwise it uses cryptography for digital signatures of blockchain transactions.

Source code (MIT): https://github.com/tongxiaofeng/bsv-vault

---

## Export compliance (for the owner, not for the notes)

`ITSAppUsesNonExemptEncryption` is `NO` in `project.yml`. Basis:
- Data at rest: CryptoKit AES-GCM and Secure Enclave key wrapping, both part of iOS.
- Network: HTTPS through URLSession, part of iOS. The cold wallet has no network code.
- The Go kernel signs transactions (ECDSA) and hashes; signing is not covered by encryption export rules. The go-sdk links an AES-GCM package (for its ECIES helpers), which the kernel never calls.
If App Store Connect asks, the answer is: uses encryption, but only exempt encryption (OS-provided, authentication and signing).
