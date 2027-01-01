//! 分发语义的判据用例: `route_target`(只选目标, **失败不回落**)与
//! `routed_call`(插件失败回落内置)是两档, 不许合并。
//!
//! 这里打的是 [`route_target_of`](super::route_target_of) —— `route_target` 的纯选择部分
//! (不取 `Core` 锁、不碰网络)。为什么不去跑真 `Core` + 真插件: 那要把 QuickJS 装一遍才
//! 能构造出"插件 provider", 而本用例要断言的只是**选择语义**(选谁、失败后会不会改主意),
//! 与插件怎么装载无关。

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

use ncm_domain::{SearchPage, StreamUrl};
use ncm_provider::{
    BoxFuture, Capability, LyricProvider, Provider, ProviderError, ProviderErrorKind,
    ProviderResult, ReadProvider, SearchQuery, SongUrlRequest,
};
use ncm_service::{RouteDecision, RoutePlan, RouteReason, RouteTarget};

/// 内置 provider 的替身: 取链成功, 并且**记下自己被调了几次**。
#[derive(Default)]
struct CountingBuiltin {
    calls: AtomicUsize,
}

impl Provider for CountingBuiltin {
    fn id(&self) -> &'static str {
        "counting-builtin"
    }
    fn name(&self) -> &str {
        "CountingBuiltin"
    }
    fn capabilities(&self) -> &'static [Capability] {
        &[Capability::SongUrl]
    }
}

impl ReadProvider for CountingBuiltin {
    fn search<'a>(&'a self, _q: &'a SearchQuery) -> BoxFuture<'a, ProviderResult<SearchPage>> {
        Box::pin(async { Ok(SearchPage::default()) })
    }
    fn song_url<'a>(&'a self, _r: &'a SongUrlRequest) -> BoxFuture<'a, ProviderResult<StreamUrl>> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        Box::pin(async {
            Ok(StreamUrl {
                url: Some("https://builtin.test/a.mp3".to_string()),
                ..StreamUrl::default()
            })
        })
    }
}

/// 只会失败的"插件 provider"(模拟脚本抛错/超时被收口成 `ProviderError`)。
struct BrokenPlugin;

impl Provider for BrokenPlugin {
    fn id(&self) -> &'static str {
        "script"
    }
    fn name(&self) -> &str {
        "BrokenPlugin"
    }
    fn capabilities(&self) -> &'static [Capability] {
        &[Capability::SongUrl]
    }
}

impl ReadProvider for BrokenPlugin {
    fn search<'a>(&'a self, _q: &'a SearchQuery) -> BoxFuture<'a, ProviderResult<SearchPage>> {
        Box::pin(async { Err(ProviderError::network("脚本抛错")) })
    }
    fn song_url<'a>(&'a self, _r: &'a SongUrlRequest) -> BoxFuture<'a, ProviderResult<StreamUrl>> {
        Box::pin(async { Err(ProviderError::network("脚本抛错")) })
    }
}

impl LyricProvider for CountingBuiltin {
    fn lyric<'a>(
        &'a self,
        _track: ncm_domain::TrackId,
    ) -> BoxFuture<'a, ProviderResult<ncm_domain::Lyric>> {
        Box::pin(async { Err(ProviderError::unsupported("stub")) })
    }
}

impl LyricProvider for BrokenPlugin {
    fn lyric<'a>(
        &'a self,
        _track: ncm_domain::TrackId,
    ) -> BoxFuture<'a, ProviderResult<ncm_domain::Lyric>> {
        Box::pin(async { Err(ProviderError::unsupported("stub")) })
    }
}

ncm_provider::impl_default_caps!(
    CountingBuiltin,
    RecommendProvider,
    PlaylistReadProvider,
    PlaylistWriteProvider,
    CommentProvider,
    AccountProvider,
    ArtistAlbumProvider,
    RadioProvider,
    CommunityProvider,
    VipProvider,
    CloudProvider,
    MessageProvider
);

