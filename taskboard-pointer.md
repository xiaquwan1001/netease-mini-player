# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=3 archived=1 ready=0 doing=0 blocked=0 overdue=0 stale=0
- 状态：done=3

## 待领取（ready，按 priority/level/seq）
- （无）

## 进行中 / 阻塞
- （无）

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261227-b658a4 [p1] done 2026-12-27T12:09:03.429Z 收口验收：合并 cred-sync + desktop-webview 两条 lane 并跑全量门禁 — 两条 lane 已合并入 main（b4fd032 cred-sync、48f0d56 desktop-webview，5cba843 格式修正）；去重 session_web_cookie（保留 …
- t-20261227-f96b4b [p1] done · UNVERIFIED 2026-12-27T11:47:42.470Z 桌面 WebView 宿主：内嵌官方登录页(短信/易盾/扫码) + 年度报告共享当前账号 — Linux 内嵌 WebKitGTK WebView 登录页与年度报告 H5 已实现并本地构建/冒烟通过；Windows WebView2 本机未构建(需 windows-latest CI 验证)
- t-20261227-e25221 [p1] done 2026-12-27T11:33:27.526Z 凭据同步专项：Rust 单一事实源 + Android WebView cookie 投影 + 凭据落盘去掉 Dart 异步 hop — 问题1根治：Rust 单一事实源(session_web_cookie/auth_epoch) + Android 主密钥单文件 AES-256-GCM 后端(旧 *.bin 迁移) + Kotli…
<!-- END generated:taskboard-pointer -->
