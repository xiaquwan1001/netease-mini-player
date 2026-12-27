//! 评论域: 评论列表/热门/楼层/回复/点赞/分享.

use super::*;
use ncm_api_rs::Query;

impl NeteaseProvider {
    /// 评论点赞: vendor 用 (type,id) 拼 threadId, 这里反解 threadId
    pub(crate) fn like_comment<'a>(
        &'a self,
        thread_id: &'a str,
        comment_id: u64,
        liked: bool,
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async move {
            let (resource_type, owner) = split_thread_id(thread_id).ok_or_else(|| {
                ProviderError::unsupported(format!("无法识别的 threadId: {thread_id}"))
            })?;
            let (client, q) = self.authed_query("点赞评论需要登录").await?;
            let q = q
                .param("type", resource_type)
                .param("id", &owner)
                .param("cid", &comment_id.to_string())
                .param("t", if liked { "1" } else { "0" });
            let resp = client.comment_like(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            Ok(true)
        })
    }

    /// 楼层回复: 某条评论下的回复列表
    pub(crate) fn comment_replies<'a>(
        &'a self,
        thread_id: &'a str,
        parent_comment_id: u64,
        limit: u32,
    ) -> BoxFuture<'a, ProviderResult<CommentPage>> {
        Box::pin(async move {
            let (resource_type, owner) = split_thread_id(thread_id).ok_or_else(|| {
                ProviderError::unsupported(format!("无法识别的 threadId: {thread_id}"))
            })?;
            let (client, domain, ua, cookie) = self.snapshot();
            let q = make_query(&cookie, &domain, &ua)
                .param("type", resource_type)
                .param("id", &owner)
                .param("parentCommentId", &parent_comment_id.to_string())
                .param("limit", &limit.to_string());
            let resp = client.comment_floor(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            let mut page = parse_comment_floor(&resp.body)?;
            page.thread_id = thread_id.to_string();
            Ok(page)
        })
    }

    /// 回复评论(需要登录)
    pub(crate) fn reply_comment<'a>(
        &'a self,
        thread_id: &'a str,
        comment_id: u64,
        content: &'a str,
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async move {
            let content = content.trim();
            if content.is_empty() {
                return Err(ProviderError::internal("回复内容不能为空"));
            }
            let (client, domain, ua, cookie) = self.snapshot();
            if !cookie.contains("MUSIC_U=") {
                return Err(ProviderError::auth("回复评论需要登录"));
            }
            // 主路: eapi 的老写接口(/api/resource/comments/{add,reply}), 与 api-enhanced
            // 旧版一致; 实测 weapi 的 /api/v1/resource/comments/reply 在**动态**(A_EV_2_*)
            // 上回 code=404, 而动态的评论读接口就在 /api/v1/resource/comments/{threadId}。
            let (path, data) = if comment_id == 0 {
                (
                    "/api/resource/comments/add",
                    serde_json::json!({
                        "threadId": thread_id,
                        "content": content,
                        "resourceType": "0",
                    }),
                )
            } else {
                (
                    "/api/resource/comments/reply",
                    serde_json::json!({
                        "threadId": thread_id,
                        "commentId": comment_id.to_string(),
                        "content": content,
                        "resourceType": "0",
                    }),
                )
            };
            let resp = client
                .request(path, data.clone(), write_option(&cookie, &domain, &ua))
                .await
                .map_err(map_error)?;
            // 老路不认这条资源(实测动态回 404)时回退 weapi 新版路径; 只有 404 才回退,
            // 其它错误(频率/内容)回退也发不出去, 反而可能重复发
            if resp.body.get("code").and_then(Value::as_i64) == Some(404) {
                let q = make_query(&cookie, &domain, &ua)
                    .param("threadId", thread_id)
                    .param("commentId", &comment_id.to_string())
                    .param("content", content);
                let retry = client.comment_reply(&q).await.map_err(map_error)?;
                if let Err(mut e) = check_body(&retry.body) {
                    // 带上请求上下文: 评论写失败只报 code 没法定位是哪条资源/哪一层
                    e.detail = format!(
                        "{}(eapi {path} 与 weapi 回退均失败, threadId={thread_id}, commentId={comment_id})",
                        e.detail
                    );
                    return Err(e);
                }
                return Ok(true);
            }
            if let Err(mut e) = check_body(&resp.body) {
                e.detail = format!(
                    "{}(写评论 {path}, threadId={thread_id}, commentId={comment_id})",
                    e.detail
                );
                return Err(e);
            }
            Ok(true)
        })
    }

    /// 删除自己的评论(需要登录)
    pub(crate) fn delete_comment<'a>(
        &'a self,
        thread_id: &'a str,
        comment_id: u64,
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async move {
            let (client, q) = self.authed_query("删除评论需要登录").await?;
            let q = q
                .param("threadId", thread_id)
                .param("commentId", &comment_id.to_string());
            let resp = client.comment_delete(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            Ok(true)
        })
    }

    /// 评论列表: vendor 按 kind 分派到不同资源端点(song/playlist/album/podcast)
    pub(crate) fn comments<'a>(
        &'a self,
        kind: &'a str,
        id: u64,
        limit: u32,
        offset: u32,
    ) -> BoxFuture<'a, ProviderResult<CommentPage>> {
        self.comments_with_sort(kind, id, limit, offset, None)
    }

    /// 评论列表 + 排序(2026-11-23, 2026-12-12 换端点):
    /// `sort` = None/0 推荐 · 1 热度 · 2 时间(最新在前)。
    ///
    /// **老端点的 `sortType` 是死的**: 实测(Rust CLI `ncm comments song 186016 5 --sort 2`,
    /// 2026-12-12)在 `R_SO_4_/R_PL_0_/...` 上无论是 weapi 还是 eapi、body 还是 query、
    /// int 还是 string, sortType=1/2/3 的首屏与不带排序逐条相同 —— vendor 的透传没错,
    /// 是服务端不认。真正带排序语义的是 eapi 新版端点
    /// `/api/v1/resource/comments/{threadId}`(见 [Self::comments_new]), 所以
    /// `sort != 0` 一律改走那条路。
    pub(crate) fn comments_with_sort<'a>(
        &'a self,
        kind: &'a str,
        id: u64,
        limit: u32,
        offset: u32,
        sort: Option<u32>,
    ) -> BoxFuture<'a, ProviderResult<CommentPage>> {
        // 0 = 推荐, 与老行为逐位一致; 其余档位换新版端点(1 热度 / 2 时间)。
        // 这条老签名只有 offset, 换算成 pageNo(第一页起)、cursor 恒 0;
        // 要 cursor 翻页的调用方(UI 的「时间」档)直接走 [Self::comments_new]。
        if let Some(s) = sort.filter(|s| *s != 0) {
            let page = offset.checked_div(limit).map_or(1, |p| p + 1);
            return self.comments_new(kind, id, limit, page, 0, s);
        }
        Box::pin(async move {
            let (client, domain, ua, cookie) = self.snapshot();
            let q = make_query(&cookie, &domain, &ua)
                .param("id", &id.to_string())
                .param("limit", &limit.to_string())
                .param("offset", &offset.to_string());
            let resp = match kind {
                "song" => client.comment_music(&q).await,
                "playlist" => client.comment_playlist(&q).await,
                "album" => client.comment_album(&q).await,
                "podcast" => client.comment_dj(&q).await,
                // MV(R_MV_5_) / 视频(R_VI_62_)评论区: 形状与歌曲评论一致, 复用 parse_comments
                "mv" => client.comment_mv(&q).await,
                "video" => client.comment_video(&q).await,
                other => {
                    return Err(ProviderError::unsupported(format!(
                        "comments: 未知资源类型 {other} (应为 song|playlist|album|podcast)"
                    )));
                }
            };
            let resp = resp.map_err(map_error)?;
            check_body(&resp.body)?;
            let mut page = parse_comments(&resp.body)?;
            page.thread_id = thread_id_for(kind, id).unwrap_or_default();
            Ok(page)
        })
    }

    /// 新版评论端点(eapi `/api/v1/resource/comments/{threadId}`): **真正**带排序语义的
    /// 那条路(老端点的 sortType 被服务端忽略, 见 [Self::comments_with_sort])。
    ///
    /// `sort` 是 UI 的档位(1 热度 / 2 时间), 透传成新端点的 `sortType = sort + 1`
    /// (1 推荐 / 2 热度 / 3 时间)。翻页是 **pageNo + cursor** 两件: `page` 从 1 起,
    /// `cursor` 是上一页最后一条的 `time`(13 位毫秒, 第一页传 0) —— 文档明说
    /// `sortType=3` 且非第一页时要带 cursor。两个值都从 FFI 显式传进来(u64, 不许
    /// 用 u32 截断毫秒时间戳); 老签名只有 `offset` 的路径走 [Self::comments_with_sort]
    /// 换算成 pageNo(page = offset/limit + 1, cursor 恒 0)。
    pub(crate) fn comments_new<'a>(
        &'a self,
        kind: &'a str,
        id: u64,
        limit: u32,
        page: u32,
        cursor: u64,
        sort: u32,
    ) -> BoxFuture<'a, ProviderResult<CommentPage>> {
        Box::pin(async move {
            let thread_id = thread_id_for(kind, id).ok_or_else(|| {
                ProviderError::unsupported(format!("comments_new: 未知资源类型 {kind}"))
            })?;
            let (resource_type, _owner) = split_thread_id(&thread_id).ok_or_else(|| {
                ProviderError::unsupported(format!("comments_new: 无法识别的 threadId {thread_id}"))
            })?;
            let (client, domain, ua, cookie) = self.snapshot();
            let q = build_comments_new_query(
                &cookie,
                &domain,
                &ua,
                resource_type,
                id,
                limit,
                page,
                cursor,
                sort,
            );
            let resp = client.comment_new(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            let mut page = parse_comments_new(&resp.body)?;
            page.thread_id = thread_id;
            Ok(page)
        })
    }

    /// 精彩评论(单独接口). threadId 反解出 vendor 的 type + id, 再按资源查。
    /// 动态(A_EV_2_)的 id 段是 `eventId_userId`, 热门接口只认 eventId, 这里不支持。
    pub(crate) fn hot_comments<'a>(
        &'a self,
        thread_id: &'a str,
        limit: u32,
        offset: u32,
    ) -> BoxFuture<'a, ProviderResult<CommentPage>> {
        Box::pin(async move {
            let (ty, rid) = split_thread_id(thread_id).ok_or_else(|| {
                ProviderError::unsupported(format!("hot_comments: 无法识别的 threadId {thread_id}"))
            })?;
            if ty == "6" {
                return Err(ProviderError::unsupported(
                    "hot_comments: 动态暂不支持热门评论",
                ));
            }
            let (client, domain, ua, cookie) = self.snapshot();
            let q = make_query(&cookie, &domain, &ua)
                .param("type", ty)
                .param("id", &rid)
                .param("limit", &limit.to_string())
                .param("offset", &offset.to_string());
            let resp = client.comment_hot(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            let mut page = parse_comments(&resp.body)?;
            page.thread_id = thread_id.to_string();
            Ok(page)
        })
    }

    /// 评论统计(实测: vendor comment_info_list = /api/resource/commentInfo/list, weapi).
    /// 入参是 type(资源类型数字) + ids(逗号分隔), **不是 threadId** —— 传 threadId 只会拿到空数组;
    /// 这里用 split_thread_id 把 threadId 反解成 (type, id). 动态(A_EV_2_)的 id 段是
    /// `eventId_userId`, 该接口不认, 直接 unsupported.
    pub(crate) fn comment_stats<'a>(
        &'a self,
        thread_id: &'a str,
    ) -> BoxFuture<'a, ProviderResult<CommentStats>> {
        Box::pin(async move {
            let (ty, rid) = split_thread_id(thread_id).ok_or_else(|| {
                ProviderError::unsupported(format!(
                    "comment_stats: 无法识别的 threadId {thread_id}"
                ))
            })?;
            if ty == "6" {
                return Err(ProviderError::unsupported(
                    "comment_stats: 动态暂不支持评论统计",
                ));
            }
            let (client, domain, ua, cookie) = self.snapshot();
            let q = make_query(&cookie, &domain, &ua)
                .param("type", ty)
                .param("ids", &rid);
            let resp = client.comment_info_list(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            parse_comment_stats(&resp.body, thread_id)
        })
    }

    /// 分享资源到动态(需登录). kind 直接透传接口 type(song/playlist/album/podcast)
    pub(crate) fn share_resource<'a>(
        &'a self,
        kind: &'a str,
        id: u64,
        msg: &'a str,
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async move {
            let (client, q) = self.authed_query("分享到动态需要登录").await?;
            let q = q
                .param("type", kind)
                .param("id", &id.to_string())
                .param("msg", msg);
            let resp = client.share_resource(&q).await.map_err(map_error)?;
            check_body(&resp.body)?;
            Ok(true)
        })
    }
}

