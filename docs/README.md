# 文档索引（公开仓）

> 公开仓只保留**对外成品**内容：源码、构建/CI 脚本、发布说明与展示素材。
> 内部开发生产资料（进度总账、待办/派发、审计与归档、测试记录、内部开发手册、项目记忆）
> 已移到私有仓管理，不随公开仓分发。

## 公开文档与素材

| 路径 | 用途 |
|---|---|
| [../README.md](../README.md) / [../README.en.md](../README.en.md) | 项目说明（中 / 英） |
| [apple-self-sign.md](apple-self-sign.md) | iPhone 个人构建、签名、续签与 Mac 本机运行 |
| [../CONTRIBUTING.md](../CONTRIBUTING.md) | 贡献与自测门禁 |
| [../THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) | 第三方组件与许可 |
| [images/](images/) | README 截图与分享卡片 |
| [images/showcase/README.md](images/showcase/README.md) | App 实时运行截图样例合集（手机 20 张 + 桌面 1 张，带文件映射） |
| [../packaging/](../packaging/) | Linux / Windows 打包脚本 |
| [../tools/devui/README.md](../tools/devui/README.md) | headless 设备自动化辅助脚本 |

## 说明

- 构建、测试与发版门禁的实现集中在 [`../tools/ci-gates.sh`](../tools/ci-gates.sh)（`bash tools/ci-gates.sh list` 看全部子命令）。
- 接口覆盖现值用 `bash tools/api-coverage.sh` 现算，不在文档里抄第二份数字。
- Apple iOS/macOS 当前为开发预览，由 [`.github/workflows/apple.yml`](../.github/workflows/apple.yml) 验证无签名构建、原生测试与冷启动，不产出签名发行包。
