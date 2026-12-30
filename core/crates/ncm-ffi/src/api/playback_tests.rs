//! 桌面缓存起播: 文件淘汰竞态与回执分流。

use super::*;
use ncm_service::cache::AudioCache;

/// R10: 「命中判定(只 stat) → 真正 open」之间文件被 `cache_enforce_limit` 删掉时,
/// `play_cached` 必须回 `false` —— 上层据此回落「重新下载并播」, 而不是静默无声。
///
/// 打不开的分支在 `File::open` 就返回, 不碰音频线程, 所以 CI 没有输出设备也成立。
#[test]
fn cached_hit_deleted_before_open_falls_back_to_download() {
    let dir = std::env::temp_dir().join(format!("ncm-ffi-r10-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let cache = AudioCache::open(&dir).expect("建缓存目录");
    let url = "https://m801.music.126.net/x/y.mp3";
    let path = cache.path_for_level(42, url, None);
    // 够大才能过 `cached_with_level` 的门槛(小于 64KiB 视为被劫持的 HTML)
    std::fs::write(&path, vec![0u8; 128 * 1024]).expect("写缓存文件");
    assert!(
        cache.cached_with_level(42, url, None).is_some(),
        "前提: 命中判定先通过"
    );
    // 模拟 `cache_enforce_limit` 在这两步之间动手(UI 每次换曲都 `unawaited` 调一次)
    std::fs::remove_file(&path).expect("淘汰删掉它");

    let started = tokio::runtime::Runtime::new()
        .expect("建 runtime")
        .block_on(play_cached(42, &path))
        .expect("缓存打不开属于可回落情形, 不是可见失败");
    assert!(
        !started,
        "打不开的缓存文件必须回 false(= 回落「重新下载并播」), 不能静默无声"
    );
    // 回落只有一次: 判定不再命中, 下载路径拿到的是一份干净的起点(不会二次命中坏文件)
    assert!(cache.cached_with_level(42, url, None).is_none());

    let _ = std::fs::remove_dir_all(&dir);
}

/// ADR A1: 只有缓存不可读可触发重新获取, 并且只有此时能移除旧文件。
#[test]
fn open_outcome_mapping_only_redownloads_on_cache_unreadable() {
    use ncm_playback::PlayOpenOutcome as O;
    let path = std::env::temp_dir().join(format!("ncm-ffi-a1a-{}", std::process::id()));
    let bytes = b"cached data";
    std::fs::write(&path, bytes).unwrap();
    assert_eq!(finish_cached_play(&path, O::Started), Ok(true));
    assert_eq!(std::fs::read(&path).unwrap(), bytes);
    for outcome in [
        O::OutputUnavailable("no device".into()),
        O::ChannelClosed,
        O::ReplyTimeout,
    ] {
        let expected = playback_failure_error(PlaybackFailure::OutputUnavailable);
        assert_eq!(finish_cached_play(&path, outcome), Err(expected));
        assert_eq!(std::fs::read(&path).unwrap(), bytes);
    }
    assert_eq!(
        finish_cached_play(&path, O::CacheUnreadable("bad".into())),
        Ok(false)
    );
    assert!(!path.exists());
}

/// S3b: PlayerState.output_error 的原始细节可能含路径/设备名, 只能投影成稳定分类;
/// 缓存不可读与输出失败必须是不同类别, 且错误通道不携带原始文本。
#[test]
fn output_failure_projection_is_stable_and_never_leaks_raw_detail() {
    assert_eq!(project_output_error(None), None);
    assert_eq!(
        project_output_error(Some("cache unreadable: /secret/cache.mp3")),
        Some(PlaybackFailure::CacheUnreadable)
    );
    assert_eq!(
        project_output_error(Some("audio output suspended")),
        Some(PlaybackFailure::OutputSuspended)
    );
    for raw in [
        "audio route disconnected",
        "audio output lost",
        "host audio output failed",
    ] {
        assert_eq!(
            project_output_error(Some(raw)),
            Some(PlaybackFailure::OutputLost),
            "{raw}"
        );
    }
    for raw in [
        "no device",
        "ncm-audio: device /secret/output failed",
        "AVAudioSession activation unavailable",
        "",
    ] {
        assert_eq!(
            project_output_error(Some(raw)),
            Some(PlaybackFailure::OutputUnavailable),
            "{raw}"
        );
    }

    let output = playback_failure_error(PlaybackFailure::OutputUnavailable);
    assert_eq!(
        (
            output.kind.as_str(),
            output.retryable,
            output.detail.as_str()
        ),
        ("playback", true, "output_unavailable")
    );
    assert!(!output.detail.contains("secret"));
    let cache = playback_failure_error(PlaybackFailure::CacheUnreadable);
    assert_eq!(
        (cache.kind.as_str(), cache.retryable, cache.detail.as_str()),
        ("playback", false, "cache_unreadable")
    );
    let lost = playback_failure_error(PlaybackFailure::OutputLost);
    assert_eq!(lost.detail, "output_lost");
    let suspended = playback_failure_error(PlaybackFailure::OutputSuspended);
    assert_eq!(suspended.detail, "output_suspended");
    assert!(PlaybackFailure::OutputUnavailable.retryable());
    assert!(!PlaybackFailure::CacheUnreadable.retryable());
}
