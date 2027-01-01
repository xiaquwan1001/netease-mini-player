# 贡献指南(Contributing)

欢迎 issue / PR。这个项目的取舍很明确:**极简、可长期维护**,所以"少加代码"通常比"多加功能"更受欢迎。

## 开发环境

全部依赖装在用户目录,不碰系统包(见 `tools/env.sh`):

```bash
source tools/env.sh          # JDK 21 / Flutter / Android SDK / Rust
bash tools/build-linux.sh    # Linux bundle
bash tools/build-android.sh  # Android debug APK(按 ABI 分包: x86_64 = 模拟器, arm64-v8a = 真机)
```

细节见 [`docs/README.md`](docs/README.md) 与 [`tools/ci-gates.sh`](tools/ci-gates.sh)。

## 提 PR 前请自测

| 门禁 | 命令 |
|---|---|
| Rust 单测 | `cargo test --manifest-path core/Cargo.toml --workspace --exclude ncm-api-rs` |
| Dart 静态检查 | `cd ui && dart analyze`(0 error / 0 warning) |
| Flutter 单测 | `cd ui && flutter test --exclude-tags network` |
| 多端构建 | `bash tools/build-linux.sh` + `bash tools/build-android.sh`(Windows 只能在 Windows 上编, 见 `.github/workflows/windows.yml`) |
| 真机安装 + 首屏日志 | [安装脚本](tools/install-android.sh) · [设备入口](tools/devui/README.md) |
| 全量门禁(推荐) | `bash tools/ci-gates.sh verify` —— 上面几道 + clippy / 两道格式门 / golden / Kotlin 单测 / `lintDebug` / 五道 checker 一次跑完, 与 CI、发版同源;`bash tools/ci-gates.sh list` 看全部子命令 |

- 真实联网 smoke 打了 `network` 标签(上游风控会抖),本地可跑 `flutter test`,
  CI 默认跳过。
- 格式门已在 `ci-gates.sh`(`cargo fmt --all -- --check` + `dart format --set-exit-if-changed lib test`),
  **只格式化你改过的文件**;请不要整文件重排制造大 diff。

## Apple 平台（开发预览）

`ui/ios` 与 `ui/macos` 复用共享 Flutter UI 与 Rust 核心。个人试用见 [Apple 安装教程](docs/apple-self-sign.md)。[iOS Personal Build](.github/workflows/ios-personal.yml) 仅手动触发，在 Fork 中才提供未签名 IPA 下载；主仓 CI 与 Release 不分发 Apple 安装包。

- Linux 或 macOS：`ruby tools/check-apple-pods.rb`，在含空格和插件符号链接的临时目录运行 Pod 构建脚本，用探针代替编译器。
- macOS + Xcode：
  - `bash tools/ci-gates.sh apple-ffi --required`：分别构建 Apple Silicon、iPhone、arm64 iOS 模拟器的 `libncm_ffi.a`，检查架构与 FRB 导出符号。三个目标分开存放，不能混用设备和模拟器的 arm64 产物。
  - `bash tools/ci-gates.sh apple-host --required ios-device ios-simulator macos`：无签名 Runner 构建并核对 Pod 静态库与 App 二进制的 FRB 链接。
  - `bash tools/ci-gates.sh apple-native --required <ios-simulator|macos>`：运行宿主原生 RunnerTests 并核验本轮 xcresult；默认跳过 `KeychainTests` 系统往返。
  - `bash tools/ci-gates.sh apple-smoke --required <ios-simulator|macos>`：两次冷启动，核对 Rust/FRB 初始化、沙盒写入与设备标识复用。

这些门禁由 [Apple 工作流](.github/workflows/apple.yml) 在同一 SHA 上运行，不读取签名凭据。非 macOS 主机省略 `--required` 会明确跳过原生编译；跳过 Keychain 用例不等于系统 Keychain 或真机验收，真实设备与签名/分发仍按发布就绪门处理。

## 代码约定

- **协议/风控/加解密只用 `core/vendor/ncm-api`**,不要自己重写加密或猜接口;
  需要新接口时先在 `ncm-service` 里包装,并补单测。
- 跨层只传 `ncm-domain` 里可序列化的类型;UI 不直接吃 `serde_json::Value`。
- provider 的外部错误统一转 `ProviderError{kind, retryable, detail}`,UI 按 `kind` 决策。
- **平台差异只允许出现在** `ui/lib/src/playback.dart` 与 `ui/lib/src/platform.dart`。
- 身份纪律:`device_id` 首启生成后永久复用,设备 cookie 必须持久化,禁止每进程随机。
- 不引第三方**平台插件**(原生能力用自建 MethodChannel:`ncm/player` `ncm/auth` `ncm/open` `ncm/share`)。
- 提交信息用 Conventional Commits(`feat(ui): …` / `fix(core): …` / `docs: …`)。

## 不要提交的东西

凭据(`identity.json`、cookie、token)、`key.properties`、keystore、`dist/` 产物、
`screenshots/` 临时走查图。发现凭据泄露请直接开 issue 说明,不要在 PR 里贴。

## 许可

提交即表示你同意以本项目的 **MIT** 许可发布你的贡献;
依赖与第三方组件的许可见 `THIRD_PARTY_NOTICES.md`。
