# Apple 开发预览：自己下载、签名和更新

想在自己的设备上试用轻音 MiniNCM？**不需要购买开发者会员，也不用把账号交给项目方。** 个人签名只用于自己的设备，不是永久安装或公开分发。真机登录、钥匙串和音频输出仍待验证。

| 我想用的设备 | 从这里开始 | 需要什么 |
|---|---|---|
| iPhone（iOS 15+），不想编译 | [从自己的 Fork 下载 IPA](#download) → [用 AltStore Classic 安装](#install) | GitHub 账号、Windows 或 Mac、自己的 Apple 账户、数据线 |
| iPhone，不想用第三方签名工具 | [用 Xcode 直接安装](#xcode) | Mac、Xcode、自己的 Apple 账户、数据线 |
| Mac（Apple Silicon，macOS 12+） | [在本机运行](#mac) | Mac 和构建工具；不用 iPhone 签名，也不用每周续签 |

以上是工程的系统版本下限；构建工具和安装工具可能要求更新的系统。只有 iPhone、没有电脑时，这里没有直接安装方案。

<a name="download"></a>

## 1. 从自己的 Fork 下载 IPA

1. 登录 GitHub，打开 [MiniNCM 源码仓库](https://github.com/xuqianhui1001/netease-mini-player)，点右上角 **Fork → Create fork**。已有 Fork 的用户先点 **Sync fork → Update branch**。
2. 确认左上角是 **你的用户名 / netease-mini-player**。打开 **Actions**，首次使用按提示启用工作流。选择 **iOS Personal Build → Run workflow**，保留 `main` 分支，确认运行。**没有任何 Apple 账号或证书输入项。**
3. 等本次运行显示绿色 **✓**。打开该次运行，在底部 **Artifacts** 点 `MiniNCM-ios-unsigned`。解压下载的 ZIP **一次**，得到 `MiniNCM-unsigned.ipa`。不要再解压 IPA，也不要把外层 ZIP 交给签名工具。
4. 在解压出的 IPA 所在目录运行下表命令，与本次运行 **Summary** 中的 SHA-256 对照（忽略大小写）。不一致就停止安装，重新下载。将核对过的 IPA 通过 AirDrop 或自己的文件同步工具存到 iPhone 的「文件」中。

| 电脑 | 校验命令 |
|---|---|
| Windows PowerShell | `Get-FileHash .\MiniNCM-unsigned.ipa -Algorithm SHA256` |
| macOS 终端 | `shasum -a 256 MiniNCM-unsigned.ipa` |

**找不到下载？** 只有你自己的 Fork 手动运行这条工作流才提供下载。主仓的 Releases、Apple CI 和源码 ZIP 都没有 IPA。下载保留 7 天，过期可重新运行；已经保存的 IPA 不会因此失效。公开 Fork 的构建文件[并非私密](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts)，不要往仓库、Actions Secrets 或日志里放个人签名材料。

<a name="install"></a>

## 2. 在自己的电脑上签名，装到 iPhone

下面以第三方工具 **AltStore Classic** 为例，不是 AltStore PAL。使用前请自行确认是否信任该工具；只想用 Apple 工具时请走 [Xcode 路线](#xcode)。

1. 按官方的 [Windows 教程](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows) 或 [Mac 教程](https://faq.altstore.io/altstore-classic/how-to-install-altstore-macos) 安装并启动 AltServer。用数据线连接已解锁的 iPhone，在手机上确认信任自己的电脑。
2. 在电脑的 AltServer 菜单选择 **Install AltStore → 你的 iPhone**，按提示用自己的 Apple 账户完成验证。若提示「不受信任的开发者」，在 iPhone **设置 → 通用 → VPN 与设备管理 → 开发者 App** 下只信任与自己账户匹配的开发者。
3. iOS 16 及以上如提示需要[开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)，在 **设置 → 隐私与安全性 → 开发者模式** 中开启，重启并确认。看不到开关时，先完成设备配对和首次安装尝试。
4. 保持 AltServer 运行、手机连接电脑。在 iPhone 打开 **AltStore Classic → My Apps → ＋**，选择 `MiniNCM-unsigned.ipa`。工具会签名并安装。看到「轻音 MiniNCM」后，从主屏幕打开，确认能进入首页。

### 续签和更新是两件事

- **只续签**：免费账户的开发描述文件通常 **7 天**到期。到期前让手机能连上 AltServer，打开 **My Apps → Refresh All**，确认 MiniNCM 和 AltStore 的剩余天数都已刷新。不用每周重新构建。若 AltStore 也过期了，先用电脑上的 AltServer 重新安装 AltStore，再刷新 MiniNCM。
- **更新版本**：同步 Fork，重新运行工作流，下载并导入新 IPA。沿用同一账户、工具和应用标识（Bundle ID），优先覆盖安装。不要先卸载；卸载或换标识可能导致本地设置、下载记录或登录状态丢失。
- **装不上**：若找不到 AltServer，先改用数据线并检查电脑端是否运行。免费账户通常最多同时启用 3 个此类 App，AltStore 自身也占一个；名额不足时在 [My Apps](https://faq.altstore.io/altstore-classic/your-altstore) 停用不用的 App。切勿安装陌生企业证书或设备管理描述文件。

## 有 Mac，直接从源码运行

先安装完整 Xcode，启动一次并完成组件安装。按 Flutter 的 [iOS](https://docs.flutter.dev/platform-integration/ios/setup) 或 [macOS](https://docs.flutter.dev/platform-integration/macos/setup) 指南配置 Flutter 和 CocoaPods，再用 [rustup](https://rustup.rs/) 安装 Rust stable。项目 CI 使用 Flutter **3.50.1**。终端执行：

```bash
git clone https://github.com/xuqianhui1001/netease-mini-player.git
cd netease-mini-player/ui
flutter doctor -v
flutter pub get
```

以下两条路线都从 `ui/` 目录开始，选一条即可。首次构建会一起编译 Rust 核心，耗时较长。

<a name="xcode"></a>

### iPhone：用 Xcode 的 Personal Team

```bash
rustup target add aarch64-apple-ios
flutter build ios --release --no-codesign
open ios/Runner.xcworkspace
```

1. 第一步构建只是准备工程和依赖，尚未安装。连接并信任 iPhone，在 **Xcode → Settings → Accounts** 添加自己的 Apple 账户。
2. 在左侧选蓝色 **Runner → TARGETS → Runner → Signing & Capabilities**，选择 **Release**，勾选 **Automatically manage signing**，Team 选自己的 **Personal Team**。将 Bundle Identifier 改成自己的唯一值，如 `com.yourname.minincm123`（请替换示例）。不要选 `RunnerTests` 或打开 `.xcodeproj`。
3. 在 **Product → Scheme → Edit Scheme → Run → Info** 把 Build Configuration 改为 **Release**，取消 **Debug executable**。选择自己的 iPhone 而不是模拟器，按 **⌘R**。若系统提示信任或开发者模式，按上文操作。安装后断开电脑，从主屏幕重新打开确认。
4. [免费个人团队](https://developer.apple.com/support/compare-memberships/) 的描述文件通常也在 7 天后到期。续签时用原来的 Team 和 Bundle ID 再按 **⌘R**。个人签名设置只保留在本机，不要提交工程改动。

<a name="mac"></a>

### Mac：在本机运行，不需要 IPA

```bash
flutter build macos --debug
open build/macos/Build/Products/Debug/MiniNCM.app
```

这是本机开发构建，使用 Xcode 的本地签名（Sign to Run Locally），不是 Developer ID 签名或公证的安装包。重新构建后系统可能再次请求钥匙串访问；请先确认是自己刚构建的应用。无需关闭 Gatekeeper 或沙盒。

遇到问题可在 [Issues](https://github.com/xuqianhui1001/netease-mini-player/issues) 提供系统版本、提交号、所选路线、失败步骤和脱敏报错。**不要发送 Apple 账户、密码、验证码、证书、描述文件、设备标识或登录 Cookie。**
