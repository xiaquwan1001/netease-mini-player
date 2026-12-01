# C6 探测：网易云音频 CDN 的 Range 续传能力 + 代码现状（2026-11-29，只读为主）

- 范围：只读探测 + 代码核对，**不改产品代码**。
- 上游任务：`.pi/plans/audit-cache-2-20261128.md` §C6（“取消即删残片、无 Range 续传”）。
- 探测对象：`ncm-cli url 2730151393 --json`（匿名可用的公开曲，fee=0 / vip=N，standard 128k，size=1889219，mp3，md5=5a12a102f7f0a81d38deb16da543a79e）。
- 请求数：**5 次**（1 HEAD + 3 组 GET 探测 + 1 次 https 复核），未刷 CDN。

---

## 1. CDN 实测（原始输出，2026-11-29 06:50 CST 左右）

直链（明文，`m801.music.126.net`，含有时效 `vuutv` 查询串；有效期内可复现）：

```
http://m801.music.126.net/20261129.../.../5a12a102f7f0a81d38deb16da543a79e.mp3?vuutv=...
```

所有请求均 `curl --noproxy '*'` + `timeout -k 5`。

### ① `curl -sI`（HEAD）

```
HTTP/1.1 200 OK
Server: openresty
Content-Type: audio/mpeg; charset=UTF-8
Content-Length: 1889219
ETag: "5a12a102f7f0a81d38deb16da543a79e"
x-nos-meta-origin-md5: 5a12a102f7f0a81d38deb16da543a79e
x-nos-storage-class: STANDARD_IA
Access-Control-Allow-Headers: ...Range...
Accept-Ranges: （HEAD 响应里**没有**这一行）
```

- 结论：HEAD 200，`Content-Length=1889219`。**HEAD 不返回 `Accept-Ranges`**（这只是 HEAD 的响应裁剪，GET 有；见下）。

### ② `curl -r 0-1023`（正常范围）

```
http=206 size=1024
HTTP/1.1 206 Partial Content
Content-Length: 1024
Content-Range: bytes 0-1023/1889219
Accept-Ranges: bytes
```

- 结论：**206 + 恰好 1024 字节 + `Accept-Ranges: bytes` + `Content-Range: .../1889219`**。

### ③ 越过末尾的范围（`-r 999999999-1000000000`）

```
http=416 size=31
HTTP/1.1 416 Requested Range Not Satisfiable
Content-Length: 31
```

- 结论：**416**（不是 200 兜底、不是 500）。空/越界范围按标准拒绝。

### ④ 开区间 `-r 1000000-`（续传真正会用的形状）

```
http=206 size=889219
HTTP/1.1 206 Partial Content
Content-Range: bytes 1000000-1889218/1889219
```

- 结论：`bytes=N-` 支持，返回 `1889219-1000000=889219` 字节，`Content-Range` 起点 = N。这就是续传要的那一种。

### ⑤ https 复核（生产下载路径会 `prefer_https` 升 https）

```
http=206 size=1024
HTTP/2 206
content-length: 1024
content-range: bytes 0-1023/1889219
accept-ranges: bytes
```

- 结论：https（HTTP/2）同样 206 + `Accept-Ranges: bytes` + 正确的 `Content-Range`。**明文与 https 行为一致**，不存在“http 支持、https 不支持”的坑。

### CDN 实测小结

| 探测 | 结果 | 判定 |
|---|---|---|
| HEAD | 200 / CL=1889219 / 无 Accept-Ranges 头 | 已测 |
| `range 0-1023` | **206** / 1024 字节 / Accept-Ranges: bytes | 已测 |
| 越界范围 | **416** | 已测 |
| `range N-`（开区间） | **206** / 剩余全长 / Content-Range 起点正确 | 已测 |
| https（生产路径） | **206** / 同上 | 已测 |

**硬结论：该网易云音频 CDN（openresty + 对象存储，`m8xx.music.126.net`）稳定支持 `Range` 续传**，行为符合 RFC：206 带 `Accept-Ranges: bytes` / `Content-Range`，越界 416，开区间可用，http/https 一致。