/// 资源类型 → 评论 threadId 前缀(与 vendor 的 RESOURCE_TYPE_MAP 对齐)
pub fn thread_id_for(kind: &str, id: u64) -> Option<String> {
    let prefix = match kind {
        "song" => "R_SO_4_",
        "mv" => "R_MV_5_",
        "playlist" => "A_PL_0_",
        "album" => "R_AL_3_",
        "podcast" | "djradio" => "A_DJ_1_",
        "video" => "R_VI_62_",
        "event" => "A_EV_2_",
        "program" => "A_DR_14_",
        _ => return None,
    };
    Some(format!("{prefix}{id}"))
}

/// threadId → (vendor 的 type 参数, id 段). 用于点赞/楼层这类"只吃 type+id"的接口.
/// 动态的 threadId 是 A_EV_2_<eventId>_<userId>, id 段要原样保留这两段.
pub(crate) fn split_thread_id(thread_id: &str) -> Option<(&'static str, String)> {
    const MAP: &[(&str, &str)] = &[
        ("R_SO_4_", "0"),
        ("R_MV_5_", "1"),
        ("A_PL_0_", "2"),
        ("R_AL_3_", "3"),
        ("A_DJ_1_", "4"),
        ("R_VI_62_", "5"),
        ("A_EV_2_", "6"),
        ("A_DR_14_", "7"),
    ];
    for (prefix, ty) in MAP {
        if let Some(rest) = thread_id.strip_prefix(prefix) {
            if rest.is_empty() {
                return None;
            }
            return Some((ty, rest.to_string()));
        }
    }
    None
}

