# C5 测量：「我喜欢的音乐」进页的真实成本（2026-11-29，只读评估）

> 2026-12-09 校订: 下文路径按迁后位置书写（`ncm-service` 的 `netease` 模块 2026-11 已拆到 `content/netease/`, 评论/社区在 `social/`）, 行号仍是当时的读数。

- 基线：HEAD `03add3b`（v0.44.0），测量前后工作区都干净（`git status --porcelain` 空）。
- 任务来源：`.pi/plans/audit-cache-2-20261128.md` §C5（"曲目层无缓存、非白名单端点零单飞"，标注为**可疑，先数再改**）。
- 本轮只做测量：**不改产品代码**，临时用例 `core/crates/ncm-service/src/content/netease/tests/liked_measure_tmp.rs` 测完已删除（复现代码见文末附录）。

## 1. 复现方式（命令 + 用例出处）

临时用例复用 `tests/cloud.rs` 的假 HTTP 思路，但**按路径分派**（`CountingHttp` 只回同一份 body，这里要三种响应）：

| 路径 | 响应 |
|---|---|
| `/weapi/user/playlist` | 歌单列表，含 `specialType=5` 的「我喜欢的音乐」 |
| `/eapi/v6/playlist/detail` | `playlist.trackIds[]`（`s=8` 的真实形状：`{"id","v","at","alg"}`） |
| `/weapi/v3/song/detail` | `songs[]` + `privileges[]`（每首 ~1.4KB，字段取自真实响应） |
| `/eapi/song/like/get` | `{"code":200,"ids":[...]}`（FFI 回落链的 likelist） |

复现行（临时文件落地后）：

```
# 1) 把附录代码存成 core/crates/ncm-service/src/content/netease/tests/liked_measure_tmp.rs
# 2) 在 core/crates/ncm-service/src/content/netease/tests/mod.rs 里加一行 mod liked_measure_tmp;
source tools/env.sh && cd core && cargo test -p ncm-service liked_measure_tmp -- --nocapture --test-threads=1
# 3) 测完删文件并撤掉 mod 行；笔记里的数字全部来自这次输出
```

字节口径：**假服务实际回包的 body 长度**（`text.len()`，每个请求一条记录），按路径汇总。真实 body 与本构造的差异只在于可选字段多少，量级一致（见 §5 校准）。

## 2. 测量结果

调用链 = `NeteaseProvider::liked_songs_ordered`（`netease/song.rs:562-633`），即 `ui` 侧 `rust.likedSongs()` → `ncm-ffi/src/api/library.rs:52`。

| 场景 | 上游请求总数 | 其中 `user/playlist` | 其中 `playlist_detail(s=8)` | 其中 `song_detail` | 总字节 | 折合 |
|---|---|---|---|---|---|---|
| 500 首，首次进页 | **3** | 1（262 B） | 1（26,226 B） | **1 次 × 500 首**（701,037 B） | 727,525 B | **0.69 MiB** |
| 1000 首，首次进页 | **4** | 1（263 B） | 1（52,227 B） | **2 次 × 500 首**（1,402,074 B） | 1,454,564 B | **1.39 MiB** |
| 1000 首，同会话连进两次页 | **5** | **2** | 1（命中缓存） | **4 次**（2,804,148 B） | 2,856,901 B | **2.72 MiB** |
| 1000 首，两个入口**并发**打开 | **7** | **2** | 1 | **4 次**（2,804,148 B） | 2,856,901 B | **2.72 MiB** |
| 回落链：`liked_ids` + 分块 `songs_detail`（1000 首） | **3** | — | — | 2 次（1,402,074 B）＋ likelist 9,044 B | 1,411,118 B | 1.35 MiB |

要点（都能从上表直接读出来）：

