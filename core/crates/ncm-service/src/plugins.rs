//! 兼容层(PLAN R2): 旧路径 `ncm_service::plugins::{host,manager,registry,route,transport}`
//! 与 `ncm_service::plugins::*`; 实现在 `plugin`(同名的五个子模块)。

pub use crate::plugin::*;

pub mod host {
    pub use crate::plugin::host::*;
}
pub mod manager {
    pub use crate::plugin::manager::*;
}
pub mod registry {
    pub use crate::plugin::registry::*;
}
pub mod route {
    pub use crate::plugin::route::*;
}
pub mod transport {
    pub use crate::plugin::transport::*;
}
