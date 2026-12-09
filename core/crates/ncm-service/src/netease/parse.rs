//! 响应 JSON -> domain 类型的共享 parse 辅助(字段提取/歌曲/歌单/专辑/权益).

use super::*;

pub(super) fn u64_of(v: &Value, key: &str) -> Option<u64> {
    v.get(key).and_then(|x| {
        x.as_u64()
            .or_else(|| x.as_str().and_then(|s| s.parse().ok()))
    })
}

pub(super) fn str_of(v: &Value, key: &str) -> Option<String> {
    v.get(key).and_then(Value::as_str).map(str::to_string)
}

/// 同一个字段既可能是字符串也可能是数字时用它(服务端两种都给过).
///
/// 云盘上传踩过: `/api/nos/token/alloc` 的 `resourceId` 是**数字**, 用 [`str_of`] 只剩空串,
/// 于是 info/v2 缺 resourceId 直接回 `{"code":400,"songId":"0"}`(2026-11-19 实测复现)。
/// 数字按十进制原样转字符串(不丢精度), 字符串原样返回(十六进制 songId 不能被当数字解析)。
pub(super) fn str_or_num_of(v: &Value, key: &str) -> Option<String> {
    v.get(key).and_then(|x| {
        x.as_str()
            .map(str::to_string)
            .or_else(|| x.as_u64().map(|n| n.to_string()))
    })
}

/// 计数容错: 数字 / 数字字符串 / 浮点(整数值) 都认.
///
/// `playCount` 这类计数上游不同通道/版本给过数字、数字字符串、浮点三种形态;
/// 只认 [`u64_of`] 会把后两种读成 0, 界面上就是「0 次」。非整数值(如 283.4)
/// 不当计数, 回 None 由调用方兜底成 0 —— 绝不四舍五入去猜。
pub(super) fn u64_count_of(v: &Value, key: &str) -> Option<u64> {
    let x = v.get(key)?;
    if let Some(n) = x.as_u64() {
        return Some(n);
    }
    let f = x
        .as_f64()
        .or_else(|| x.as_str().and_then(|s| s.trim().parse::<f64>().ok()))?;
    if f.is_finite() && f >= 0.0 && f.fract() == 0.0 {
        Some(f as u64)
    } else {
        None
    }
}

pub(super) fn u32_of(v: &Value, key: &str) -> Option<u32> {
    u64_of(v, key).and_then(|n| u32::try_from(n).ok())
}

/// lastRank 是 i32(服务器用 -1 表示新上榜), 与其它计数不同
pub(super) fn i32_of(v: &Value, key: &str) -> Option<i32> {
    v.get(key)
        .and_then(|x| {
            x.as_i64()
                .or_else(|| x.as_str().and_then(|s| s.parse().ok()))
        })
        .and_then(|n| i32::try_from(n).ok())
}

/// 从响应里收集 `privileges[]`(key=曲目 id). 搜索/详情/歌单各接口给的位置不同,
/// 有的直接内嵌在 song 上(`privilege`), 两种都认。
pub(super) fn parse_privileges(body: &Value) -> std::collections::HashMap<u64, bool> {
    let mut map = std::collections::HashMap::new();
    let arrays = [
        body.get("privileges").and_then(Value::as_array),
        body.get("result")
            .and_then(|r| r.get("privileges"))
            .and_then(Value::as_array),
        body.get("data")
            .and_then(|d| d.get("privileges"))
            .and_then(Value::as_array),
    ];
    for arr in arrays.into_iter().flatten() {
        for p in arr {
            if let Some(id) = u64_of(p, "id") {
                map.insert(id, privilege_playable(p));
            }
        }
    }
    map
}

/// st < 0 就是"这首在你这儿没版权/已下架"(实测 -200 最常见), pl=0 表示不可播。
pub(super) fn privilege_playable(p: &Value) -> bool {
    let st = p.get("st").and_then(Value::as_i64).unwrap_or(0);
    if st < 0 {
        return false;
    }
    match p.get("pl").and_then(Value::as_i64) {
        // 匿名/未登录时 VIP 曲目 pl=0, 但那只是"要会员", 仍属可播范畴
        Some(_) => true,
        None => true,
    }
}