1. **`song_detail` 是全部成本**：1000 首 = 2 次请求 / 1.4 MB，占进页流量 96%（1.34/1.39 MiB）。
2. **每 500 首一块，块大小写死在 `song.rs:612` 的 `ids.chunks(500)`**；500 首 = 1 次，1000 首 = 2 次，2000 首 = 4 次（线性）。
3. **`playlist_detail(s=8)` 已命中缓存**（第二次进页 0 请求）——上一轮 P1-3 有效，trackIds 层不用再动。
4. **`user/playlist`（= `liked_playlist_id`，`playlist.rs:436-456`）完全没缓存**：每进一次页就重打一次（表里"连进两次 / 并发"各 2 次）。它很小（~260 B），但同样吃风控计数，而且**没有任何单飞**。
5. **没有曲目层缓存，也没有单飞**：同一会话连进两次 = `song_detail` 打 4 次；两个入口并发打开 = 同样 4 次（`read_cache.rs:571-574` 对非白名单端点直接 `load().await`，绕开 inflight 机制）。1000 首时一次"进页 + 返回 + 再进"就是 2.7 MiB。
6. 回落链（`liked_songs_ordered` 返回空/报错时走 `library.rs:53-85`）比主链**少一个 detail 请求**（它用 likelist 拿 ids），只是 likelist 9 KB 的代价 —— 顺带说明：主链为什么不也用 likelist？因为 liked 页要"按收藏时间排序"，`at` 只有 `playlist_detail` 给。

## 3. 现状事实（改之前必须知道的约束）

| 事实 | 位置 |
|---|---|
| `liked_songs_ordered` 的 trackIds 走 `get_or_load(PLAYLIST_DETAIL, s=8)`，**曲目详情直连上游**，注释写明原因：body 带按账号算的 `privileges` | `netease/song.rs:562-633`（`:614-616` 那段注释） |
| 非白名单端点在 `get_or_load` 里**直接 passthrough**：不 store、不 inflight ⇒ 无缓存 + 无单飞 | `read_cache.rs:571-574` |
| `set_like` 已经会 `invalidate(PLAYLIST_DETAIL)`（C1 已落地）⇒ 将来加 liked 曲目层缓存**有现成的失效点** | `netease/song.rs:347` |
| `update_session` 已经整体 `cache.clear()`（切号纪律） | `netease/mod.rs:156-171` |
| `ReadCache` 已有按端点 TTL（`ttl_for`）与 `invalidate` | `read_cache.rs:76-85`、`:383-385`、`:420-455` |
| 同一请求被两处 UI 各打一次：`mine_view` 与「我喜欢的音乐」详情页 | `ui/lib/src/mine/mine_view.dart:213`、`ui/lib/src/detail/playlist_detail_page.dart:283` |
| 纪律上明确写了「不给 `song_detail` 加 `read_cache`」（body 带账号 privileges，key 无 uid ⇒ 切号串号） | `audit-cache-2-20261128.md` §4 第 2 条 |

## 4. 两个方案：改什么 / 收益 / 风险

### 方案 A：非白名单端点的**单飞**（只合并并发，不缓存结果）

**改什么**（≈25 行 + 1 个用例）

1. `ReadCache` 加一个"只合并、不落池"的入口，复用现成的 `inflight_lock` + `InflightGuard` + `failure()` 机制：
   ```rust
   /// 仅合并并发(不判白名单、不 store): 不跨请求留任何结果, 因此不涉账号/uid 语义。
   pub async fn coalesce<F, Fut>(&self, key: &str, load: F) -> ProviderResult<Arc<Value>>
   ```
   实现 = 把 `get_or_load` 里 `is_cacheable` 早退那一段换成"走 inflight、跳过 get/store"，其余（同代失败共享、取消不摘 leader）照抄，避免第二套并发语义。
2. `songs_detail`（`song.rs:371-384`）与 `liked_playlist_id`（`playlist.rs:436-456`）各包一层 `coalesce`，key 用 `md5(ids)`（或 ids 串本身，几 KB 做 key 无妨）；`song_detail` 的实际打点也要挪进 `coalesce` 的 load 闭包里，别只包外壳。
3. 对 `liked_songs_ordered` 的 **chunk 级** 合并即可（块是确定的 500 首游程，两路并发天然同 key）。