/// 楼层回复: {code, data:{comments:[...], hasMore, time}}
pub(crate) fn parse_comment_floor(body: &Value) -> ProviderResult<CommentPage> {
    let data = body.get("data").unwrap_or(body);
    let arr = data.get("comments").and_then(Value::as_array);
    let Some(arr) = arr else {
        return Ok(CommentPage::default());
    };
    Ok(CommentPage {
        comments: arr.iter().filter_map(|v| parse_comment(v, false)).collect(),
        total: u64_of(data, "total").unwrap_or(0),
        has_more: data
            .get("hasMore")
            .and_then(Value::as_bool)
            .unwrap_or(false),
        thread_id: String::new(),
    })
}

/// 评论条目形如 {commentId, user:{nickname,avatarUrl}, content, time, likedCount, liked}
pub(crate) fn parse_comment(v: &Value, hot: bool) -> Option<Comment> {
    let id = u64_of(v, "commentId")?;
    let user = v.get("user");
    Some(Comment {
        id,
        user_id: user.and_then(|u| u64_of(u, "userId")).unwrap_or(0),
        user_name: user.and_then(|u| str_of(u, "nickname")).unwrap_or_default(),
        avatar_url: user.and_then(|u| str_of(u, "avatarUrl")),
        content: str_of(v, "content").unwrap_or_default(),
        time_ms: u64_of(v, "time").unwrap_or(0),
        liked_count: u64_of(v, "likedCount").unwrap_or(0),
        liked: v.get("liked").and_then(Value::as_bool).unwrap_or(false),
        reply_count: v
            .get("showFloorComment")
            .and_then(|f| u64_of(f, "replyCount"))
            .or_else(|| u64_of(v, "replyCount"))
            .unwrap_or(0),
        // 精彩评论的 ipLocation.location 是空串, 只有普通评论才有归属地
        ip_location: v
            .get("ipLocation")
            .and_then(|ip| str_of(ip, "location"))
            .map(|s| s.trim().to_string())
            .unwrap_or_default(),
        hot,
        // 楼层/回复: beReplied[0] 是被回复的那条(可能有多个, 取第一个即可满足展示)
        replied_to: v
            .get("beReplied")
            .and_then(Value::as_array)
            .and_then(|a| a.first())
            .and_then(|r| r.get("user"))
            .and_then(|u| str_of(u, "nickname"))
            .filter(|s| !s.trim().is_empty()),
        parent_id: u64_of(v, "parentCommentId").unwrap_or(0),
    })
}