pub(super) fn parse_song_with(
    v: &Value,
    privileges: &std::collections::HashMap<u64, bool>,
) -> Option<Song> {
    let id = u64_of(v, "id")?;
    // 优先级: song 自带的 privilege > 响应级 privileges[] > 默认可播
    let playable = v
        .get("privilege")
        .map(privilege_playable)
        .or_else(|| privileges.get(&id).copied())
        .unwrap_or(true);
    let artists = v
        .get("ar")
        .or_else(|| v.get("artists"))
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .map(|a| Artist {
                    id: u64_of(a, "id").unwrap_or(0),
                    name: str_of(a, "name").unwrap_or_default(),
                    avatar_url: str_of(a, "picUrl")
                        .or_else(|| str_of(a, "img1v1Url"))
                        .filter(|s| !s.is_empty()),
                })
                .collect()
        })
        .unwrap_or_default();
    let album = v.get("al").or_else(|| v.get("album")).map(|a| Album {
        id: u64_of(a, "id").unwrap_or(0),
        name: str_of(a, "name").unwrap_or_default(),
        pic_url: str_of(a, "picUrl").or_else(|| str_of(a, "pic_url")),
    });
    Some(Song {
        id: TrackId::new(id),
        name: str_of(v, "name").unwrap_or_default(),
        artists,
        album,
        duration_ms: u64_of(v, "dt")
            .or_else(|| u64_of(v, "duration"))
            .unwrap_or(0),
        fee: v.get("fee").and_then(Value::as_i64),
        playable,
    })
}

/// 详情类接口(body 里 songs[] + privileges[])统一走这个
/// 单曲喜欢状态 + 喜欢总数(`/api/song/like/get`): `{code, liked, likedCount}`.
///
/// 字段缺失一律按"没喜欢/0 人"兜底, 不报错 —— 计数是装饰信息, 缺了不该让菜单失败.
pub(super) fn parse_song_like_state(body: &Value) -> SongLikeState {
    SongLikeState {
        liked: body.get("liked").and_then(Value::as_bool).unwrap_or(false),
        liked_count: u64_of(body, "likedCount").unwrap_or(0),
    }
}

pub(super) fn parse_song_list(body: &Value) -> Vec<Song> {
    let privileges = parse_privileges(body);
    body.get("songs")
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(|s| parse_song_with(s, &privileges))
                .collect()
        })
        .unwrap_or_default()
}

/// 用户歌单列表里的一项. specialType=5 是"我喜欢的音乐"。
pub(super) fn parse_playlist(v: &Value) -> Option<Playlist> {
    let id = u64_of(v, "id")?;
    Some(Playlist {
        id,
        name: str_of(v, "name").unwrap_or_default(),
        cover_url: str_of(v, "coverImgUrl")
            .or_else(|| str_of(v, "coverUrl"))
            .or_else(|| str_of(v, "picUrl")),
        track_count: u64_of(v, "trackCount").unwrap_or(0),
        special: v.get("specialType").and_then(Value::as_i64) == Some(5),
        // "创建 / 收藏" 的区分: 接口字段 subscribed(true = 收藏的). 部分端点不给, 按创建侧处理.
        subscribed: v
            .get("subscribed")
            .and_then(Value::as_bool)
            .unwrap_or(false),
    })
}

pub(super) fn artists_line_of(v: &Value) -> String {
    v.get("artists")
        .or_else(|| v.get("ar"))
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(|a| a.get("name").and_then(Value::as_str))
                // 空名直接丢掉: 不过滤会拼出 "A /  / B"(云盘条目曾经的真实 bug)
                .filter(|n| !n.is_empty())
                .collect::<Vec<_>>()
                .join(" / ")
        })
        .unwrap_or_default()
}

/// 地区简写 → 新歌接口的 areaId(服务端枚举, 实测只有这五个有货)
pub(super) fn song_area_id(area: &str) -> i64 {
    match area {
        "zh" => 7,
        "jp" => 8,
        "kr" => 16,
        "ea" => 96,
        _ => 0,
    }
}