**收益（实测口径换算）**：并发打开两个入口 7 请求 / 2.72 MiB → **4 请求 / 1.39 MiB**（省 1.33 MiB + 2 次风控计数）。**顺序进入（返回再进）不受益**，因为单飞只合并"同时在飞"的请求。

**风险**：低。不存任何结果 ⇒ 切号串号、`privileges` 账号绑定、TTL 全都不涉。唯一要守的是"别让 key 把不同请求混在一起"（用完整 ids 串或 md5，不要用 `ids.len()` 之类）。
**代价**：多一份"另一条缓存旁路"的认知负担，将来有人误以为它缓存了结果 → 注释必须写死"不 store"。

### 方案 B：liked 曲目层的**进程内账号键缓存**

**改什么**（≈40 行 + 3 个用例）

1. `NeteaseProvider` 加字段 `liked_tracks: RwLock<Option<(u64 /*uid*/, Instant, Arc<Vec<Song>>)>>`（或更小：`HashMap<u64 /*chunk 起点*/, Arc<Vec<Song>>>`）。
2. 命中条件 = `uid 相同 && 未过期`（TTL 建议 **60s**，与 `read_cache` 的 300s 脱钩；liked 列表的变更只来自用户自己的红心/加歌）。
3. 失效点（**必须三处都接，缺一处就是串号/bug**）：
   - `set_like` 成功（`song.rs:346-363`，现在已经在 `invalidate(PLAYLIST_DETAIL)`，同一处加一行）；
   - `update_session`（`netease/mod.rs:156-171`，切号/登录/登出）；
   - 同上，`playlist_tracks_add/remove` 若允许写 liked 歌单 id（当前 UI 走 `set_like`，但 provider 面允许）。
4. **不要**塞进 `read_cache`（纪律已写明原因）；也不要存 `Value` body 而要存 `Vec<Song>`（跳过重复 parse：1000 首 body 1.4 MB → DTO 之后 body 就可以丢）。

**收益**：1000 首场景"进页 → 返回 → 再进"从 5 请求 / 2.72 MiB 降到 **3 请求 / 1.39 MiB**（第二次全 0）；若用户 1 分钟内来回切页 3 次，从 9 请求降到 3 请求。

**风险（中）**：
- **切号串号**：key 必须含 uid，且 `update_session` 必须清（否则 A→B→A 的快速切号能看到上一个账号的 liked 列表）。这一条是纪律红线，用例必须守。
- **账号绑定 `privileges`**：`liked_songs_ordered` 的 `parse_song_with` 用响应里的 `privileges` 决定 `playable`（`netease/parse.rs:99-142`）。缓存的是**解析后的 `Song`**（含 `playable`），所以同一 uid 内复用是安全的；一旦 uid 判错就是"VIP 曲显示可播 / 灰歌显示可播"这类用户可见错误。
- **写后不一致窗口**：`set_like` 之外还有别的途径改 liked（网页端/手机端在其他设备红心）。60s TTL 就是这个窗口的上界，可接受（现在的 `playlist_detail` 300s 更差）。
- **内存**：1000 首 DTO 约 1–2 MB 常驻，得算进 Rust 侧内存预算（当前 `ReadCache` 24MB 之外新增的一份）。

### 方案 C（"不改"的代价）

按实测：1000 首用户
- 每**进一次页**：**4 请求 / 1.39 MiB**（500 首：3 请求 / 0.69 MiB）。
- 「我的」页与「我喜欢的音乐」详情页**同会话各进一次**：5 请求 / **2.72 MiB**；两个入口并发（冷启首屏常见）同样 2.72 MiB，且**没有单飞 ⇒ 4 次 `song_detail` 同时压在风控计数上**。
- 每天开关 App 3 次、每次来回翻一次 liked：~8 MiB/天、~12 次 `song_detail`/天。移动网络下这是"能看见的流量"，跨境/弱网下是 2–4 秒的列表白屏。

