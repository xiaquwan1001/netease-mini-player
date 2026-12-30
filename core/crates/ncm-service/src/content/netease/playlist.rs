//! 歌单域: 歌单读写/分类/详情/订阅.

use super::*;
use crate::cache::read_cache::{cache_key, endpoint};

impl NeteaseProvider {
    /// 歌单分类: 响应形如 {code, categories:{0:"语种",...}, sub:[{category:0,name:"华语"},...]}
    pub(super) fn playlist_categories(
        &self,
    ) -> BoxFuture<'_, ProviderResult<Vec<PlaylistCategory>>> {
        Box::pin(async move {
            let (client, domain, ua, cookie) = self.snapshot();
            let body = self
                .cached_body(endpoint::PLAYLIST_CATEGORIES, &[], || async {
                    let q = make_query(&cookie, &domain, &ua);
                    let resp = client.playlist_catlist(&q).await.map_err(map_error)?;
                    check_body(&resp.body)?;
                    Ok(resp.body)
                })
                .await?;
            Ok(parse_playlist_categories(&body))
        })
    }

    /// 分类歌单: /api/playlist/list, 响应 {code, playlists:[{id,name,coverImgUrl,trackCount}], total, more}
    pub(super) fn playlists_by_category<'a>(
        &'a self,
        cat: &'a str,
        limit: u32,
        offset: u32,
    ) -> BoxFuture<'a, ProviderResult<Vec<Playlist>>> {
        Box::pin(async move {
            let (client, domain, ua, cookie) = self.snapshot();
            let body = self
                .cached_body(
                    endpoint::CATEGORY_PLAYLISTS,
                    &[
                        ("cat", if cat.is_empty() { "全部" } else { cat }.to_string()),
                        ("limit", limit.to_string()),
                        ("offset", offset.to_string()),
                    ],
                    || async {
                        let q = make_query(&cookie, &domain, &ua)
                            .param("cat", if cat.is_empty() { "全部" } else { cat })
                            .param("limit", &limit.to_string())
                            .param("offset", &offset.to_string())
                            .param("order", "hot");
                        let resp = client.top_playlist(&q).await.map_err(map_error)?;
                        check_body(&resp.body)?;
                        Ok(resp.body)
                    },
                )
                .await?;
            Ok(parse_playlist_bucket(&body, "playlists"))
        })
    }

    /// 精品歌单: /api/playlist/highquality/list, 响应 {code, playlists:[...], more, lasttime}
    pub(super) fn high_quality_playlists<'a>(
        &'a self,
        cat: &'a str,
        limit: u32,
    ) -> BoxFuture<'a, ProviderResult<Vec<Playlist>>> {
        Box::pin(async move {
            let (client, domain, ua, cookie) = self.snapshot();
            let body = self
                .cached_body(
                    endpoint::HIGH_QUALITY_PLAYLISTS,
                    &[
                        ("cat", if cat.is_empty() { "全部" } else { cat }.to_string()),
                        ("limit", limit.to_string()),
                    ],
                    || async {
                        let q = make_query(&cookie, &domain, &ua)
                            .param("cat", if cat.is_empty() { "全部" } else { cat })
                            .param("limit", &limit.to_string());
                        let resp = client
                            .top_playlist_highquality(&q)
                            .await
                            .map_err(map_error)?;
                        check_body(&resp.body)?;
                        Ok(resp.body)
                    },
                )
                .await?;
            Ok(parse_playlist_bucket(&body, "playlists"))
        })
    }

    /// 新建歌单: 响应 {code, id, playlist:{id,...}}(id 在顶层, 实测样例见 docs/archive/api-notes-full-20261119.md)
    pub(super) fn create_playlist<'a>(
        &'a self,
        name: &'a str,
        privacy: u8,
    ) -> BoxFuture<'a, ProviderResult<u64>> {
        Box::pin(async move {
            let name = name.trim();
            if name.is_empty() {
                return Err(ProviderError::internal("歌单名不能为空"));
            }
            let (client, q) = self.authed_query("新建歌单需要登录").await?;
            let q = q.param("name", name).param("privacy", &privacy.to_string());
            let resp = client.playlist_create(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            parse_created_playlist(&resp.body)
                .map(|created| created.id)
                .ok_or_else(|| ProviderError::internal("新建歌单: 响应里没有 id"))
        })
    }

    /// 歌单类写操作成功后的缓存作废(2026-11-28 缓存审计 C1)。
    ///
    /// 歌单的曲目/名字/简介/收藏状态都在 `playlist_track_all` 与 `playlist_detail` 的
    /// body 里, 而这两条走只读缓存: 用户刚加完一首歌就打开歌单, TTL 内会拿到写之前
    /// 的列表, 与 UI 的乐观更新打架。**写完再调**(失败不调)。
    fn invalidate_playlist_reads(&self) {
        let cache = self.read_cache();
        cache.invalidate(endpoint::PLAYLIST_TRACK_ALL);
        cache.invalidate(endpoint::PLAYLIST_DETAIL);
    }

    /// 批量把曲目加入歌单(op=add). vendor 把逗号分隔 id 序列化成字符串数组进 trackIds;
    /// 响应 {"code":200,"count":N,...}, count 可小于提交数(重复曲目服务端跳过).
    pub(super) fn playlist_tracks_add<'a>(
        &'a self,
        playlist_id: u64,
        song_ids: &'a [u64],
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async move {
            if playlist_id == 0 {
                return Err(ProviderError::not_found("playlist id 为空"));
            }
            if song_ids.is_empty() {
                return Err(ProviderError::internal("没有可加入的曲目"));
            }
            let (client, q) = self.authed_query("收藏到歌单需要登录").await?;
            let tracks = song_ids
                .iter()
                .map(|id| id.to_string())
                .collect::<Vec<_>>()
                .join(",");
            let q = q
                .param("op", "add")
                .param("pid", &playlist_id.to_string())
                .param("tracks", &tracks)
                .param("imme", "true");
            let resp = client.playlist_tracks(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            let ok = parse_playlist_edit_result(&resp.body).ok;
            if ok {
                self.invalidate_playlist_reads();
            }
            Ok(ok)
        })
    }

    /// 删除歌单
    pub(super) fn delete_playlist(&self, playlist_id: u64) -> BoxFuture<'_, ProviderResult<bool>> {
        Box::pin(async move {
            let (client, q) = self.authed_query("删除歌单需要登录").await?;
            if playlist_id == 0 {
                return Err(ProviderError::not_found("playlist id 为空"));
            }
            let q = q.param("id", &playlist_id.to_string());
            let resp = client.playlist_delete(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            Ok(true)
        })
    }

    pub(super) fn rename_playlist<'a>(
        &'a self,
        playlist_id: u64,
        name: &'a str,
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async move {
            let name = name.trim();
            if name.is_empty() {
                return Err(ProviderError::internal("歌单名不能为空"));
            }
            let (client, q) = self.authed_query("修改歌单需要登录").await?;
            let q = q.param("id", &playlist_id.to_string()).param("name", name);
            let resp = client.playlist_name_update(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            self.invalidate_playlist_reads();
            Ok(true)
        })
    }

    pub(super) fn update_playlist_desc<'a>(
        &'a self,
        playlist_id: u64,
        desc: &'a str,
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async move {
            let (client, q) = self.authed_query("修改歌单需要登录").await?;
            let q = q.param("id", &playlist_id.to_string()).param("desc", desc);
            let resp = client.playlist_desc_update(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            self.invalidate_playlist_reads();
            Ok(true)
        })
    }

    /// 把一首歌移出歌单
    pub(super) fn remove_track(
        &self,
        playlist_id: u64,
        track: TrackId,
    ) -> BoxFuture<'_, ProviderResult<bool>> {
        Box::pin(async move {
            let (client, q) = self.authed_query("修改歌单需要登录").await?;
            let q = q
                .param("id", &playlist_id.to_string())
                .param("ids", &track.to_string());
            let resp = client.playlist_track_delete(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            self.invalidate_playlist_reads();
            Ok(true)
        })
    }

    /// 相似歌单: {code, playlists:[...]}
    pub(super) fn similar_playlists(
        &self,
        song_id: u64,
        limit: u32,
    ) -> BoxFuture<'_, ProviderResult<Vec<Playlist>>> {
        Box::pin(async move {
            if song_id == 0 {
                return Err(ProviderError::not_found("song id 为空"));
            }
            let (client, domain, ua, cookie) = self.snapshot();
            let q = make_query(&cookie, &domain, &ua)
                .param("id", &song_id.to_string())
                .param("limit", &limit.to_string());
            let resp = client.simi_playlist(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            Ok(parse_playlist_bucket(&resp.body, "playlists"))
        })
    }

    /// 我的歌单与特殊歌单 ID 共用一次在途请求。列表会被增删改, 不跨请求缓存。
    pub(super) fn user_playlists<'a>(&'a self) -> BoxFuture<'a, ProviderResult<Vec<Playlist>>> {
        Box::pin(async move {
            let slot = self.liked_id_slot();
            let playlists = self.fetch_my_playlists().await?;
            if let Some(id) = special_id(&playlists) {
                let _ = slot.set(id);
            }
            Ok(playlists)
        })
    }

    fn liked_id_slot(&self) -> Arc<tokio::sync::OnceCell<u64>> {
        Arc::clone(
            &self
                .inner
                .read()
                .unwrap_or_else(|e| e.into_inner())
                .liked_id,
        )
    }

    async fn fetch_my_playlists(&self) -> ProviderResult<Vec<Playlist>> {
        let uid = self.uid().await?;
        let body = self
            .cached_body("user_playlist", &[("uid", uid.to_string())], || async {
                let (client, domain, ua, cookie) = self.snapshot();
                let q = make_query(&cookie, &domain, &ua)
                    .param("uid", &uid.to_string())
                    .param("limit", "200");
                let resp = client.user_playlist(&q).await.map_err(map_error)?;
                check_body(&resp.body)?;
                Ok(resp.body)
            })
            .await?;
        Ok(parse_playlist_bucket(&body, "playlist"))
    }

    /// 歌单曲目(vendor 内部先取 trackIds 再批量取详情)
    ///
    /// 走只读缓存(2026-11-28 缓存审计 P1-3): 用户「点开歌单 → 返回 → 再点开」
    /// 以及「我喜欢的音乐」在首页/我的页两处入口会把同一个 1000 首的列表取两遍
    /// (每次 = 1 次 track/all, 内部还有一次 trackIds 拉取)。缓存的是 body,
    /// 会话变更时 `ReadCache::clear` 会整体清空(口径同 playlist_detail)。
    pub(super) fn playlist_songs<'a>(
        &'a self,
        playlist_id: u64,
    ) -> BoxFuture<'a, ProviderResult<Vec<Song>>> {
        Box::pin(async move {
            if playlist_id == 0 {
                return Err(ProviderError::not_found("playlist id 为空"));
            }
            let key = cache_key(
                endpoint::PLAYLIST_TRACK_ALL,
                &[("id", playlist_id.to_string())],
            );
            let body = self
                .read_cache()
                .get_or_load(endpoint::PLAYLIST_TRACK_ALL, &key, || async {
                    let (client, domain, ua, cookie) = self.snapshot();
                    let q = make_query(&cookie, &domain, &ua).param("id", &playlist_id.to_string());
                    let resp = client.playlist_track_all(&q).await.map_err(map_error)?;
                    check_body(&resp.body)?;
                    Ok(resp.body)
                })
                .await?;
            Ok(parse_song_list(&body))
        })
    }

    /// 每日推荐歌单(需要登录; 未登录时网易云返回 301)
    pub(super) fn daily_recommend_playlists(&self) -> BoxFuture<'_, ProviderResult<Vec<Playlist>>> {
        Box::pin(async move {
            let (client, domain, ua, cookie) = self.snapshot();
            let q = make_query(&cookie, &domain, &ua);
            let resp = client.recommend_resource(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            Ok(parse_recommend_playlists(&resp.body))
        })
    }

    /// 歌单详情(歌单页头部信息)
    pub(super) fn playlist_detail(
        &self,
        playlist_id: u64,
    ) -> BoxFuture<'_, ProviderResult<PlaylistDetail>> {
        Box::pin(async move {
            let body = self.playlist_detail_body(playlist_id).await?;
            parse_playlist_detail(&body)
        })
    }

    /// 歌单曲目的 **id 序列**(服务端顺序), 分页 API 的定序依据.
    ///
    /// 与 `playlist_detail` 共用 `PLAYLIST_DETAIL` 那条缓存(同端点同 key, body 不重复取):
    /// v6 detail 自带 `n=100000` 的 `trackIds`, 所以 >1000 首的歌单也能拿到全部 id
    /// (旧的全量路径 `playlist_track_all` 缺省只取前 1000 首).
    pub(super) fn playlist_track_ids<'a>(
        &'a self,
        playlist_id: u64,
    ) -> BoxFuture<'a, ProviderResult<Vec<u64>>> {
        Box::pin(async move {
            let body = self.playlist_detail_body(playlist_id).await?;
            Ok(parse_track_ids(&body))
        })
    }

    /// `PLAYLIST_DETAIL` 的**统一出口**(只读缓存, TTL 不变): 详情页头部与分页定序共用.
    pub(super) async fn playlist_detail_body(
        &self,
        playlist_id: u64,
    ) -> ProviderResult<Arc<Value>> {
        if playlist_id == 0 {
            return Err(ProviderError::not_found("playlist id 为空"));
        }
        let (client, domain, ua, cookie) = self.snapshot();
        // 公开歌单数据(封面/曲目/播放量), 点开再返回会反复打: 走只读缓存.
        let key = cache_key(
            endpoint::PLAYLIST_DETAIL,
            &[("id", playlist_id.to_string())],
        );
        self.read_cache()
            .get_or_load(endpoint::PLAYLIST_DETAIL, &key, || async {
                let q = make_query(&cookie, &domain, &ua).param("id", &playlist_id.to_string());
                let resp = client.playlist_detail(&q).await.map_err(map_error)?;
                check_body(&resp.body)?;
                Ok(resp.body)
            })
            .await
    }

    /// 收藏/取消收藏歌单(需登录; t=1 收藏, t=2 取消)
    pub(super) fn set_playlist_subscribed(
        &self,
        playlist_id: u64,
        subscribed: bool,
    ) -> BoxFuture<'_, ProviderResult<bool>> {
        Box::pin(async move {
            let (client, q) = self.authed_query("收藏歌单需要登录").await?;
            let q = q
                .param("id", &playlist_id.to_string())
                .param("t", if subscribed { "1" } else { "2" });
            let resp = client.playlist_subscribe(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            // `subscribed` 就是 playlist_detail body 里的字段
            self.invalidate_playlist_reads();
            Ok(true)
        })
    }

    /// 任意用户的公开歌单(user/playlist). 注意: 未登录时服务端只回公开歌单,
    /// 且**不含**该用户的"我喜欢的音乐"(它是私密歌单).
    pub(super) fn user_playlists_of<'a>(
        &'a self,
        uid: u64,
        limit: u32,
    ) -> BoxFuture<'a, ProviderResult<Vec<Playlist>>> {
        Box::pin(async move {
            if uid == 0 {
                return Err(ProviderError::not_found("用户 id 为空"));
            }
            let (client, domain, ua, cookie) = self.snapshot();
            let q = make_query(&cookie, &domain, &ua)
                .param("uid", &uid.to_string())
                .param("limit", &limit.max(1).to_string());
            let resp = client.user_playlist(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            let list = resp
                .body
                .get("playlist")
                .and_then(Value::as_array)
                .cloned()
                .unwrap_or_default();
            Ok(list.iter().filter_map(parse_playlist).collect())
        })
    }

    /// 收藏曲目到歌单(需要登录)
    pub(super) fn add_to_playlist(
        &self,
        playlist_id: u64,
        track: TrackId,
    ) -> BoxFuture<'_, ProviderResult<bool>> {
        Box::pin(async move {
            if playlist_id == 0 {
                return Err(ProviderError::not_found("playlist id 为空"));
            }
            let (client, q) = self.authed_query("收藏到歌单需要登录").await?;
            let q = q
                .param("op", "add")
                .param("pid", &playlist_id.to_string())
                .param("tracks", &track.to_string());
            let resp = client.playlist_tracks(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            self.invalidate_playlist_reads();
            Ok(true)
        })
    }

    /// 心动模式没有歌单上下文时的默认歌单: "我喜欢的音乐"(specialType=5).
    /// 用户至少要有这个歌单(登录后一定有), 否则给一条能看懂的错.
    pub(super) async fn default_playlist_id(&self) -> ProviderResult<u64> {
        let uid = self.uid().await?;
        let (client, domain, ua, cookie) = self.snapshot();
        let q = make_query(&cookie, &domain, &ua)
            .param("uid", &uid.to_string())
            .param("limit", "200");
        let resp = client.user_playlist(&q).await.map_err(map_error)?;
        check_body(&resp.body)?;
        let list = resp
            .body
            .get("playlist")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        list.iter()
            .filter_map(parse_playlist)
            .find(|p| p.special)
            .map(|p| p.id)
            .ok_or_else(|| ProviderError::not_found("心动模式需要登录并至少有一个歌单"))
    }

    /// 同一会话只解析一次 specialType=5; 失败仍可重试。
    pub(super) async fn liked_playlist_id(&self) -> ProviderResult<u64> {
        self.liked_id_slot()
            .get_or_try_init(|| async {
                special_id(&self.fetch_my_playlists().await?)
                    .ok_or_else(|| ProviderError::not_found("登录后才能读取我喜欢的音乐"))
            })
            .await
            .copied()
    }
}