/// 评论列表的响应形如 {code:200, total, more, hotComments:[...], comments:[...]}
/// 精彩评论在前(hotComments), 其后是最新评论, 按 commentId 去重.
pub(crate) fn parse_comments(body: &Value) -> ProviderResult<CommentPage> {
    let mut seen = std::collections::HashMap::new();
    let mut comments: Vec<Comment> = Vec::new();
    for (key, hot) in [("hotComments", true), ("comments", false)] {
        let Some(arr) = body.get(key).and_then(Value::as_array) else {
            continue;
        };
        for v in arr {
            let Some(c) = parse_comment(v, hot) else {
                continue;
            };
            match seen.get(&c.id).copied() {
                Some(idx) => {
                    // 同一条评论在热评和最新里各出现一次: 保留先到的(hot 版),
                    // 但热评常常没有 IP 归属地, 从后面那份补上
                    let existing: &mut Comment = &mut comments[idx];
                    if existing.ip_location.is_empty() {
                        existing.ip_location = c.ip_location;
                    }
                }
                None => {
                    seen.insert(c.id, comments.len());
                    comments.push(c);
                }
            }
        }
    }
    Ok(CommentPage {
        thread_id: String::new(),
        comments,
        total: u64_of(body, "total").unwrap_or(0),
        // 普通评论页用 more, 热门评论页(comment_hot)用 hasMore
        has_more: body
            .get("more")
            .or_else(|| body.get("hasMore"))
            .and_then(Value::as_bool)
            .unwrap_or(false),
    })
}

