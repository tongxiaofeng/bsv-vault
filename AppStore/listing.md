# App Store listing

Draft copy for App Store Connect. The app name is not decided yet; "BSV 金库 / BSV Vault"
below is the current working name, matching the display name in `InfoPlist.strings`.
Character limits are Apple's; counts were checked with `scripts/check-listing.py`.

Common fields:
- Primary category: Finance. Secondary: Utilities.
- Age rating: 4+ (no objectionable content; the questionnaire has no item for wallets that do not trade).
- Price: free, no in-app purchases.
- Support URL: https://bsv.money/support/
- Marketing URL: https://bsv.money/
- Privacy policy URL: https://bsv.money/privacy/
- App Privacy ("nutrition label"): Data Not Collected.
- Copyright: 2026 Novolink

---

## 简体中文 (zh-Hans)

**名称**（≤30）
BSV 金库

**副标题**（≤30）
离线冷钱包，二维码签名

**推广文本**（≤170，可随时修改，无需审核）
把私钥放进一台永不联网的旧 iPhone。热钱包看余额、构造交易，冷钱包逐项核对后签名，两台设备之间只用二维码传递，全程开源。

**关键词**（≤100 字节，逗号分隔，不重复名称中的词）
BSV,比特币,冷钱包,离线签名,助记词,硬件钱包,自托管,二维码,数字货币,私钥

**描述**（≤4000）
BSV 金库是一个自托管的 BSV 钱包，把一部手机变成离线冷钱包，把另一部手机变成只读的热钱包。

两台设备，各司其职
• 冷钱包：生成并保管 24 个助记词，审核并签名交易。只在完全离线时工作：检测到 Wi-Fi、蜂窝或任何网络连接时，助记词、导出和签名都会停用。
• 热钱包：只持有账户公钥，查看余额、生成收款地址、构造待签名的交易并广播。永远接触不到私钥。

只用二维码交换数据
两台设备之间没有网络、蓝牙或数据线。待签名的交易、签名结果、账户公钥都通过屏幕上的二维码传递，较大的内容用动画二维码，漏扫几帧也能拼完整。

签名前逐项核对
冷钱包会把每一个收款地址、金额、找零地址和手续费显示出来，并自行验证找零确实属于你的钱包、手续费没有超过上限。长按才能签名。

离线也能核验入金
热钱包把区块头和默克尔证明打包成二维码，冷钱包用自带的工作量检查点逐块验证，不必相信热钱包或任何服务器，就能确认一笔入金已被区块确认。

安全设计
• 种子用 PIN 派生的密钥加密，再由安全隔区中的密钥包裹，存入仅限本设备的钥匙串，不进 iCloud，不进备份。
• 可选 BIP39 口令，口令不保存在设备上。
• 可导入其他钱包的 12–24 词助记词，支持 BSV、BTC、BCH 三种派生路径，用于把资金转到新的金库。
• 没有服务器，没有账号，不收集任何数据，没有广告和统计。

开源
完整源代码以 MIT 许可证发布在 GitHub：github.com/tongxiaofeng/bsv-vault

使用前请注意：助记词是找回资金的唯一方式。请用纸笔抄写并妥善保管；丢失助记词，任何人都无法帮你找回资金。

**本版本新内容**（首版可留空；示例）
首个版本。

---

## English (en-US)

**Name** (≤30)
BSV Vault

**Subtitle** (≤30)
Offline keys, QR-code signing

**Promotional text** (≤170, editable any time without review)
Keep your keys on an old iPhone that never goes online. The hot wallet tracks balances and builds transactions; the cold wallet checks and signs. Only QR codes cross.

**Keywords** (≤100 bytes, comma separated, no words from the name)
bitcoin,sv,cold,storage,offline,signing,seed,phrase,self-custody,hardware,wallet,qr,spv,crypto

**Description** (≤4000)
BSV Vault is a self-custody wallet for BSV. It turns one iPhone into an offline cold wallet and another into a watch-only hot wallet.

Two devices, two jobs
• Cold wallet: creates and holds the 24-word recovery phrase, and reviews and signs transactions. It works only while fully offline: when Wi-Fi, cellular or any network is available, showing the phrase, exporting and signing are disabled.
• Hot wallet: holds only the account's public key. It shows balances, creates receive addresses, builds unsigned transactions and broadcasts them. It never sees a private key.

Data moves only by QR code
There is no network, Bluetooth or cable between the two devices. Sign requests, signatures and account keys pass as QR codes on screen; larger ones as animated QR codes that survive missed frames.

Check everything before you sign
The cold wallet shows every recipient address, amount, change address and fee, verifies on its own that the change goes back to your wallet and that the fee is within limits, and signs only when you hold the button.

Verify deposits offline
The hot wallet packs block headers and Merkle proofs into QR codes. The cold wallet checks them block by block against its built-in proof-of-work checkpoint, so it can confirm a deposit without trusting the hot wallet or any server.

Built for safety
• The seed is encrypted with a key derived from your PIN, wrapped by a key in the Secure Enclave, and kept in a this-device-only Keychain item, never in iCloud or backups.
• Optional BIP39 passphrase, never stored on the device.
• Import a 12–24 word phrase from another wallet on the BSV, BTC or BCH path, to move the funds into a new vault.
• No server, no account, no data collection, no ads or analytics.

Open source
The full source code is on GitHub under the MIT license: github.com/tongxiaofeng/bsv-vault

Before you start: the recovery phrase is the only way to recover your funds. Write it down on paper and keep it safe; if it is lost, no one can recover the funds for you.

**What's New** (example for 1.0)
First release.
