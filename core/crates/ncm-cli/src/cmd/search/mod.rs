//! 搜索域命令: search / searchall / searchraw / suggestkw / exact / hotdetail / raw.

mod query;
mod raw;

pub(crate) use query::{exact, hotdetail, search, searchall, suggestkw};
pub(crate) use raw::{raw, searchraw};