fn special_id(playlists: &[Playlist]) -> Option<u64> {
    playlists
        .iter()
        .find(|p| p.special && p.id != 0)
        .map(|p| p.id)
}

/// 新建歌单响应 → (id, name). id 在顶层, 老形态回退 playlist.id(2026-11-10 实测,
/// 样例见 docs/archive/api-notes-full-20261119.md). 拿不到 id 视为解析失败.
pub(crate) fn parse_created_playlist(body: &Value) -> Option<ncm_domain::CreatedPlaylist> {
    let playlist = body.get("playlist");
    let id = body
        .get("id")
        .and_then(Value::as_u64)
        .or_else(|| playlist.and_then(|p| p.get("id")).and_then(Value::as_u64))
        .unwrap_or(0);
    if id == 0 {
        return None;
    }
    let name = playlist
        .and_then(|p| p.get("name"))
        .and_then(Value::as_str)
        .or_else(|| body.get("name").and_then(Value::as_str))
        .unwrap_or_default()
        .to_string();
    Some(ncm_domain::CreatedPlaylist { id, name })
}

/// 歌单写操作(tracks add / delete)通用结果. 成功判定 = code==200;
/// add 成功时 count=接受数, 无 message; 失败给 msg/message.
pub(crate) fn parse_playlist_edit_result(body: &Value) -> ncm_domain::PlaylistEditResult {
    let code = body.get("code").and_then(Value::as_i64).unwrap_or(0);
    let message = ["message", "msg"]
        .iter()
        .find_map(|k| body.get(*k).and_then(Value::as_str))
        .map(str::to_string);
    let count = body.get("count").and_then(Value::as_u64);
    ncm_domain::PlaylistEditResult {
        code,
        message,
        count,
        ok: code == 200,
    }
}