**没测**（不推断）：
- 其它 CDN 域（`m7xx`/`m10xx`/`m80x` 等一批 host）是否同样支持——只测了本次直链落到的 `m801`。不同曲目/地域可能落到别的 node，需下轮抽样验证。
- 长时间中断后（跨直链过期、`vuutv` token 换了）用旧 `.part` + 新直链续传：新直链本身能 206，但“旧残片对应的是不是同一份字节”没测（见 §4 掩盖性风险）。
- 带 `Referer` 头的请求（生产 `stream_to_part` 会加 `DOWNLOAD_REFERER`）：本次 `curl` 未带 Referer，只验证了裸 Range。CDN 对 Range 的响应通常与 Referer 无关，但严格说**没测**。

---

## 2. 代码现状（`core/crates/ncm-service/src/cache.rs`，只在读）

- **无任何 `Range` 头**：`grep -n "Range" cache.rs` 零命中；`stream_to_part` 只加 `Referer`（`:523-560`）。
- **`.part` 每次必重建（必删）**：`prepare_part`（`:374-378`）= `remove_file` + `create`；`start_progressive`（`:391-421`，`:413` 调 `prepare_part`）与 `fetch`（`:642-658`，`:654` 调 `prepare_part`）都走它。所以即便磁盘上已有残片，下一次起播/下载也从 0 开始。
- **写文件是 `truncate(true)`**：`stream_to_part` 打开 `.part` 用 `write(true).truncate(true).open(part)`（`:561-566`），无法 append。
- **取消与失败同路，一律删残片**：`finish_part`（`:466-484`）—— `Ok(size)>=MIN_VALID` → rename；`Ok(size)` 过小 → 删；`Err(e)` → 删。取消由 `cancelled_error()`（`:200-205`，`kind=internal`、`retryable=false`）表达，`Err` 分支无法区分“取消”与“真失败”，残片一律丢。
- **取消语义**：`download_progressive_cancellable`（`:442-461`）每写一块前问 `cancelled`（FFI 用下载代际 `DOWNLOAD_EPOCH`，`ncm-ffi/src/api/playback.rs:198-216`）。
- **单飞**：`inflight_progressive()`（`:685-701`）+ `ProgressiveLeader` Drop 收尾；**只管“下载还在飞”期间的复用**，取消后条目已摘（`done` 置位 + `table.remove`），下一次是全新下载，不续。
- **残片已计入配额**：`entries(include_partial=true)`（`:736`、`enforce_limit` `:800+`）—— 保留残片不会让磁盘失控（这条已具备）。
- **无 md5 校验**：全仓 `cache.rs` 无 md5 比对（`grep md5` 零命中）。CDN 响应里其实有 `ETag`/`x-nos-meta-origin-md5`（=取链返回的 md5），但目前下载路径不校验。
- **现有守门测试会挡“改 prepare_part 为保留”**：
  - `prepare_part_creates_missing_file_and_clears_stale_bytes`（`:1366-1384`）断言“残片必须被清空”。
  - `failed_fetch_deletes_part`（`:1387-1399`）断言 `fetch` 失败后不留 `.part`。
  ⇒ 改法必须**区分**“取消保留”与“失败删除”，不能把 `prepare_part` 一刀切改成保留。

---

## 3. 要做的“最小改法”（约 40 行，不引新依赖）

目标：**取消导致的残片保留并在下次起播时从已有长度续传；真失败仍删；`fetch` 行为不变。**

1. **`prepare_part` 拆成两条口径**（保留旧签名给 `fetch`，新加续传入口给 `start_progressive`）：
   - `fetch` 继续用现有 `prepare_part`（`remove+create`，`failed_fetch_deletes_part` 继续绿）。
   - `start_progressive` 改为：若 `.part` 已存在且 `len>0` ⇒ **保留**（不删）；否则 `create` 空文件。
   - `prepare_part_creates_missing_file_and_clears_stale_bytes` 这条测试的“清空残片”断言需要拆成两条：`fetch` 仍清空 / `start_progressive` 保留残片。

2. **`stream_to_part` 按已有长度发 `Range` 并 append**（`:523-566`）：
   - 建连前 `let start = std::fs::metadata(part).map(|m| m.len()).unwrap_or(0);`
   - `start > 0` 时加头 `Range: bytes={start}-`。
   - 打开文件分支：
     - `status == 206` ⇒ `OpenOptions::new().append(true).open(part)`（续写）；
     - 否则（服务端忽略 Range 返回 200）⇒ `truncate(true)` 从 0 重写（安全回退）；
   - **校验 `Content-Range` 起点 == start**（拿不到或不等就当 200 处理，截断重下），防止错位拼接。
   - **416 特判**：`start>0` 却收到 416（说明残片长度 ≥ 服务端文件长，可能是上次“已下完但没收 rename”的竞态）⇒ 先 `remove_file(part)` 再返回一个 `retryable` 错误，让 `stream_to_part_with_retry` 的重试（`DOWNLOAD_RETRIES=1`，`:47`）以空文件从 0 重下。（416 在 `DownloadFailure::retryable()` 里已是 `true`，`:139`。）
   - 返回值 `total` 应改为**文件最终长度**（`metadata(part).len()`）或 `start+本次写入`，否则 `finish_part` 的 `size >= MIN_VALID`（64KB，`:22`）在“续传只补了几十 KB”时会误判过小。