ncm_provider::impl_default_caps!(
    BrokenPlugin,
    RecommendProvider,
    PlaylistReadProvider,
    PlaylistWriteProvider,
    CommentProvider,
    AccountProvider,
    ArtistAlbumProvider,
    RadioProvider,
    CommunityProvider,
    VipProvider,
    CloudProvider,
    MessageProvider
);

/// 造一份"命中插件"的判定(判定结果本身不是本用例的被测对象)。
fn decision_with(
    plugin: Option<Arc<dyn Provider>>,
    builtin: Option<Arc<dyn Provider>>,
) -> RouteDecision {
    let plan = if plugin.is_some() {
        RoutePlan {
            target: RouteTarget::Plugin("broken".to_string()),
            reason: RouteReason::Selected,
            detail: "用例夹具".to_string(),
        }
    } else {
        RoutePlan {
            target: RouteTarget::Builtin,
            reason: RouteReason::NoPluginLoaded,
            detail: "用例夹具".to_string(),
        }
    };
    RouteDecision {
        capability: Capability::SongUrl,
        plan,
        plugin,
        builtin,
    }
}

/// 插件优先: 判定命中插件时 `route_target` 交出的就是插件那个 `Arc`(不是内置的)。
#[test]
fn route_target_prefers_plugin() {
    let target = super::route_target_of(decision_with(
        Some(Arc::new(BrokenPlugin)),
        Some(Arc::new(CountingBuiltin::default())),
    ))
    .expect("两边都有 ⇒ 必有目标");
    assert_eq!(
        target.id(),
        "script",
        "命中插件时必须用插件, 不许悄悄换回内置"
    );
}

/// **核心语义**: 插件失败**不回落**内置 —— 错误原样上抛, 内置一次都没被调用。
///
/// 这条与 `routed_call`(插件失败回落内置)正是两档语义, 合并就会把"插件坏了"变成
/// "看起来成功的内置结果"(或反过来把真错误吞掉)。
#[test]
fn route_target_does_not_fall_back_when_plugin_fails() {
    let builtin = Arc::new(CountingBuiltin::default());
    let target = super::route_target_of(decision_with(
        Some(Arc::new(BrokenPlugin)),
        Some(builtin.clone()),
    ))
    .expect("选中插件");

    let err = tokio::runtime::Runtime::new()
        .expect("建 runtime")
        .block_on(async {
            let req = SongUrlRequest::new(ncm_domain::TrackId::new(1));
            target.song_url(&req).await
        })
        .expect_err("插件失败必须如实报错");
    assert_eq!(
        err.kind,
        ProviderErrorKind::Network,
        "插件侧错误原样上抛(不换 kind)"
    );
    assert_eq!(
        builtin.calls.load(Ordering::SeqCst),
        0,
        "route_target 不回落: 内置 provider 一次都不该被调用"
    );
}

/// 没有插件 ⇒ 用内置; 两边都没有 ⇒ `unsupported`(错误口径与旧 `with_provider` 一致)。
#[test]
fn route_target_uses_builtin_then_reports_unsupported() {
    let target = super::route_target_of(decision_with(
        None,
        Some(Arc::new(CountingBuiltin::default())),
    ))
    .expect("没有插件时用内置");
    assert_eq!(target.id(), "counting-builtin");

    match super::route_target_of(decision_with(None, None)) {
        Ok(target) => panic!("谁都不支持时必须报错, 却给了 {}", target.id()),
        Err(err) => assert_eq!(err.kind, "unsupported"),
    }
}

#[test]
fn builtin_account_is_available_after_core_open() {
    // 登录域的内置账号 provider: `init()` 发布 `Core` 之后必须拿得到(不依赖插件路由)。
    let dir = std::env::temp_dir().join(format!("ncm-ffi-account-{}", std::process::id()));
    #[cfg(target_vendor = "apple")]
    let dir = dir.join("apple-smoke-probe");
    let _ = std::fs::remove_dir_all(&dir);
    let core = ncm_service::Core::open(&dir).expect("Core::open");
    let account = core.builtin_account();
    assert!(
        Arc::strong_count(&account) >= 2,
        "拿到的必须是 Core 里那份的克隆(与注册表共享同一个 Arc), 不是新建对象"
    );
    let _ = std::fs::remove_dir_all(&dir);
}
