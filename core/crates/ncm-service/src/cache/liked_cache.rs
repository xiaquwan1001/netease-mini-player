//! 「我喜欢的音乐」曲目详情层的**账号键**进程内缓存.
//!
//! ## 为什么不塞进 `read_cache`
//!
//! `song/detail` 的 body 带**按账号算**的 `privileges`(→ `Song::playable`), 而
//! [`crate::read_cache`] 的 key 里没有 uid: 那份缓存一旦装了别人的曲目详情, 切号后就是
//! "VIP 曲显示可播 / 灰歌显示可播"这类用户可见错误(2026-11-28 缓存审计 §4 第 2 条).
//! 所以曲目层缓存自带上限与 uid 维度, 并且**只存在内存里**(账号数据不落盘).
//!
//! ## 语义
//!
//! - key = (`uid`, 这一批 ids 的完整字符串). 一批 = `liked_songs_ordered` 里
//!   `ids.chunks(500)` 的一块: 块是确定游程, 同一账号顺序重进页时 key 完全一致.
//!   **不含 uid 的 key 一律是 bug** —— 不同账号的 `privileges` 不同.
//! - TTL [`DEFAULT_TTL`](10 分钟): 别处(手机/网页)红心也会改 liked 列表, 这是"写后
//!   不一致"窗口的上界; 用户**自己**的红心走 `set_like` 的显式作废, 不等 TTL.
//! - 容量 [`DEFAULT_CAPACITY`](32 批) + 字节上限 [`DEFAULT_MAX_BYTES`](32MB),
//!   满了按最近最少使用淘汰. 1000 首 = 2 批(单批 ≤ 500 首), 32 批足够几个账号来回切.
//! - 失效三处, 缺一处就是串号/bug:
//!   1. `set_like` 成功后作废**该 uid** 的条目([`LikedTrackCache::invalidate_uid`]);
//!   2. `update_session`(登录/登出/切号)清全表([`LikedTrackCache::clear`]);
//!   3. 容量与 TTL 兜住"别处改了 liked、我们这边没收到通知"的情况.
//! - 存的是**解析后的 `Song`**(含 `playable`), 不是 1.4MB 的 body: 命中省掉的是请求
//!   与 parse, 常驻的是 DTO.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use ncm_domain::{Album, Artist, Song};

use crate::lock_ignore_poison;

/// 默认 TTL: 10 分钟. 只兜"别处改了 liked 列表"; 用户自己的红心由 `set_like` 立即作废.
pub const DEFAULT_TTL: Duration = Duration::from_secs(10 * 60);
/// 默认容量: 32 批(一批 ≤ 500 首, 即 ≤ 16k 首歌的 DTO).
pub const DEFAULT_CAPACITY: usize = 32;
/// 默认字节上限: 32MB(1000 首 ≈ 1.5MB, 32 批在极端情形下也不会失控).
pub const DEFAULT_MAX_BYTES: usize = 32 << 20;

/// 缓存 key: **必须**带 uid(见模块头注释).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
struct Key {
    uid: u64,
    ids: String,
}

struct Entry {
    songs: Arc<Vec<Song>>,
    bytes: usize,
    stored: Instant,
    /// 最近一次读写用的时钟滴答(LRU 淘汰依据).
    used: u64,
}

#[derive(Default)]
struct Inner {
    entries: HashMap<Key, Entry>,
    bytes: usize,
    tick: u64,
}

/// 进程内「我喜欢的音乐」曲目层缓存(uid 键 + TTL + 容量上限). 线程安全, `&self` 即可用.
pub struct LikedTrackCache {
    ttl: Duration,
    capacity: usize,
    max_bytes: usize,
    inner: Mutex<Inner>,
}

impl Default for LikedTrackCache {
    fn default() -> Self {
        Self::new(DEFAULT_TTL, DEFAULT_CAPACITY, DEFAULT_MAX_BYTES)
    }
}

impl LikedTrackCache {
    /// 带上限的构造(测试用得到小额容量/极短 TTL).
    pub fn new(ttl: Duration, capacity: usize, max_bytes: usize) -> Self {
        Self {
            ttl,
            capacity: capacity.max(1),
            max_bytes: max_bytes.max(1),
            inner: Mutex::new(Inner::default()),
        }
    }

    /// 命中就返回这一批的 `Arc`(只 clone 指针); 过期条目当未命中并顺手摘掉.
    pub fn get(&self, uid: u64, ids: &str) -> Option<Arc<Vec<Song>>> {
        let mut inner = lock_ignore_poison(&self.inner);
        let now = Instant::now();
        // 查找要造一份 owned key(ids 是几 KB 的串): 相对一次上游请求可以忽略.
        let key = Key {
            uid,
            ids: ids.to_string(),
        };
        if inner
            .entries
            .get(&key)
            .is_some_and(|entry| now.duration_since(entry.stored) >= self.ttl)
        {
            if let Some(old) = inner.entries.remove(&key) {
                inner.bytes = inner.bytes.saturating_sub(old.bytes);
            }
            return None;
        }
        inner.tick += 1;
        let tick = inner.tick;
        let entry = inner.entries.get_mut(&key)?;
        entry.used = tick;
        Some(Arc::clone(&entry.songs))
    }

