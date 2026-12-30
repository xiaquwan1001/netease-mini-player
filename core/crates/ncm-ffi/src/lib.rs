//! Flutter 桥接层: 只放 DTO 与薄封装, 业务逻辑在 ncm-service.
pub mod api;

mod frb_generated;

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
