# 发布准备计划（polish/release-prep）

> 早晨报告写在这里（工作结束时更新）。

## 原则
- 不改工程名、Bundle ID（money.bsv.vault）和 App 名称（尚未确定）。
- 冷钱包不含联网代码（`NWPathMonitor` 只用来检测网络是否存在，不发起连接）。
- 不碰 App Store Connect、Apple 账号、Cloudflare、DNS；不推 `main`，只推本分支并维护一个草稿 PR。
- 只用测试网，不动真实资金。

## 基线（开始时）
- Go 内核：`go vet` 无问题，测试全过；覆盖率 chain 88.5%、ur 90.7%、wallet 82.8%、bind 47.9%。
- Swift：约 8000 行，没有任何单元测试或 UI 测试目标。
- 冷钱包签名检查完整：输入归属、假找零警告、手续费上限、脚本解释器复核签名。

## 待办（按优先级）

### P0 发布阻断项
- [x] A1 隐私清单 `PrivacyInfo.xcprivacy`：UserDefaults（CA92.1）；内核静态链接的 stat/fstat/lstat/fstatat（文件时间戳，C617.1）和 mach_absolute_time（开机时间，35F9.1）。
- [x] A2 冷钱包无联网代码的自动检查（脚本 + CI），防止以后误引入。
- [ ] A3 Swift 单元测试目标 VaultTests：数据源解析（URLProtocol 桩）、批量查询、同步引擎、格式化、UR 粘贴导入、模式存储。
- [ ] A4 UI 测试目标 VaultUITests：冷钱包新建、恢复、热钱包导入的完整流程，可在模拟器无人值守运行。
- [ ] A5 测试网端到端：热钱包构造 → 冷钱包审核签名 → 热钱包广播 → 入金核验，转给自己。
- [ ] A6 App 审核说明（Review Notes）：两台设备的用法、冷模式在审核设备上为何拒绝工作、如何只用热模式体验；这是被拒风险最大的一项。

### P1 测试加深
- [ ] B1 内核 bind 包覆盖率（47.9%）补到 80% 以上：所有导出函数的错误路径。
- [ ] B2 内核模糊测试：签名请求、UR 解码、账户导入对任意输入不崩溃。
- [ ] B3 同步引擎改用批量查询（地址多时从分钟级降到秒级），并加测试。
- [ ] B4 GitHub Actions CI：Go 测试 + 构建内核 + xcodebuild 构建与单元测试。

### P2 UI/UX 打磨
- [ ] C1 已知布局问题：17e 上模式选择页底部说明被按钮遮住；18 Pro Max 上路径选择页"继续"在首屏以下。
- [ ] C2 深色模式全流程检查。
- [ ] C3 最大字号（Dynamic Type）全流程检查。
- [ ] C4 VoiceOver：二维码、图标按钮、金额的无障碍标签。
- [ ] C5 文案统一审读（中英），错误信息可读、可操作。
- [ ] C6 最小屏（iPhone SE 尺寸）检查。

### P3 上架材料
- [ ] D1 App Store 文案（中英）：名称占位、副标题、描述、关键词、推广文本、更新说明。
- [ ] D2 截图：6.9 寸，中英各一套，冷热两种模式。
- [ ] D3 网站加支持页 `/support/`（App Store 必填的支持网址），隐私政策核对。
- [ ] D4 出口合规（ITSAppUsesNonExemptEncryption）与加密钱包审核条款（3.1.5(b)）核对，写成决策说明。
- [ ] D5 版本号与发布清单（1.0.0、构建号、归档步骤）。

## 进度日志
- A1 隐私清单：新增 `App/PrivacyInfo.xcprivacy`，声明 UserDefaults、文件时间戳、开机时间三类 API 及理由；Release 构建确认已打包进 App。
- A2 离线检查：新增 `scripts/check-offline.sh`，扫描 ColdVault/Shared/App 里的联网 API 和内核的 net 依赖；当前通过，人为插入 URLSession 能被拦下。CI 接入见 B4。