/// 新版评论端点(eapi `/api/v1/resource/comments/{threadId}`)的响应形如
/// {code:200, total, more, comments:[...], hotComments:[...], moreHot, isMusician}
///
/// 与老端点的区别(2026-12-12 实测晴天 186016):
/// - 主列表 `comments` 就是**当前排序的纯列表**(不带精彩评论), `hotComments` 单独一节;
/// - 分页只有 `more`(bool), 没有 `hasMore`; 没有 `offset` 这几页的呼吸;
/// - 每条的字段名与老端点一致(commentId/user/content/time/likedCount/liked/beReplied/
///   ipLocation/parentCommentId), 所以条目继续走 [parse_comment];
/// - `showFloorComment` 在新端点里实测为 null(2026-12-12 再核: **老端点**的列表响应里
///   也同样是 null —— 即 `replyCount` 在这两条路上都是 0, 不是换端点带来的损失);
///   哪天服务端开始给了, [parse_comment] 原样读得到(`showFloorComment.replyCount`)。
pub(crate) fn parse_comments_new(body: &Value) -> ProviderResult<CommentPage> {
    let comments = body
        .get("comments")
        .and_then(Value::as_array)
        .map(|arr| arr.iter().filter_map(|v| parse_comment(v, false)).collect())
        .unwrap_or_default();
    Ok(CommentPage {
        thread_id: String::new(),
        comments,
        total: u64_of(body, "total").unwrap_or(0),
        has_more: body.get("more").and_then(Value::as_bool).unwrap_or(false),
    })
}

