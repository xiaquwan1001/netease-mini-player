//! 内容域: 曲目/专辑/艺人/歌单/电台/搜索/VIP/云盘/歌词/账号资料.
//!
//! 协议实现与跨文件共享的前置都在 [`netease`](self::netease) 一层
//! (见 `.pi/plans/order-lazy-ia-20261209/audit/d-backend.md` §3).

pub(crate) mod netease;