/// 每日推荐歌单的响应形如 {code:200, recommend:[{id,name,picUrl,trackCount,...}]}
pub(crate) fn parse_recommend_playlists(body: &Value) -> Vec<Playlist> {
    body.get("recommend")
        .and_then(Value::as_array)
        .map(|arr| arr.iter().filter_map(parse_playlist).collect())
        .unwrap_or_default()
}

/// 歌单详情里的 `playlist.trackIds[].id`, 保持服务端顺序(= 歌单顺序).
/// 拿不到 `trackIds` 时返回空表(空歌单/隐私歌单不报错), 让调用方按 `total=0` 处理.
pub(crate) fn parse_track_ids(body: &Value) -> Vec<u64> {
    body.get("playlist")
        .and_then(|p| p.get("trackIds"))
        .and_then(Value::as_array)
        .map(|arr| arr.iter().filter_map(|t| u64_of(t, "id")).collect())
        .unwrap_or_default()
}

/// 只复用自带权限的完整曲目, 不把截断的 tracks 或缺权限条目当成完整歌单。
pub(super) fn parse_playlist_seed(body: &Value) -> Vec<Song> {
    let privileges = parse_privileges(body);
    body.get("playlist")
        .and_then(|p| p.get("tracks"))
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|v| {
            let id = u64_of(v, "id")?;
            if !privileges.contains_key(&id) && !v.get("privilege").is_some_and(Value::is_object) {
                return None;
            }
            let mut song = parse_song_with(v, &privileges)?;
            if !v.get("privilege").is_some_and(Value::is_object) {
                song.playable = *privileges.get(&id)?;
            }
            Some(song)
        })
        .filter(|s| !s.name.is_empty() && !s.artists.is_empty())
        .collect()
}

