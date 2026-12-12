//! `CommentProvider` — 评论与分享。
//!
//! 归类口径与拆分理由见 `docs/remaining-batches.md` §12.2;
//! 组合面仍是 `crate::r#trait::Provider`(超 trait), 调用点不变.

use crate::error::{ProviderError, ProviderResult};
use crate::params::BoxFuture;
use ncm_domain::{CommentPage, CommentStats};
pub trait CommentProvider: Send + Sync {
    /// 评论列表. kind = song | playlist | album | podcast
    fn comments<'a>(
        &'a self,
        _kind: &'a str,
        _id: u64,
        _limit: u32,
        _offset: u32,
    ) -> BoxFuture<'a, ProviderResult<CommentPage>> {
        Box::pin(async { Err(ProviderError::unsupported("no comments")) })
    }

    /// 评论列表 + 排序(2026-11-23): sort = 0 推荐(与 [Self::comments] 相同) /
    /// 1 热度 / 2 时间(最新在前)。默认实现只在 sort==0 时退化成 [Self::comments],
    /// 其余排序报 unsupported ⇒ 由 `routed_call` 回落内置 provider。
    ///
    /// 为什么单独一个方法而不是给 `comments` 加参数: 插件脚本不实现评论能力,
    /// 但 trait 签名一变所有实现/测试都要跟着改; 新方法给默认实现就能零波及。
    fn comments_sorted<'a>(
        &'a self,
        kind: &'a str,
        id: u64,
        limit: u32,
        offset: u32,
        sort: u32,
    ) -> BoxFuture<'a, ProviderResult<CommentPage>> {
        if sort == 0 {
            return self.comments(kind, id, limit, offset);
        }
        Box::pin(async move { Err(ProviderError::unsupported("no comment sort")) })
    }

    /// 新版评论端点(支持真正的 pageNo + cursor 翻页)。
    ///
    /// `cursor` = 上一页最后一条的 `time`(13 位毫秒, 第一页传 0), `page` 从 1 起;
    /// `sort` 沿用 [Self::comments_sorted] 的档位(1 热度 / 2 时间)。
    /// 默认实现报 unsupported ⇒ 由 `routed_call` 回落内置 provider(插件不实现评论)。
    fn comments_new<'a>(
        &'a self,
        _kind: &'a str,
        _id: u64,
        _limit: u32,
        _page: u32,
        _cursor: u64,
        _sort: u32,
    ) -> BoxFuture<'a, ProviderResult<CommentPage>> {
        Box::pin(async { Err(ProviderError::unsupported("no comment new")) })
    }

    /// 评论统计(评论总数/分享数/点赞数). 能力复用 Capability::Comment.
    /// threadId 形如 R_SO_4_186016 / A_PL_0_24381616, 来自 CommentPage.thread_id 或 thread_id_for.
    fn comment_stats<'a>(
        &'a self,
        _thread_id: &'a str,
    ) -> BoxFuture<'a, ProviderResult<CommentStats>> {
        Box::pin(async { Err(ProviderError::unsupported("no comment stats")) })
    }

    /// 精彩评论(单独接口, 可单独翻页). threadId 来自 CommentPage.thread_id
    fn hot_comments<'a>(
        &'a self,
        _thread_id: &'a str,
        _limit: u32,
        _offset: u32,
    ) -> BoxFuture<'a, ProviderResult<CommentPage>> {
        Box::pin(async { Err(ProviderError::unsupported("no hot comments")) })
    }

    /// 评论点赞/取消点赞(需要登录). threadId 来自 CommentPage.thread_id
    fn like_comment<'a>(
        &'a self,
        _thread_id: &'a str,
        _comment_id: u64,
        _liked: bool,
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async { Err(ProviderError::unsupported("no comment like")) })
    }

    /// 某条评论下的回复(楼层)
    fn comment_replies<'a>(
        &'a self,
        _thread_id: &'a str,
        _parent_comment_id: u64,
        _limit: u32,
    ) -> BoxFuture<'a, ProviderResult<CommentPage>> {
        Box::pin(async { Err(ProviderError::unsupported("no comment replies")) })
    }

    /// 回复某条评论(需要登录)
    fn reply_comment<'a>(
        &'a self,
        _thread_id: &'a str,
        _comment_id: u64,
        _content: &'a str,
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async { Err(ProviderError::unsupported("no comment reply")) })
    }

    /// 删除自己的评论(需要登录)
    fn delete_comment<'a>(
        &'a self,
        _thread_id: &'a str,
        _comment_id: u64,
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async { Err(ProviderError::unsupported("no comment delete")) })
    }

    /// 分享资源到动态(需要登录). 返回 true 表示操作被接受.
    fn share_resource<'a>(
        &'a self,
        _kind: &'a str,
        _id: u64,
        _msg: &'a str,
    ) -> BoxFuture<'a, ProviderResult<bool>> {
        Box::pin(async { Err(ProviderError::unsupported("no share")) })
    }
}
