//! Apple 宿主音频边界: 纯 C ABI 薄桥(仅 Apple 产物导出, 见 lib.rs)。
//!
//! 本模块不持有播放器、Swift UI 状态或音乐状态机，只做三件事：
//! 1. iOS 把 Swift 的 AVAudioSession 激活器安全注册进 `ncm_playback::IOS_SESSION_ACTIVATOR`；
//! 2. 查询已有 `Player` 的请求代次；从未创建过 Player 时返回 0，绝不触发初始化；
//! 3. 把宿主的系统事件按显式代次投递给已有 `Player`；迟到/无请求/未启动一律忽略。
//!
//! 播放事实始终以 Rust `PlayerState` 为准；`STATUS_OK` 只代表事件已合并进邮箱，
//! 不代表已暂停或已恢复播放。中断结束必须沿用中断开始时代次，由宿主保存该值。

use ncm_playback::HostOutputEvent;
use std::sync::OnceLock;

/// C ABI 回调返回 0 表示 AVAudioSession 激活成功，非 0 表示失败。
pub(crate) type SessionActivatorFn = extern "C" fn() -> i32;

type ActivatorSlot = OnceLock<fn() -> Result<(), String>>;

pub(crate) const STATUS_OK: i32 = 0;
pub(crate) const STATUS_IGNORED: i32 = 1;
pub(crate) const STATUS_INVALID_ARGUMENT: i32 = -1;
#[cfg(any(target_os = "ios", test))]
pub(crate) const STATUS_ALREADY_REGISTERED: i32 = -2;
#[cfg(target_os = "macos")]
pub(crate) const STATUS_UNSUPPORTED: i32 = -3;

pub(crate) const EVENT_BACKGROUNDED: i32 = 0;
pub(crate) const EVENT_INTERRUPTION_BEGAN: i32 = 1;
pub(crate) const EVENT_INTERRUPTION_ENDED_ALLOW_RESUME: i32 = 2;
pub(crate) const EVENT_INTERRUPTION_ENDED_DENY_RESUME: i32 = 3;
pub(crate) const EVENT_ROUTE_DISCONNECTED: i32 = 4;
pub(crate) const EVENT_ROUTE_CONNECTED: i32 = 5;
pub(crate) const EVENT_MEDIA_SERVICES_RESET: i32 = 6;
pub(crate) const EVENT_OUTPUT_FAILED: i32 = 7;

fn decode_event(event: i32) -> Option<HostOutputEvent> {
    Some(match event {
        EVENT_BACKGROUNDED => HostOutputEvent::Backgrounded,
        EVENT_INTERRUPTION_BEGAN => HostOutputEvent::InterruptionBegan,
        EVENT_INTERRUPTION_ENDED_ALLOW_RESUME => {
            HostOutputEvent::InterruptionEnded { allow_resume: true }
        }
        EVENT_INTERRUPTION_ENDED_DENY_RESUME => HostOutputEvent::InterruptionEnded {
            allow_resume: false,
        },
        EVENT_ROUTE_DISCONNECTED => HostOutputEvent::RouteDisconnected,
        EVENT_ROUTE_CONNECTED => HostOutputEvent::RouteConnected,
        EVENT_MEDIA_SERVICES_RESET => HostOutputEvent::MediaServicesReset,
        EVENT_OUTPUT_FAILED => HostOutputEvent::OutputFailed,
        _ => return None,
    })
}

fn generation_for(player: Option<&ncm_playback::Player>) -> u64 {
    player.map_or(0, |player| player.output_generation())
}

/// 只读已存在的 Player 代次；不创建 Player、不开设备、不等命令回执。
pub(crate) fn output_generation() -> u64 {
    generation_for(crate::api::playback::player_if_started())
}

fn post_event_for(player: Option<&ncm_playback::Player>, generation: u64, event: i32) -> i32 {
    let Some(event) = decode_event(event) else {
        return STATUS_INVALID_ARGUMENT;
    };
    if generation == 0 {
        return STATUS_IGNORED;
    }
    match player {
        Some(player) if player.post_output_event(generation, event) => STATUS_OK,
        _ => STATUS_IGNORED,
    }
}

/// 仅向已存在的 Player 投递；未启动/无请求/过期代次都返回 IGNORED，绝不初始化播放器。
pub(crate) fn post_output_event(generation: u64, event: i32) -> i32 {
    post_event_for(crate::api::playback::player_if_started(), generation, event)
}

#[cfg(any(target_os = "ios", test))]
fn invoke_registered(activator: &OnceLock<SessionActivatorFn>) -> Result<(), String> {
    let active = activator
        .get()
        .copied()
        .ok_or_else(|| "AVAudioSession activator unavailable".to_string())?;
    match active() {
        0 => Ok(()),
        code => Err(format!("AVAudioSession activation failed (code {code})")),
    }
}