/// 歌单详情的响应形如 {code:200, playlist:{id,name,coverImgUrl,description,creator:{nickname},
/// trackCount,playCount,subscribed,subscribedCount,shareCount,commentCount,tags:[]}}
pub(crate) fn parse_playlist_detail(body: &Value) -> ProviderResult<PlaylistDetail> {
    let pl = body
        .get("playlist")
        .ok_or_else(|| ProviderError::not_found("playlist_detail: missing playlist"))?;
    Ok(PlaylistDetail {
        id: u64_of(pl, "id").unwrap_or(0),
        name: str_of(pl, "name").unwrap_or_default(),
        cover_url: str_of(pl, "coverImgUrl").or_else(|| str_of(pl, "picUrl")),
        description: str_of(pl, "description").unwrap_or_default(),
        creator_name: pl
            .get("creator")
            .and_then(|c| str_of(c, "nickname"))
            .unwrap_or_default(),
        creator_id: pl
            .get("creator")
            .and_then(|c| u64_of(c, "userId"))
            .or_else(|| u64_of(pl, "userId"))
            .unwrap_or(0),
        track_count: u64_of(pl, "trackCount").unwrap_or(0),
        play_count: u64_of(pl, "playCount").unwrap_or(0),
        subscribed: pl
            .get("subscribed")
            .and_then(Value::as_bool)
            .unwrap_or(false),
        subscribed_count: u64_of(pl, "subscribedCount").unwrap_or(0),
        share_count: u64_of(pl, "shareCount").unwrap_or(0),
        comment_count: u64_of(pl, "commentCount").unwrap_or(0),
        tags: pl
            .get("tags")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect()
            })
            .unwrap_or_default(),
    })
}