## 5. 字节校准（为什么这个数字可信）

- 假 body 每首 = 701,037 / 500 ≈ **1,402 B**（song ~1.0KB + privilege ~0.4KB，字段取自真实 `/api/v3/song/detail`）。
- 与审计 §C5 里"每块 ~0.5–1MB"独立估算**同一量级**；真实响应把 `fee/privilege` 的可选分支写全时会略大（+5–20%），所以本文数字按**下限**读。
- `playlist_detail(s=8)` 1000 首 52 KB（~52 B/trackId 含 `"id","v","at","alg"` + 标点），与"response 里只有 trackIds 数组"这一事实自洽。

## 6. 结论与建议（给决策）

1. **先做方案 A（单飞，25 行，风险 0）**：它把"两个入口并发"这一最常见场景的 `song_detail` 从 4 次压到 2 次、流量省 1.33 MiB，且不引入任何账号维度状态。顺带把 `liked_playlist_id`（`user/playlist`）也包进去，省掉每次进页的白打一次。
2. **方案 B 视"进页频率"再定**：实测已经证明**顺序重进不省**是 C5 的主要成本（2.72 MiB 里 1.33 MiB 来自第二次进页），所以 B 的收益完全取决于用户是否在 60s 内重复进页 —— 代码看不出来，需要现场（`adb logcat` 里 FFI 调用计数或 `CountingHttp` 式打点上线一轮）确认。**不要在没测到这个频率之前做 B**。
3. **不建议**：给 `song_detail` 加 `read_cache`（纪律禁止，切号串号）；把 `s=8` detail 的 body 缓存后再 parse（body 1.4MB 与 DTO 1.5MB 双份内存，省的是 CPU 不是流量）。
4. 落地顺序：A（单飞）→ 现场计数 → 有据再加 B。二者的判据见 §7。

## 7. 若开单，判据（沿用现成 `CountingHttp` + 临时用例的数字当基准）

方案 A：
- `cargo test -p ncm-service netease::tests::read_cache_wiring::songs_detail_concurrent_calls_hit_upstream_once` —— 8 个并发 `songs_detail(同一 ids)` ⇒ `hits() == 1`（改前 8）。
- `liked_playlist_id_concurrent_hits_upstream_once` —— 2 并发 ⇒ `hits() == 1`（改前 2；本文 §2 表格已实测 2）。
- 回归：本文附录的 `measure_liked_1000_concurrent` 改后应变成 5 请求 / 1.42 MiB 量级（`song_detail` 2 次）。

方案 B：
- `liked_songs_twice_hits_upstream_once` —— 两次 `liked_songs_ordered` ⇒ `song_detail` 2 次（改前 4；本文已实测）。
- `liked_cache_cleared_on_session_change` —— 调 `liked_songs_ordered` → `update_session(另一个 uid)` → 再调 ⇒ `song_detail` 再打 2 次，且第二次返回的歌曲不是上次的（防串号）。
- `liked_cache_cleared_after_set_like` —— `set_like` 成功后再取 ⇒ `song_detail` 再打 2 次。

## 附录：临时测量用例源码（已从仓库删除，仅留档以便复现）

`core/crates/ncm-service/src/content/netease/tests/liked_measure_tmp.rs`，配套在 `tests/mod.rs` 里加一行 `mod liked_measure_tmp;`。