/// 评论统计(comment_info_list = /api/resource/commentInfo/list)的响应形如
///   {code:200, data:[{commentCount, commentCountDesc, commentUpgraded, comments, latestLikedUsers,
///                     liked, likedCount, musicianSaidCount, resourceId, resourceType, shareCount, threadId}]}
/// 实测要点:
/// - `data` 是**数组**(一个请求 id 对应一项), 这里只发一个 id, 取第一项;
/// - **没有 subscribedCount / hotCount**, 别按文档补齐字段;
/// - `data` 缺失、空数组、空对象都当"全 0"返回(用请求的 threadId 兜底), 不报错也不 panic ——
///   评论数缺失不该让整个详情页失败;
/// - 服务端回显的 threadId 优先(与请求一致), 缺失时用入参兜底.
pub(crate) fn parse_comment_stats(body: &Value, thread_id: &str) -> ProviderResult<CommentStats> {
    let first = body
        .get("data")
        .and_then(|d| match d {
            Value::Array(arr) => arr.first(),
            Value::Object(_) => Some(d),
            _ => None,
        })
        .filter(|v| v.is_object());
    let Some(v) = first else {
        return Ok(CommentStats {
            thread_id: thread_id.to_string(),
            ..Default::default()
        });
    };
    Ok(CommentStats {
        thread_id: str_of(v, "threadId")
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| thread_id.to_string()),
        resource_id: u64_of(v, "resourceId").unwrap_or(0),
        comment_count: u64_of(v, "commentCount").unwrap_or(0),
        comment_count_desc: str_of(v, "commentCountDesc").unwrap_or_default(),
        share_count: u64_of(v, "shareCount").unwrap_or(0),
        liked_count: u64_of(v, "likedCount").unwrap_or(0),
        liked: v.get("liked").and_then(Value::as_bool).unwrap_or(false),
        musician_said_count: u64_of(v, "musicianSaidCount").unwrap_or(0),
        comment_upgraded: v
            .get("commentUpgraded")
            .and_then(Value::as_bool)
            .unwrap_or(false),
    })
}

/// 构造新版评论端点(eapi)的查询参数 —— 抽成纯函数, 让「档位→sortType」与
/// 「cursor 不截断 / 第一页不带」这两条口径可单测(2026-12-12 回归: 老端点的
/// sortType 被服务端忽略, UI 的「全部/热门/时间」切换曾因此完全不生效)。
#[allow(clippy::too_many_arguments)]
pub(crate) fn build_comments_new_query(
    cookie: &str,
    domain: &Option<String>,
    ua: &Option<String>,
    resource_type: &str,
    id: u64,
    limit: u32,
    page: u32,
    cursor: u64,
    sort: u32,
) -> Query {
    let page_no = page.max(1);
    let mut q = make_query(cookie, domain, ua)
        .param("type", resource_type)
        .param("id", &id.to_string())
        .param("limit", &limit.to_string())
        .param("page", &page_no.to_string())
        .param("sortType", &(sort + 1).to_string());
    if cursor > 0 {
        q = q.param("cursor", &cursor.to_string());
    }
    q
}

#[cfg(test)]
mod query_tests {
    use super::*;

    #[test]
    fn comments_new_query_maps_sort_heat_and_time_to_sort_type() {
        // UI 档位 1=热度 → sortType=2; 2=时间 → sortType=3(见函数文档)
        let heat = build_comments_new_query("", &None, &None, "1", 186016, 20, 1, 0, 1);
        assert_eq!(heat.get("sortType"), Some("2"));
        let latest = build_comments_new_query("", &None, &None, "1", 186016, 20, 1, 0, 2);
        assert_eq!(latest.get("sortType"), Some("3"));
        assert_eq!(latest.get("type"), Some("1"));
        assert_eq!(latest.get("id"), Some("186016"));
        assert_eq!(latest.get("limit"), Some("20"));
        assert_eq!(latest.get("page"), Some("1"));
    }

    #[test]
    fn comments_new_query_clamps_page_and_keeps_13_digit_cursor() {
        let first = build_comments_new_query("", &None, &None, "1", 1, 20, 0, 0, 2);
        assert_eq!(first.get("page"), Some("1"), "page 从 1 起, 0 兜底成 1");
        assert_eq!(first.get("cursor"), None, "第一页不带 cursor");

        // 13 位毫秒时间戳必须原样透传(不许 u32 截断)
        let cursor = 1_618_057_027_143u64;
        let second = build_comments_new_query("", &None, &None, "1", 1, 20, 3, cursor, 2);
        assert_eq!(second.get("page"), Some("3"));
        assert_eq!(second.get("cursor"), Some("1618057027143"));
    }
}
