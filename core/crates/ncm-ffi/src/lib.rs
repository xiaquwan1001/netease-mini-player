//! Flutter 桥接层: 只放 DTO 与薄封装, 业务逻辑在 ncm-service.
pub mod api;

#[cfg(any(target_os = "ios", target_os = "macos", test))]
mod apple_audio;

mod frb_generated;

// Apple 宿主音频薄桥: 只有 iOS/macOS 普通产物导出这三个 C 符号。
// 非 Apple 构建不编译该模块，也不暴露新入口；不接 FRB/crate::api。
#[cfg(any(target_os = "ios", target_os = "macos"))]
#[unsafe(no_mangle)]
pub extern "C" fn minincm_apple_audio_register_ios_session_activator(
    activator: Option<apple_audio::SessionActivatorFn>,
) -> i32 {
    apple_audio::register_session_activator(activator)
}

#[cfg(any(target_os = "ios", target_os = "macos"))]
#[unsafe(no_mangle)]
pub extern "C" fn minincm_apple_audio_output_generation() -> u64 {
    apple_audio::output_generation()
}

#[cfg(any(target_os = "ios", target_os = "macos"))]
#[unsafe(no_mangle)]
pub extern "C" fn minincm_apple_audio_post_output_event(generation: u64, event: i32) -> i32 {
    apple_audio::post_output_event(generation, event)
}

/// Hosted RunnerTests only: int32_t minincm_apple_keychain_self_test(void).
/// Keep this out of crate::api, regular Debug/smoke builds and iOS devices.
#[cfg(all(
    minincm_apple_keychain_tests,
    debug_assertions,
    not(test),
    any(target_os = "macos", all(target_os = "ios", target_abi = "sim"))
))]
#[unsafe(no_mangle)]
pub extern "C" fn minincm_apple_keychain_self_test() -> i32 {
    match std::panic::catch_unwind(ncm_service::credential_store::apple_keychain_test::run) {
        Ok(true) => 0,
        _ => 1,
    }
}