/// 歌单分类: {code, categories:{0:"语种",1:"风格",...}, sub:[{category:0,name:"华语"},...]}
/// 结果按 categories 的 key 顺序给出, 同一一级分类下的子分类按接口顺序.
pub(crate) fn parse_playlist_categories(body: &Value) -> Vec<PlaylistCategory> {
    let mut groups: Vec<(String, Vec<String>)> = Vec::new();
    let mut index_of = std::collections::HashMap::new();
    let categories = body.get("categories").and_then(Value::as_object);
    if let Some(cats) = categories {
        let mut keys: Vec<(&String, &Value)> = cats.iter().collect();
        // key 是 "0".."4" 的数字字符串, 按数值排才和图上的顺序一致
        keys.sort_by_key(|(k, _)| k.parse::<u32>().unwrap_or(u32::MAX));
        for (k, v) in keys {
            let name = v.as_str().unwrap_or(k).to_string();
            index_of.insert(k.clone(), groups.len());
            groups.push((name, Vec::new()));
        }
    }
    if let Some(subs) = body.get("sub").and_then(Value::as_array) {
        for sub in subs {
            let name = str_of(sub, "name").unwrap_or_default();
            if name.is_empty() {
                continue;
            }
            let key = sub
                .get("category")
                .map(|c| c.to_string().trim_matches('"').to_string())
                .unwrap_or_default();
            match index_of.get(&key) {
                Some(&i) => groups[i].1.push(name),
                None => groups.push((String::new(), vec![name])),
            }
        }
    }
    groups
        .into_iter()
        .filter(|(group, subs)| !group.is_empty() && !subs.is_empty())
        .map(|(group, subs)| PlaylistCategory { group, subs })
        .collect()
}

/// 歌单桶: {code, playlists:[{id,name,coverImgUrl,trackCount}]}
pub(crate) fn parse_playlist_bucket(body: &Value, key: &str) -> Vec<Playlist> {
    body.get(key)
        .and_then(Value::as_array)
        .map(|arr| arr.iter().filter_map(parse_playlist).collect())
        .unwrap_or_default()
}