3. **`finish_part` 增加“取消保留”分支**（`:466-484`）：
   - 加参数 `keep_part: bool`（`download_progressive_cancellable` 里以 `cancelled()` 现算后传入；`fetch` 传 `false`）。
   - `Err(e)` 且 `keep_part` ⇒ **不删 `.part`**，直接返回错误；其余（真失败 / 过小 / `fetch`）维持删除。
   - 成功分支不变（rename；size 用上面修正后的总长度）。

4. **单飞/取消路径不用改**：`ProgressiveLeader` 已保证取消后摘表、下一轮 `start_progressive` 是全新 leader；保留的 `.part` 由步骤 2 自动接管续传。播放线程本来就按文件绝对长度增长读取，续传时前 `start` 字节已在盘上，起播会先播这段，天然兼容，**无需改 `ncm-playback`/`ncm-ffi`**。

5. **配额已具备**：`.part` 已在 `entries(include_partial=true)` 里计入（不用改）；但注意 `enforce_limit` 可能淘汰正在写的 `.part`（已有注释 `:814`，pre-existing，非本轮范围）。

### 判据（建议下轮落地时写）

- `cache::tests::cancelled_download_keeps_part_then_resumes_with_range`：用可控假 HTTP（参考 `netease/tests/cloud.rs:279` 的 `CountingHttp`，需扩展成能读请求头 + 分块）—— 第一次响应下 N 字节后触发 `cancelled`，断言 `.part` 长度 = N 且**没被删**；第二次下载断言请求带 `Range: bytes=N-`、最终文件长度 = 声明总长。
- `cache::tests::server_ignoring_range_restarts_from_zero`：服务端忽略 Range 回 200 ⇒ 从 0 重下不拼接。
- 保留 `failed_fetch_deletes_part`（真失败仍删）。

---

## 4. 掩盖性风险 / 不能忽略的点

1. **旧残片 vs 新直链的字节一致性没验证**：`.part` 路径按 `{track}.{level}` 命名（`path_for_level`），但网易可能对同一 `track+level` 重新转码/替换文件（md5 会变）。续传会把“旧残片前半段”和“新直链后半段”拼在一起 ⇒ **静默的坏文件**。当前下载路径**不校验 md5**（§2），这是续传最大的隐患。缓解：续传前用取链返回的 `md5`（`stream.md5`）与 `.part` 关联记录比对，或至少续传完成后整体校验 md5（需要把 md5 透传到 `AudioCache`）。
2. **不同 CDN host 未抽样**：只测了 `m801`。虽然网易这套是统一对象存储 + openresty，支持 Range 几乎可确定，但严格结论仅对本次 node 成立。
3. **没带 Referer 测**：生产请求带 `Referer: https://music.163.com/`；本次 curl 未带。Range 支持一般与 Referer 无关，但“没测”就是没测。
4. **416 竞态**：取消恰好发生在最后一块写完、rename 之前，会留下“长度=总长”的 `.part`；下次续传请求 `bytes=总长-` 得 416。步骤 2 的 416 特判覆盖它，但这是必须显式处理的边角，否则会卡死或错误重下。
5. **HEAD 不返回 `Accept-Ranges`**：如果实现里想“先 HEAD 探测再决定续传”，会误判为不支持。**别用 HEAD 判定，直接用 GET + Range 探测 206/416**。
6. **`enforce_limit` 删正在写的 `.part`**：续传把残片留久后，残片被淘汰的概率略升；被删时本次 rename 会 ENOENT（已有注释承认，pre-existing）。不阻塞本改动，但需知道。
7. **Windows `fetch` 路径**：本改动默认只让 `start_progressive` 续传，`fetch` 维持失败即删。若想让 Windows 也续传需另议（`fetch` 无取消语义，语义更复杂），不在最小改法内。
