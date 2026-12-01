# ADR: 把解码/磁盘 IO 移出音频回调线程（`ThreadedSource`）

- 状态：**已接受（2026-11-28）**，实现紧随本文件的下一个提交
- 范围：`core/crates/ncm-playback`（桌面 Linux/Windows 后端，`mod backend`）
- 论文式依据：`.pi/plans/audit-rust-core-opt-20261128.md` R2、`.pi/plans/audit-lock-contention-20261128.md` #3
- 任务书：`.pi/plans/TASKS-20261128-next.md` P0-T1

## 1. 现状（已核实的事实，含位置）

| 事实 | 位置 |
|---|---|
| cpal 输出回调**就地**跑整条源链：`MixerSource::next` → `sum_current_sources` → 逐源 `next()` | `rodio-0.23.0/src/mixer.rs:111-130`、`:145` |
| 源的 `next()` 源头是 symphonia `Decoder` → `GrowingFile::read` → `File::read` | `src/lib.rs:783`（`build_growing`）、`:1214`（`Decoder::try_from(file)`） |
| 没新字节时 `GrowingFile::read` 在回调线程里 `sleep(10ms)` 自旋，上限 `stall_limit`（默认 90s） | `src/lib.rs:728-765` |
| EQ 逐样本 `process_sample` 也在同一线程（纯算术，无 IO） | `src/lib.rs:594-599` |
| `Player::clear()` = 置 `to_clear` 后 `sleep_until_end()`，**等回调消费完才返回** | `rodio-0.23.0/src/player.rs:279-283`、`:313-318` |
| `Player::try_seek` 把 `SeekOrder` 交给回调，在 `periodic_access` 闭包里执行 `try_seek`，再等回执 | `rodio-0.23.0/src/player.rs:154-156`、`:238-256` |
| `player.clear()` / `append()` / `set_volume` 全在播放命令线程（`Cmd::Play/Stop/upgrade_to_complete`） | `src/lib.rs:1060`、`:1180`、`:1283` |

结论：弱网/跨境链路边下边播追上下载前沿时，回调线程被 `GrowingFile::read` 挂住 → ①这一段是**真的**
underrun（噼嗒/掉帧）；②`clear()` 卡在 `sleep_until_end()` 里等同一个回调 ⇒ 切歌/暂停/停止看起来"卡住"，
上限就是 `stall_limit` 90s。这不是"慢一点"，是**错误的线程模型**。

## 2. 备选方案

| 方案 | 做法 | 代价 | 判定 |
|---|---|---|---|
| A（现状） | 回调里现场解码 + 读盘 + 自旋等数据 | 0 改动 | 否决：上面的 ①② |
| B（选定） | 专用解码线程 + 有界块通道；回调只做 `pop`，空则出静音 | ~150 行（含测试）、多一条线程 | **采纳** |
| C | 不建线程，`GrowingFile::read` 读空立刻返回静音采样 | 20 行 | 否决：解码（symphonia，mp3/aac 是每帧几十 µs）与磁盘 IO 仍在回调线程，只是不再"等数据"；`clear()` 卡顿缓解但 underrun 根因（解码超出回调预算）没解决 |
| D | 下载线程直接写 ring buffer，回调读 | 需把解码/重采样挪进 `ncm-service` 下载器 | 否决：跨 crate 侵入 provider/缓存层，播放器就再也拿不到 rodio 的解码器（换源/seek/时长语义要重写） |

方案 C 之所以不够：R2 的核心不是"等数据"，而是**回调线程上一律不做阻塞/长耗时工作**。方案 B 把
"解码 + 读盘 + 等下载"三件事整体搬到专用线程。

## 3. 决策（方案 B 的精确语义）

新增 `ThreadedSource<I: Source<Item = Sample> + Send + 'static>`（`src/lib.rs` 的 `mod backend` 内）：

```
线程 A(音频回调)  ThreadedSource::next()  --pop-->  sync_channel(4)  <--send--  线程 B(解码)
                                                                                   Decoder<..> 读盘/解码/等下载
```

- **块**：1024 帧（`1024 * channels` 个样本）一 `Vec<Sample>`，通道容量 4 块 ⇒ 最坏预读 ≈ 93 ms
  （44.1 kHz 立体声）。块内帧对齐（不是"1024 个样本"），保证 `UniformSourceIterator` 的重采样边界不劈帧。
- **`next()` 永不阻塞**：`try_recv` 得到样本；`Empty` ⇒ 返回 `0.0`（静音，混音里中性）；`Disconnected`
  ⇒ `None`（真 EOF，`Done` 源据此减 `sound_count`）。**"暂时没数据"与"播完了"靠通道断开区分**，
  这正是 `GrowingFile` 原来用 `done` + 阻塞做的同一件事，只是等待发生在解码线程。