    /// 写入一批(满了先按 LRU 淘汰). 单批就超字节预算的不入池.
    pub fn put(&self, uid: u64, ids: &str, songs: Arc<Vec<Song>>) {
        let bytes = songs_bytes(&songs);
        if bytes > self.max_bytes {
            return;
        }
        let key = Key {
            uid,
            ids: ids.to_string(),
        };
        let mut inner = lock_ignore_poison(&self.inner);
        inner.tick += 1;
        let tick = inner.tick;
        if let Some(old) = inner.entries.remove(&key) {
            inner.bytes = inner.bytes.saturating_sub(old.bytes);
        }
        while !inner.entries.is_empty()
            && (inner.entries.len() >= self.capacity || inner.bytes + bytes > self.max_bytes)
        {
            let Some(victim) = inner
                .entries
                .iter()
                .min_by_key(|(_, entry)| entry.used)
                .map(|(k, _)| k.clone())
            else {
                break;
            };
            if let Some(entry) = inner.entries.remove(&victim) {
                inner.bytes = inner.bytes.saturating_sub(entry.bytes);
            }
        }
        inner.bytes += bytes;
        inner.entries.insert(
            key,
            Entry {
                songs,
                bytes,
                stored: Instant::now(),
                used: tick,
            },
        );
    }

    /// 作废某个账号的**全部**条目(红心/取消红心后调用), 返回摘掉的条数.
    ///
    /// 只按 uid 摘而不是清全表: 别的账号的曲目详情与这次写无关, 没必要跟着重打上游.
    pub fn invalidate_uid(&self, uid: u64) -> usize {
        let mut inner = lock_ignore_poison(&self.inner);
        let victims: Vec<Key> = inner
            .entries
            .keys()
            .filter(|key| key.uid == uid)
            .cloned()
            .collect();
        for key in &victims {
            if let Some(entry) = inner.entries.remove(key) {
                inner.bytes = inner.bytes.saturating_sub(entry.bytes);
            }
        }
        victims.len()
    }

    /// 清空全表(会话变化: 登录/登出/切账号).
    pub fn clear(&self) {
        let mut inner = lock_ignore_poison(&self.inner);
        inner.entries.clear();
        inner.bytes = 0;
    }

    /// 当前批数(含已过期但尚未被读到的条目).
    pub fn len(&self) -> usize {
        lock_ignore_poison(&self.inner).entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

/// 一批曲目的**近似**常驻字节(定长字段 + 堆上的字符串). 只服务于字节上限, 不要求精确.
fn songs_bytes(songs: &[Song]) -> usize {
    songs.iter().map(song_bytes).sum()
}

fn song_bytes(song: &Song) -> usize {
    fn artist_bytes(artist: &Artist) -> usize {
        std::mem::size_of::<Artist>() + artist.name.len() + str_len(&artist.avatar_url)
    }
    let album = song.album.as_ref().map_or(0, |album: &Album| {
        std::mem::size_of::<Album>() + album.name.len() + str_len(&album.pic_url)
    });
    std::mem::size_of::<Song>()
        + song.name.len()
        + song.artists.iter().map(artist_bytes).sum::<usize>()
        + album
}

fn str_len(value: &Option<String>) -> usize {
    value.as_deref().map_or(0, str::len)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn song(id: u64) -> Song {
        Song {
            id: ncm_domain::TrackId::new(id),
            name: format!("歌{id}"),
            artists: vec![],
            album: None,
            duration_ms: 1,
            fee: None,
            playable: true,
        }
    }

    fn batch(ids: &[u64]) -> Arc<Vec<Song>> {
        Arc::new(ids.iter().copied().map(song).collect())
    }

    /// 命中只 clone `Arc`(不深拷贝), 存进去的是同一份.
    #[test]
    fn hit_returns_the_same_arc() {
        let cache = LikedTrackCache::new(Duration::from_secs(60), 4, 1 << 20);
        let songs = batch(&[1, 2]);
        cache.put(7, "1,2", Arc::clone(&songs));
        let hit = cache.get(7, "1,2").expect("同 uid 同 ids 应命中");
        assert!(Arc::ptr_eq(&hit, &songs), "命中必须复用同一份 DTO");
    }

    /// TTL 过期后当未命中, 且条目被顺手摘掉(不占容量).
    #[test]
    fn expired_entry_is_not_returned() {
        let cache = LikedTrackCache::new(Duration::from_millis(1), 4, 1 << 20);
        cache.put(7, "1", batch(&[1]));
        std::thread::sleep(Duration::from_millis(20));
        assert!(cache.get(7, "1").is_none(), "过了 TTL 就不能再复用");
        assert!(cache.is_empty(), "过期条目应在被读到时摘掉");
    }

    /// 作废只按 uid 摘: 别的账号的批次原样留着.
    #[test]
    fn invalidate_uid_keeps_other_accounts() {
        let cache = LikedTrackCache::new(Duration::from_secs(60), 4, 1 << 20);
        cache.put(7, "1", batch(&[1]));
        cache.put(7, "2", batch(&[2]));
        cache.put(8, "1", batch(&[1]));
        assert_eq!(cache.invalidate_uid(7), 2);
        assert_eq!(cache.len(), 1);
        assert!(cache.get(7, "1").is_none());
        assert!(cache.get(8, "1").is_some(), "另一个账号不受影响");
    }

    /// 清全表: 切号纪律.
    #[test]
    fn clear_drops_every_account() {
        let cache = LikedTrackCache::new(Duration::from_secs(60), 4, 1 << 20);
        cache.put(7, "1", batch(&[1]));
        cache.put(8, "1", batch(&[1]));
        cache.clear();
        assert!(cache.is_empty());
        assert!(cache.get(7, "1").is_none());
        assert!(cache.get(8, "1").is_none());
    }

    /// 单批就超字节预算的不入池(否则会把整表挤空).
    #[test]
    fn oversized_batch_is_not_stored() {
        let cache = LikedTrackCache::new(Duration::from_secs(60), 4, 16);
        cache.put(7, "1", batch(&[1, 2]));
        assert!(cache.is_empty());
    }
}