/// 地区简写 → 新碟接口的 area 参数
pub(super) fn album_area_code(area: &str) -> &'static str {
    match area {
        "zh" => "ZH",
        "jp" => "JP",
        "kr" => "KR",
        "ea" => "EA",
        _ => "ALL",
    }
}

/// 转发/动态载荷里的首图: pics[].picUrl|urlCommon
pub(super) fn pics_of(v: &Value) -> Option<String> {
    v.get("pics")
        .and_then(Value::as_array)
        .and_then(|p| p.first())
        .and_then(|p| str_of(p, "picUrl").or_else(|| str_of(p, "urlCommon")))
}

/// 网易部分接口给秒级时间戳(10 位), 统一归一成毫秒.
/// 阈值 1e11(约 5138 年的秒数 / 1973 年的毫秒数), 两侧都不会误伤.
pub(super) fn normalize_ms(t: u64) -> u64 {
    if t > 0 && t < 100_000_000_000 {
        t * 1000
    } else {
        t
    }
}

/// 收藏的专辑: {code, data:[{id,name,picUrl,artist:{name},size,subTime}], hasMore}
pub(crate) fn parse_album_items(body: &Value) -> Vec<AlbumItem> {
    body.get("data")
        .or_else(|| body.get("albums"))
        .and_then(Value::as_array)
        .map(|arr| arr.iter().filter_map(parse_album_item).collect())
        .unwrap_or_default()
}

/// 单个专辑对象(收藏专辑/最近播放专辑/新碟共用)
pub(crate) fn parse_album_item(v: &Value) -> Option<AlbumItem> {
    let id = u64_of(v, "id")?;
    let name = str_of(v, "name")?;
    if name.is_empty() {
        return None;
    }
    Some(AlbumItem {
        id,
        name,
        cover_url: str_of(v, "picUrl")
            .or_else(|| str_of(v, "coverImgUrl"))
            .filter(|s| s.starts_with("http")),
        artist: v
            .get("artist")
            .and_then(|a| str_of(a, "name"))
            .or_else(|| {
                v.get("artists").and_then(|a| {
                    a.as_array()
                        .and_then(|arr| arr.first())
                        .and_then(|x| str_of(x, "name"))
                })
            })
            .unwrap_or_default(),
        track_count: u64_of(v, "size")
            .or_else(|| u64_of(v, "trackCount"))
            .unwrap_or(0),
    })
}

/// 图片地址归一: 绝对 http(s) 原样返回, `yyimgs/<hash>/<id>` 这类**相对路径**
/// 补成 CDN 绝对地址(实测 `https://p1.music.126.net/<hash>/<id>.jpg` 200)。
///
/// `style_list` / `style_preference` 的 `picUrl` 就是这种相对路径; 以前一律丢弃,
/// 于是推荐页的「风格推荐」全是钢琴占位图标(2026-11 用户报的回归)。
pub(super) fn image_url(raw: Option<&str>) -> Option<String> {
    let s = raw?.trim();
    if s.is_empty() {
        return None;
    }
    if s.starts_with("http://") || s.starts_with("https://") {
        return Some(s.to_string());
    }
    // CDN 上真正的路径不含 "yyimgs/" 这一层, 也不带扩展名(默认 .jpg)
    let path = s.trim_start_matches('/');
    let path = path.strip_prefix("yyimgs/").unwrap_or(path);
    if path.is_empty() {
        return None;
    }
    let has_ext = path
        .rsplit('/')
        .next()
        .map(|name| name.contains('.'))
        .unwrap_or(false);
    Some(if has_ext {
        format!("https://p1.music.126.net/{path}")
    } else {
        format!("https://p1.music.126.net/{path}.jpg")
    })
}

/// 最近播放(专辑/歌单/电台)的响应形状: {code, data:{list:[{data:{...}}]}}
/// 只留下每条记录的 data 对象, 由各类型的解析器处理.
pub(crate) fn recent_items(body: &Value) -> Vec<Value> {
    body.get("data")
        .and_then(|d| d.get("list"))
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(|it| it.get("data").cloned().filter(|d| d.is_object()))
                .collect()
        })
        .unwrap_or_default()
}