```rust
//! C5 **临时测量**用例(2026-11-29): 只用来数「我喜欢的音乐」进页打了几次上游、传多少字节.
//!
//! 本文件在测量完成后删除, 不进仓库 —— 数字的复现方式见
//! `.pi/plans/archive/c5-liked-measure-20261129.md`。
//!
//! 假服务按**路径**分派(cloud.rs 的 `CountingHttp` 只回同一份 body, 这里需要三种响应):
//!   `/user/playlist`     → 歌单列表(含 specialType=5 的「我喜欢的音乐」)
//!   `playlist/detail`    → trackIds 数组(s=8 的 body, 真实形状)
//!   `song/detail`        → songs[] + privileges[](真实形状的手工样本, 见 `song_body`)
//! 每个 body 的字节数就是响应体实际长度, 用来算"进页总字节"。

use crate::netease::*;
use ncm_domain::{Profile, Session};
use serde_json::{json, Value};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

/// 一块 = provider 里的 `ids.chunks(500)`。
const CHUNK: usize = 500;

#[derive(Default)]
struct Hit {
    path: String,
    body_bytes: usize,
}

struct MeasureHttp {
    base: String,
    hits: Arc<Mutex<Vec<Hit>>>,
    stop: Arc<std::sync::atomic::AtomicBool>,
    chunk_seq: Arc<AtomicUsize>,
    handle: Option<std::thread::JoinHandle<()>>,
}

impl MeasureHttp {
    fn start(liked_total: usize) -> Self {
        use std::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").expect("绑定本地端口");
        let addr = listener.local_addr().expect("取本地端口");
        listener.set_nonblocking(true).expect("设非阻塞");
        let hits = Arc::new(Mutex::new(Vec::new()));
        let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let (hits_t, stop_t) = (Arc::clone(&hits), Arc::clone(&stop));
        let chunk_seq = Arc::new(AtomicUsize::new(0));
        let chunk_seq_server = Arc::clone(&chunk_seq);
        let handle = std::thread::spawn(move || {
            while !stop_t.load(Ordering::Acquire) {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        let path = read_request_path(&mut stream);
                        let body = if path.contains("/user/playlist") {
                            user_playlist_body(liked_total)
                        } else if path.contains("playlist/detail") {
                            playlist_detail_body(liked_total)
                        } else if path.contains("song/detail") {
                            let n = chunk_seq_server.fetch_add(1, Ordering::AcqRel);
                            song_detail_body(18_000_000 + n * CHUNK, CHUNK)
                        } else if path.contains("song/like/get") {
                            likelist_body(liked_total)
                        } else {
                            json!({"code": 200})
                        };
                        let text = body.to_string();
                        {
                            let mut guard = hits_t.lock().unwrap_or_else(|e| e.into_inner());
                            guard.push(Hit {
                                path,
                                body_bytes: text.len(),
                            });
                        }
                        write_response(&mut stream, &text);
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        std::thread::sleep(std::time::Duration::from_millis(2));
                    }
                    Err(_) => return,
                }
            }
        });
        Self {
            base: format!("http://{addr}"),
            hits,
            stop,
            chunk_seq,
            handle: Some(handle),
        }
    }

    /// 让下一次 `song/detail` 从第 0 块开始(每次"进页")—— 假服务靠块序号推断 id 段,
    /// 而 weapi 的请求 body 是加密的读不出 ids。
    fn reset_chunk_seq(&self) {
        self.chunk_seq.store(0, Ordering::Release);
    }

    fn base(&self) -> String {
        self.base.clone()
    }

    fn take(&self) -> Vec<Hit> {
        std::mem::take(&mut *self.hits.lock().unwrap_or_else(|e| e.into_inner()))
    }
}

impl Drop for MeasureHttp {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(h) = self.handle.take() {
            let _ = h.join();
        }
    }
}

fn read_request_path(stream: &mut std::net::TcpStream) -> String {
    use std::io::Read;
    stream
        .set_read_timeout(Some(std::time::Duration::from_secs(10)))
        .ok();
    let mut raw = Vec::new();
    let mut buf = [0u8; 8192];
    let header_end = loop {
        if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
            break pos + 4;
        }
        let n = stream.read(&mut buf).expect("读请求头");
        assert!(n > 0, "客户端在请求头读完前断开");
        raw.extend_from_slice(&buf[..n]);
    };
    let head = String::from_utf8_lossy(&raw[..header_end]).to_string();
    let content_length: usize = head
        .split("\r\n")
        .filter_map(|l| l.split_once(':'))
        .find(|(k, _)| k.eq_ignore_ascii_case("content-length"))
        .and_then(|(_, v)| v.trim().parse().ok())
        .unwrap_or(0);
    let mut body_len = raw.len() - header_end;
    while body_len < content_length {
        let n = stream.read(&mut buf).expect("读 body");
        assert!(n > 0, "客户端在 body 读完前断开");
        body_len += n;
    }
    head.split("\r\n")
        .next()
        .unwrap_or_default()
        .split(' ')
        .nth(1)
        .unwrap_or_default()
        .to_string()
}

fn write_response(stream: &mut std::net::TcpStream, text: &str) {
    use std::io::Write;
    let response = format!(
        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{text}",
        text.len()
    );
    stream.write_all(response.as_bytes()).expect("回包");
    stream.flush().ok();
}

fn user_playlist_body(liked_total: usize) -> Value {
    json!({"code": 200, "more": false, "playlist": [{
        "id": 459882431,
        "name": "我喜欢的音乐",
        "coverImgUrl": "http://p1.music.126.net/abc==/109951170000000001.jpg",
        "trackCount": liked_total,
        "specialType": 5,
        "subscribed": false,
        "creator": {"userId": 1800000001, "nickname": "测量账号"}
    }]})
}

/// s=8 的歌单详情: 真实响应里 trackIds[] 每项形如 `{"id":123,"v":0,"at":1700000000000,"alg":null}`。
fn playlist_detail_body(liked_total: usize) -> Value {
    let track_ids: Vec<Value> = (0..liked_total)
        .map(|i| json!({"id": 18_000_000 + i as u64, "v": 0, "at": 1_700_000_000_000i64 + i as i64, "alg": null}))
        .collect();
    json!({"code": 200, "playlist": {
        "id": 459882431,
        "name": "我喜欢的音乐",
        "coverImgUrl": "http://p1.music.126.net/abc==/109951170000000001.jpg",
        "trackCount": liked_total,
        "specialType": 5,
        "updateTime": 1_700_000_000_000i64,
        "trackIds": track_ids,
        "privileges": []
    }})
}

/// 一首歌 + 对应 privilege 的真实形状(字段取自 `/api/v3/song/detail` 实际响应).
/// 用 `Map` 逐项插入而不是一个大 `json!`, 否则宏递归超限。
fn song_body(id: u64) -> Value {
    let mut m = serde_json::Map::new();
    let mut put = |k: &str, v: Value| {
        m.insert(k.to_string(), v);
    };
    put("name", json!("示例曲目名 Crossfade Test Track"));
    put("id", json!(id));
    put("t", json!(0));
    put("ar", json!([{"id": 12345, "name": "示例歌手", "tns": [], "alias": []}]));
    put("alia", json!([]));
    put("pop", json!(100.0));
    put("st", json!(0));
    put("rt", Value::Null);
    put("fee", json!(1));
    put("v", json!(20));
    put("crbt", Value::Null);
    put("cf", json!(""));
    put("al", json!({
        "id": 67890,
        "name": "示例专辑名 Deluxe Edition",
        "picUrl": "http://p1.music.126.net/xyz==/109951170000000002.jpg",
        "tns": [],
        "pic_str": "109951170000000002",
        "pic": 109951170000000000i64
    }));
    put("dt", json!(253000));
    put("h", Value::Null);
    put("m", Value::Null);
    put("l", Value::Null);
    put("sq", json!({"br": 999000, "fid": 0, "size": 31000000, "vd": 0}));
    put("hr", Value::Null);
    put("a", Value::Null);
    put("cd", json!("01"));
    put("no", json!(1));
    put("rtUrl", Value::Null);
    put("ftype", json!(0));
    put("rtUrls", json!([]));
    put("djId", json!(0));
    put("copyright", json!(1));
    put("s_id", json!(0));
    put("mark", json!(1710720000000i64));
    put("originCoverType", json!(1));
    put("originSongSimpleData", Value::Null);
    put("tagPicList", Value::Null);
    put("resourceState", json!(true));
    put("version", json!(20));
    put("songJumpInfo", Value::Null);
    put("entertainmentTags", Value::Null);
    put("single", json!(0));
    put("noCopyrightRcmd", Value::Null);
    put("mv", json!(0));
    put("mst", json!(9));
    put("cp", json!(22036));
    put("rtype", json!(0));
    put("rurl", Value::Null);
    put("tns", json!([]));
    Value::Object(m)
}

fn privilege_body(id: u64) -> Value {
    json!({
        "id": id,
        "fee": 1,
        "payed": 0,
        "st": 0,
        "pl": 320000,
        "dl": 999000,
        "sp": 7,
        "cp": 1,
        "subp": 1,
        "cs": false,
        "maxbr": 999000,
        "fl": 320000,
        "toast": false,
        "flag": 0,
        "preSell": false,
        "playMaxbr": 999000,
        "downloadMaxbr": 999000,
        "maxBrLevel": "lossless",
        "playMaxBrLevel": "lossless",
        "downloadMaxBrLevel": "lossless",
        "plLevel": "exhigh",
        "dlLevel": "lossless",
        "flLevel": "exhigh",
        "rscl": null,
        "freeTrialPrivilege": {"resConsumable": false, "userConsumable": false, "listenType": null, "cannotListenReason": null},
        "chargeInfoList": [{"rate": 128000, "chargeUrl": null, "chargeMessage": null, "chargeType": 1}]
    })
}

fn song_detail_body(base_id: usize, count: usize) -> Value {
    let songs: Vec<Value> = (0..count).map(|i| song_body((base_id + i) as u64)).collect();
    let prv: Vec<Value> = (0..count).map(|i| privilege_body((base_id + i) as u64)).collect();
    json!({"code": 200, "songs": songs, "privileges": prv})
}

fn likelist_body(liked_total: usize) -> Value {
    let ids: Vec<Value> = (0..liked_total).map(|i| json!(18_000_000 + i as u64)).collect();
    json!({"code": 200, "ids": ids, "checkPoint": 1_700_000_000})
}

fn logged_in() -> Session {
    Session {
        cookie: "MUSIC_U=measure_cookie; os=pc; __csrf=abc".to_string(),
        device_id: "0".repeat(52),
        profile: Some(Profile {
            user_id: 1800000001,
            nickname: "测量账号".to_string(),
            avatar_url: None,
            vip: false,
        }),
    }
}

fn report(label: &str, hits: Vec<Hit>, songs: usize) -> usize {
    let total: usize = hits.iter().map(|h| h.body_bytes).sum();
    let mut per: std::collections::BTreeMap<String, (usize, usize)> = Default::default();
    for h in &hits {
        let e = per.entry(h.path.clone()).or_insert((0, 0));
        e.0 += 1;
        e.1 += h.body_bytes;
    }
    eprintln!("=== {label}: songs={songs} total_bytes={total}");
    for (path, (n, bytes)) in per {
        eprintln!("    {path}  requests={n}  bytes={bytes}");
    }
    total
}

/// 500 首: 一次进页的成本。
#[tokio::test]
async fn measure_liked_500() {
    let http = MeasureHttp::start(500);
    let p = NeteaseProvider::with_domain_for_test(logged_in(), http.base());
    let songs = tokio::time::timeout(std::time::Duration::from_secs(20), p.liked_songs_ordered())
        .await
        .expect("假服务应在超时内回包")
        .expect("liked_songs_ordered 应成功");
    assert_eq!(songs.len(), 500, "应还原 500 首");
    let hits = http.take();
    let total = report("liked=500 首次进页", hits, songs.len());
    assert!(total > 0);
}

/// 1000 首: 分块边界(chunks(500))。
#[tokio::test]
async fn measure_liked_1000() {
    let http = MeasureHttp::start(1000);
    let p = NeteaseProvider::with_domain_for_test(logged_in(), http.base());
    let songs = tokio::time::timeout(std::time::Duration::from_secs(20), p.liked_songs_ordered())
        .await
        .expect("假服务应在超时内回包")
        .expect("liked_songs_ordered 应成功");
    assert_eq!(songs.len(), 1000, "应还原 1000 首(两块各 500)");
    let hits = http.take();
    let detail_reqs = hits.iter().filter(|h| h.path.contains("song/detail")).count();
    assert_eq!(detail_reqs, 2, "1000 首 = 2 次 song/detail");
    report("liked=1000 首次进页", hits, songs.len());
}

/// 同一会话进两次页(mine_view + 歌单详情页): trackIds 命中缓存, 曲目详情再来一遍。
#[tokio::test]
async fn measure_liked_1000_twice_sequential() {
    let http = MeasureHttp::start(1000);
    let p = NeteaseProvider::with_domain_for_test(logged_in(), http.base());
    for _ in 0..2 {
        http.reset_chunk_seq();
        let songs = tokio::time::timeout(std::time::Duration::from_secs(20), p.liked_songs_ordered())
            .await
            .expect("假服务应在超时内回包")
            .expect("liked_songs_ordered 应成功");
        assert_eq!(songs.len(), 1000);
    }
    let hits = http.take();
    let detail_reqs = hits.iter().filter(|h| h.path.contains("song/detail")).count();
    assert_eq!(detail_reqs, 4, "两次进页 = 4 次 song/detail(无曲目层缓存)");
    report("liked=1000 同会话进两次页", hits, 1000);
}

/// 两个入口同时打开(并发): 有没有单飞?
#[tokio::test]
async fn measure_liked_1000_concurrent() {
    let http = MeasureHttp::start(1000);
    let p = NeteaseProvider::with_domain_for_test(logged_in(), http.base());
    let (a, b) = tokio::join!(p.liked_songs_ordered(), p.liked_songs_ordered());
    let a = tokio::time::timeout(std::time::Duration::from_secs(20), async { a })
        .await
        .expect("并发 a 应回包")
        .expect("a 应成功");
    let b = tokio::time::timeout(std::time::Duration::from_secs(20), async { b })
        .await
        .expect("并发 b 应回包")
        .expect("b 应成功");
    // 两路交错取块, 假服务按块序号发 id ⇒ 每一路只能拼回一部分(这里只关心请求数/字节)
    assert!(a.len() >= 500 && b.len() >= 500);
    let hits = http.take();
    let detail_reqs = hits.iter().filter(|h| h.path.contains("song/detail")).count();
    assert_eq!(detail_reqs, 4, "并发两次进页 = 4 次 song/detail(无单飞)");
    report("liked=1000 两个入口并发", hits, 1000);
}

/// FFI 回落链(`library.rs:53-85`): likelist ids + 分块 songs_detail。
#[tokio::test]
async fn measure_fallback_likelist_plus_songs_detail_1000() {
    let http = MeasureHttp::start(1000);
    let p = NeteaseProvider::with_domain_for_test(logged_in(), http.base());
    http.reset_chunk_seq();
    let ids = tokio::time::timeout(std::time::Duration::from_secs(20), p.liked_ids())
        .await
        .expect("假服务应在超时内回包")
        .expect("liked_ids 应成功");
    assert_eq!(ids.len(), 1000);
    let joined_chunks: Vec<String> = ids
        .chunks(500)
        .map(|c| c.iter().map(|t| t.0.to_string()).collect::<Vec<_>>().join(","))
        .collect();
    for joined in joined_chunks {
        let detail = tokio::time::timeout(
            std::time::Duration::from_secs(20),
            p.songs_detail(&joined),
        )
        .await
        .expect("假服务应在超时内回包")
        .expect("songs_detail 应成功");
        assert_eq!(detail.len(), 500);
    }
    let hits = http.take();
    report("回落链 likelist + songs_detail(1000)", hits, 1000);
}
```