/// 先校验空指针与重复注册，再一次性写入回调与 OnceLock；首个成功注册生效。
#[cfg(any(target_os = "ios", test))]
fn prepare_registration(
    slot: &ActivatorSlot,
    registered: &OnceLock<SessionActivatorFn>,
    callback: Option<SessionActivatorFn>,
    trampoline: fn() -> Result<(), String>,
) -> i32 {
    let Some(callback) = callback else {
        return STATUS_INVALID_ARGUMENT;
    };
    if slot.get().is_some() || registered.get().is_some() {
        return STATUS_ALREADY_REGISTERED;
    }
    if registered.set(callback).is_err() {
        return STATUS_ALREADY_REGISTERED;
    }
    if slot.set(trampoline).is_err() {
        return STATUS_ALREADY_REGISTERED;
    }
    STATUS_OK
}

#[cfg(target_os = "ios")]
static REGISTERED_ACTIVATOR: OnceLock<SessionActivatorFn> = OnceLock::new();

#[cfg(target_os = "ios")]
fn ios_session_trampoline() -> Result<(), String> {
    invoke_registered(&REGISTERED_ACTIVATOR)
}

/// iOS: 把 Swift 回调装进播放层的会话激活槽。macOS 无 AVAudioSession，返回 UNSUPPORTED。
#[cfg(any(target_os = "ios", target_os = "macos"))]
pub(crate) fn register_session_activator(callback: Option<SessionActivatorFn>) -> i32 {
    match callback {
        None => STATUS_INVALID_ARGUMENT,
        #[cfg(target_os = "ios")]
        Some(callback) => prepare_registration(
            &ncm_playback::IOS_SESSION_ACTIVATOR,
            &REGISTERED_ACTIVATOR,
            Some(callback),
            ios_session_trampoline,
        ),
        #[cfg(target_os = "macos")]
        Some(_) => STATUS_UNSUPPORTED,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    static OK_CALLS: AtomicUsize = AtomicUsize::new(0);

    extern "C" fn activator_ok() -> i32 {
        OK_CALLS.fetch_add(1, Ordering::AcqRel);
        0
    }

    extern "C" fn activator_fail() -> i32 {
        7
    }

    fn trampoline_ok() -> Result<(), String> {
        Ok(())
    }

    #[test]
    fn missing_player_has_zero_generation_and_events_are_ignored() {
        assert_eq!(generation_for(None), 0, "未启动玩家时查询代次必须是 0");
        // 入口本身只读当前已启动玩家（若同进程其它测试尚未/已经启动，都不能 panic 或重建）。
        let _current = output_generation();

        for event in [
            EVENT_BACKGROUNDED,
            EVENT_INTERRUPTION_BEGAN,
            EVENT_INTERRUPTION_ENDED_ALLOW_RESUME,
            EVENT_INTERRUPTION_ENDED_DENY_RESUME,
            EVENT_ROUTE_DISCONNECTED,
            EVENT_ROUTE_CONNECTED,
            EVENT_MEDIA_SERVICES_RESET,
            EVENT_OUTPUT_FAILED,
        ] {
            assert_eq!(post_event_for(None, 0, event), STATUS_IGNORED);
            assert_eq!(post_event_for(None, 1, event), STATUS_IGNORED);
            // 代次 0 在查玩家前就被拒绝，结果与其它测试是否启动过 PLAYER 无关。
            assert_eq!(post_output_event(0, event), STATUS_IGNORED);
        }
        assert_eq!(
            post_event_for(None, 1, -1),
            STATUS_INVALID_ARGUMENT,
            "未知事件码必须先被拒绝"
        );
        assert_eq!(post_event_for(None, 0, 8), STATUS_INVALID_ARGUMENT);
        assert_eq!(post_output_event(1, -1), STATUS_INVALID_ARGUMENT);
    }

    #[test]
    fn event_codes_map_one_to_one_to_host_output_event() {
        let cases = [
            (EVENT_BACKGROUNDED, HostOutputEvent::Backgrounded),
            (EVENT_INTERRUPTION_BEGAN, HostOutputEvent::InterruptionBegan),
            (
                EVENT_INTERRUPTION_ENDED_ALLOW_RESUME,
                HostOutputEvent::InterruptionEnded { allow_resume: true },
            ),
            (
                EVENT_INTERRUPTION_ENDED_DENY_RESUME,
                HostOutputEvent::InterruptionEnded {
                    allow_resume: false,
                },
            ),
            (EVENT_ROUTE_DISCONNECTED, HostOutputEvent::RouteDisconnected),
            (EVENT_ROUTE_CONNECTED, HostOutputEvent::RouteConnected),
            (
                EVENT_MEDIA_SERVICES_RESET,
                HostOutputEvent::MediaServicesReset,
            ),
            (EVENT_OUTPUT_FAILED, HostOutputEvent::OutputFailed),
        ];
        for (code, expected) in cases {
            let actual = decode_event(code).expect("已知事件码必须能解码");
            // HostOutputEvent 无 PartialEq; 用判别规则核对每个变体与 allow_resume。
            match (actual, expected) {
                (HostOutputEvent::Backgrounded, HostOutputEvent::Backgrounded)
                | (HostOutputEvent::InterruptionBegan, HostOutputEvent::InterruptionBegan)
                | (HostOutputEvent::RouteDisconnected, HostOutputEvent::RouteDisconnected)
                | (HostOutputEvent::RouteConnected, HostOutputEvent::RouteConnected)
                | (HostOutputEvent::MediaServicesReset, HostOutputEvent::MediaServicesReset)
                | (HostOutputEvent::OutputFailed, HostOutputEvent::OutputFailed) => {}
                (
                    HostOutputEvent::InterruptionEnded { allow_resume: a },
                    HostOutputEvent::InterruptionEnded { allow_resume: b },
                ) => assert_eq!(a, b),
                _ => panic!("事件码 {code} 映射到了错误变体"),
            }
        }
        for code in [-1, 8, i32::MIN, i32::MAX] {
            assert!(decode_event(code).is_none(), "未知事件码 {code} 必须被拒绝");
        }
    }

    #[test]
    fn empty_registration_is_rejected_and_leaves_nothing_installed() {
        let slot: ActivatorSlot = OnceLock::new();
        let registered: OnceLock<SessionActivatorFn> = OnceLock::new();
        assert_eq!(
            prepare_registration(&slot, &registered, None, trampoline_ok),
            STATUS_INVALID_ARGUMENT
        );
        assert!(slot.get().is_none(), "空注册不能安装激活器");
        assert!(registered.get().is_none());
    }

    #[test]
    fn first_registration_wins_and_duplicate_does_not_overwrite() {
        let slot: ActivatorSlot = OnceLock::new();
        let registered: OnceLock<SessionActivatorFn> = OnceLock::new();
        assert_eq!(
            prepare_registration(&slot, &registered, Some(activator_ok), trampoline_ok),
            STATUS_OK
        );
        let installed = slot.get().copied().expect("注册成功后必须已安装");
        assert!(registered.get().is_some());
        assert_eq!((installed)(), Ok(()));

        assert_eq!(
            prepare_registration(&slot, &registered, Some(activator_fail), trampoline_ok),
            STATUS_ALREADY_REGISTERED
        );
        assert_eq!(
            (slot.get().copied().unwrap())(),
            Ok(()),
            "重复注册不能覆盖首个已安装槽"
        );
        OK_CALLS.store(0, Ordering::Release);
        assert_eq!(
            invoke_registered(&registered),
            Ok(()),
            "重复注册不能覆盖首个回调"
        );
        assert_eq!(OK_CALLS.load(Ordering::Acquire), 1);

        // 回调槽已被占用但外层 OnceLock 尚未发布：仍须拒绝，且不改动已存回调。
        let empty_slot: ActivatorSlot = OnceLock::new();
        let busy_registered: OnceLock<SessionActivatorFn> = OnceLock::new();
        busy_registered.set(activator_ok).unwrap();
        assert_eq!(
            prepare_registration(
                &empty_slot,
                &busy_registered,
                Some(activator_fail),
                trampoline_ok
            ),
            STATUS_ALREADY_REGISTERED
        );
        assert!(empty_slot.get().is_none());
        OK_CALLS.store(0, Ordering::Release);
        assert_eq!((busy_registered.get().copied().unwrap())(), 0);
        assert_eq!(OK_CALLS.load(Ordering::Acquire), 1);
    }

    #[test]
    fn missing_or_failed_activator_is_predictable_and_not_a_silent_success() {
        let empty: OnceLock<SessionActivatorFn> = OnceLock::new();
        assert!(invoke_registered(&empty).is_err(), "无激活器必须显式失败");

        let ok: OnceLock<SessionActivatorFn> = OnceLock::new();
        ok.set(activator_ok).unwrap();
        OK_CALLS.store(0, Ordering::Release);
        assert_eq!(invoke_registered(&ok), Ok(()));
        assert_eq!(OK_CALLS.load(Ordering::Acquire), 1);

        let fail: OnceLock<SessionActivatorFn> = OnceLock::new();
        fail.set(activator_fail).unwrap();
        let error = invoke_registered(&fail).expect_err("回调失败必须传播为 Err");
        assert!(error.contains('7'), "失败结果应保留非零状态码: {error}");
    }
}
