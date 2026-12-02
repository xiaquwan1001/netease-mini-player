//! 搜索域命令: search / searchall / search-mv / searchraw / suggestkw / exact / hotdetail / raw.

mod query;
mod raw;

pub(crate) use query::{exact, hotdetail, search, search_mv, searchall, suggestkw};
pub(crate) use raw::{raw, searchraw};