- **元数据快照**：`channels()` / `sample_rate()` / `total_duration()` 在构造时读一次内层值再转发
  （rodio 的 `UniformSourceIterator::new` 与 `start_source` 只在追加时读一次）。`current_span_len()`
  不转发（默认 `None`，与 `MixerSource` 一致）；`size_hint` 用默认。
- **seek**：
  - 完整文件（`PlaySource::File`、`upgrade_to_complete`）⇒ `try_seek` **转发给解码线程**：
    控制通道发 `Seek{pos, ack}`，解码线程在两次块发送之间处理，`ack` 与数据走**同一条**块通道
    （`Item::Block | Item::SeekDone`），于是"消费侧边排空旧块边等 ack"天然有序、无竞争；
    消费侧等 ack 时继续排空旧块（否则通道满 ⇒ 解码线程发块阻塞 ⇒ 死锁）。
  - 渐进源（`with_seekable(false)`）⇒ **不实现转发**，`try_seek` 立刻返回 `NotSupported`：
    解码线程此刻可能正阻塞在 `GrowingFile::read` 里等下载（最长 `stall_limit`），转过去就是拿回调线程
    去等网络。渐进期的 seek 语义**不变**：仍由现有 `apply_rebuild` + `upgrade_to_complete` 重建解码器
    （P-10 方案 B，已覆盖）。
- **EQ / 淡入留在消费侧**：`EqSource` 与 `FadeIn` 包在 `ThreadedSource` 外层，纯算术（~8 ops/样本），
  不进解码线程 —— 这样 EQ 曲线变更 / 换源淡入的语义与今天完全一致。
- **线程生命周期**：
  - 消费侧 drop（`clear()`/换曲/Stop）⇒ 块通道断开 ⇒ 解码线程的下一次 `send` 失败即退出；
  - 渐进源额外持有 `GrowingFile::wait_for_more` 的 `Arc<AtomicBool>`：drop 时置 `false`，让阻塞中的
    `read` 立刻按 EOF 返回、解码线程退出（否则一次弱网切歌会留下一条最长 90s 的僵尸线程）；
  - 线程命名 `ncm-decode`，panic 不外溢（`JoinHandle` 不保留，进程退出时不 join）。
- **时长**：未知总时长（渐进源）仍为 `None`，`start_source` 继续用 `expected_duration_ms` 兜底，
  换源时改用完整文件的真值 —— 不变。

## 4. 风险与缓解

| 风险 | 严重度 | 缓解 |
|---|---|---|
| 起播多 ~几十 ms 静音（等第一块） | 低 | 1024 帧块 + 构造即开始预读；开播本来有 1ms 瞬时淡入 |
| 通道深度带来的 seek 精度偏移（最多 4 块未播） | 低 | seek 时排空通道（上面 §3 seek 已含）；4 块 = 93 ms，用户不可感 |
| 解码线程 panic ⇒ 该曲静音到 `Disconnected` | 中 | `next()` 遇 `Disconnected` 返回 `None` ⇒ 走 rodio 正常"播完"路径（UI 切下一首），不会挂死 |
| 渐进源 drop 后线程仍阻塞在 `read` | 中 | 已用 `wait_for_more=false` 取消（§3 生命周期） |
| 顺序被破坏（EQ 在解码侧） | — | 不采纳：EQ 留在消费侧 |
| 弱网静音不再是"等数据"而是"吐静音" | 低 | 听感上等价（原来就是 underrun 静音），但现在回调不迟到、按钮不卡 |

**回滚**：`ThreadedSource` 只有一个构造点（`append_source` 的调用方），回滚 = 把
`ThreadedSource::seekable(decoder)` / `ThreadedSource::growing(decoder, flag)` 换回裸 `decoder`，
其余代码不用动；块大小/通道深度是常量，可单独调。

## 5. 验收

1. 现有 27 例 playback 单测保持绿（语义不变的硬证据：growing 阻塞语义、seek 规划、EQ 数学、换源）。
2. 新增单测：
   - `threaded_source_never_reads_on_consumer_thread`：用计数 + 线程记录包装 `Read`，
     断言解码出的每个样本都来自**非**调用线程（直言"`next()` 期间零 `Read`"）；
   - `threaded_source_outputs_silence_instead_of_blocking_when_starved`：解码线程无数据时
     `next()` 立刻返回 `0.0`（不阻塞，< 50 ms）；
   - `threaded_source_seek_forwards_and_discards_stale_blocks`：seek 后立刻读到的样本来自新位置；
   - 渐进源 `try_seek` 立刻 `NotSupported`（不碰解码线程/不等通道）。
3. `bash tools/ci-gates.sh rust-test` + `rust-lint` 全绿（clippy `-D warnings`）。
4. 现场（弱网）：`tc qdisc add dev lo root netem rate 64kbit` 下边下边播切歌/暂停，
   `Cmd::Play`/`Cmd::Stop` 的 `cmd-in → cmd-out` 间隔 < 500 ms（原来是秒级到 90s）；
   30 分钟连播无噼嗒。
