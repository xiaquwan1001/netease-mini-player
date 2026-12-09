//! 社交域: 评论/楼中楼/点赞统计 + 动态/私信/通知/关注.
//!
//! 共享前置与内容域是同一套: 错误映射/响应校验/查询构造在 `content::netease` 里,
//! 这里 glob 取用(那几个助手按 R2 裁定从 `pub(super)` 上提成 `pub(crate)`);
//! 类型前置在本文件导入, 子模块沿用 `use super::*` 口径(与 `content/netease` 一致).

use ncm_domain::{
    Comment, CommentPage, CommentStats, FeedEvent, FeedPage, FollowCount, ForwardItem, InboxItem,
    MessageCounts, PrivateMessage, PrivateSession, RecentContact, Song, UserItem,
};
use ncm_provider::{BoxFuture, ProviderError, ProviderResult};
use serde_json::Value;

// 内容域的共享助手(错误映射/响应校验/查询构造), 见 `content/netease/mod.rs`.
pub(crate) use crate::content::netease::*;

pub use self::comment::thread_id_for;
pub(crate) use self::comment::*;
// 动态/私信的解析函数只被 `content::netease::tests` 按 `crate::social::*` 取,
// lib target 里没有消费方(与 `content/netease/mod.rs` 的 `#[cfg(test)]` 摊平同口径).
#[cfg(test)]
pub(crate) use self::community::*;

mod comment;
mod community;
