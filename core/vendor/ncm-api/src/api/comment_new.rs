use super::Query;
use crate::error::Result;
/// 新版评论接口
/// 对应 Node.js module/comment_new.js
///
/// 本地新增(2026-12-12, v0.50 评论区排序修复): 老端点
/// `/api/v1/resource/comments/R_SO_4_x` 的 `sortType` 实测**被服务端忽略**
/// (sort=1/2 与不带排序逐条相同), 真正带排序语义的是这个 eapi 端点:
/// `sortType` 1 推荐 / 2 热度 / 3 时间, `sortType=3` 翻页要带上一页最后一条的
/// `time` 作 cursor。响应形状也不同: 主列表在 `comments`, 精彩评论单独在
/// `hotComments`, 没有 `hasMore`(只有 `more`/`moreHot`)。
use crate::request::{ApiClient, ApiResponse, CryptoType};
use crate::util::config::RESOURCE_TYPE_MAP;
use serde_json::json;

impl ApiClient {
    /// 新版评论
    /// 对应 /api/v1/resource/comments/{threadId}
    pub async fn comment_new(&self, query: &Query) -> Result<ApiResponse> {
        let resource_type = query.get_or("type", "0");
        let id = query.get_or("id", "0");
        let thread_id = RESOURCE_TYPE_MAP
            .get(resource_type.as_str())
            .map(|prefix| format!("{}{}", prefix, id))
            .unwrap_or_default();
        let data = json!({
            "threadId": thread_id,
            "pageNo": query.get_or("page", "1").parse::<i64>().unwrap_or(1),
            "showInner": true,
            "pageSize": query.get_or("limit", "20").parse::<i64>().unwrap_or(20),
            // sortType 3(时间)且不是第一页时要带上一页最后一条的 time
            "cursor": query.get_or("cursor", ""),
            "sortType": query.get_or("sortType", "1").parse::<i64>().unwrap_or(1)
        });
        self.request(
            &format!("/api/v1/resource/comments/{}", thread_id),
            data,
            query.to_option(CryptoType::Eapi),
        )
        .await
    }
}
