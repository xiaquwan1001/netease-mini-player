//! 插件宿主的**宿主侧接缝**: 目录管理 + 真实网络 transport + provider 注册表 + Core 接线.
//!
//! 已接进产品(2026-11-21 起): `Core::open` 装配 [`host::PluginHost`], `ncm-ffi` 导出 16 个
//! `plugin_*` 函数, UI 入口在 `ui/lib/src/settings/settings_plugins_page.dart`(设置 → 插件).
//! 产品默认路径仍不受影响: 缺省策略是**不扫描**([`host::PluginHostPolicy::default`]),
//! 开启必须显式调 `Core::plugin_set_enabled(true)`.
//!
//! 路由纪律: `ScriptProvider::id()` 恒为 `"script"`, 所以插件 provider **不进**
//! `ncm_provider::ProviderRegistry`, 一律按**插件 id** 走 [`host::PluginHost::provider`]
//! (见 `registry.rs` 头注释与 `docs/archive/remaining-batches-2026-11-26.md` §11.C).
//!
//! 依赖方向: `ncm-service -> ncm-plugin`(plugin 只依赖 ncm-domain/ncm-provider, 无环).
//!
//! **平台范围: 四端都编** —— 桌面/服务端吃 rquickjs 随包的预生成 bindings, Android 目标
//! 走构建期 bindgen(`ncm-plugin/Cargo.toml` 的 target 段 + `tools/android-bindgen-env.sh`,
//! 构建入口必须带 NDK sysroot 环境)。所以删任何 plugin 代码都会影响三端构建。
//! 反过来不行: 宿主 HTTP 栈(UA/代理/超时/重试)必须留在 service 侧.

pub(crate) mod host;
pub(crate) mod manager;
pub(crate) mod registry;
pub(crate) mod route;
pub(crate) mod transport;

/// 插件宿主的**共享句柄**: FFI 层靠它绕开 `Core` 的唯一一把锁做装载/扫描(切片 A).
///
/// 为什么要单独一把锁: `rescan`/`install_*`/`enable` 会真的装载 QuickJS(单插件装载预算
/// 8s), 若持 `Core` 锁执行, 期间**所有其它域**的 FFI 都排队. 现在换成独立 `RwLock`:
/// - 读类(`status/summaries/failures/rejected/sources/logs/ids/provider/policy/route_*`)取**读锁**
///   (纯内存遍历, 多个读并发不互斥);
/// - 写类(`rescan/install_*/enable/disable/uninstall/set_enabled/set_root/set_route_mode`)取**写锁**.
///
/// **锁序纪律**: 允许 `Core 锁 -> 这里`, **禁止**反过来 —— 插件侧的代码绝不回头拿 `Core` 锁
/// (所以插件 FFI 入口一个都不要再调 `super::core()`).
pub type PluginHostHandle = std::sync::Arc<std::sync::RwLock<PluginHost>>;

/// 路由判定**快照**的共享槽位(隔离二期切片 A2): `Arc<RwLock<Arc<RouteSnapshot>>>`.
///
/// 读路径(`Core::route_decision` / `Core::plugin_route_plan`)只在这里取一次短锁,
/// `Arc::clone` 后立刻释放, 之后**不再碰插件句柄锁** —— 重扫/导入持写锁期间判定照跑.
/// 写路径在插件宿主内部原子替换(见 [`route::RouteSnapshot`] 的发布点清单).
pub type RouteSnapshotHandle =
    std::sync::Arc<std::sync::RwLock<std::sync::Arc<route::RouteSnapshot>>>;

pub use host::{PluginHost, PluginHostPolicy, PluginHostStatus};
pub use manager::{
    check_https_url, ManagerError, ManagerErrorKind, PluginFailureRecord, PluginManager,
    PluginSummary, DEFAULT_ENTRY, MAX_CONSECUTIVE_FAILURES, MAX_SOURCE_BYTES, MAX_SOURCE_REDIRECTS,
};
pub use registry::{PluginRegistry, RegistryReport};
pub use route::{
    call_routed, last_route_event, plan, RouteDecision, RouteMode, RoutePlan, RouteReason,
    RouteSnapshot, RouteSnapshotPlugin, RouteTarget, RouteUsed, Routed,
};
pub use transport::{HttpsSourceFetcher, ReqwestTransport, SourceFetcher};
