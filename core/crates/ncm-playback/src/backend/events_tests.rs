//! 真正的 ncm-audio 命令线程 + rodio 队列。只替换最后的设备打开，不访问系统音频。
use super::*;
use growing_tests::half_loud_wav;
use rodio::CpalErrorKind::{DeviceChanged, StreamInvalidated};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Weak;
use HostOutputEvent::*;

const WAIT: Duration = Duration::from_secs(2);
const ALLOW: HostOutputEvent = InterruptionEnded { allow_resume: true };

// 队列只有 sink 强持有；测试按需拉样本，也能模拟被 OS 停止的回调。
type Opened = (Signal, Weak<Mutex<RetainedQueue>>);

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|_| panic!("test mutex poisoned"))
}

fn fixture() -> (Player, mpsc::Receiver<Opened>) {
    let (tx, opens) = mpsc::channel();
    let player = Player::with_backend(move |rx, state, tuning, mailbox| {
        run_commands(rx, state, tuning, mailbox, |signal, queue| {
            let sink = Arc::new(Mutex::new(queue));
            tx.send((signal, Arc::downgrade(&sink))).unwrap();
            Ok(sink)
        });
        Ok(())
    });
    (player, opens)
}

fn sync(player: &Player) -> PlayerState {
    let (tx, rx) = mpsc::channel();
    player.tx.send(Cmd::Barrier(tx)).unwrap();
    rx.recv_timeout(WAIT)
        .expect("control thread must not wait for an audio callback");
    player.state()
}

fn post(player: &Player, event: HostOutputEvent) {
    assert!(player.post_output_event(player.output_generation(), event));
}

fn play(player: &Player, path: &std::path::Path) -> PlayOpenOutcome {
    player.play_opened_file(8, path.to_string_lossy(), File::open(path).unwrap())
}

#[test]
fn interruption_pairs_respect_user_pause_denial_and_request_not_track_id() {
    let (dir, path) = half_loud_wav("interrupt", 32_000, 0);
    let (player, opens) = fixture();
    assert_eq!(player.output_generation(), 0);
    assert!(!player.post_output_event(0, InterruptionBegan));
    assert_eq!(play(&player, &path), PlayOpenOutcome::Started);
    let first = player.output_generation();
    let (old, _) = opens.recv_timeout(WAIT).unwrap();
    for _ in 0..2 {
        post(&player, InterruptionBegan);
        assert!(!sync(&player).playing);
    }
    for _ in 0..2 {
        post(&player, ALLOW);
        assert!(sync(&player).playing);
    }
    // CPAL 停止的流只应重开一次；重复的结束不能再次重开。
    assert_eq!(opens.try_iter().count(), 1);
    post(&player, InterruptionBegan);
    assert!(!sync(&player).playing);
    player.pause();
    post(&player, ALLOW);
    assert!(!sync(&player).playing);
    assert!(opens.try_recv().is_err());
    player.resume();
    assert!(sync(&player).playing);
    assert_eq!(opens.try_iter().count(), 1);
    post(&player, InterruptionBegan);
    post(
        &player,
        InterruptionEnded {
            allow_resume: false,
        },
    );
    assert!(!sync(&player).playing);
    post(&player, ALLOW);
    assert!(!sync(&player).playing);
    assert!(opens.try_recv().is_err());
    player.resume();
    assert!(sync(&player).playing);
    assert_eq!(opens.try_iter().count(), 1);
    post(&player, InterruptionBegan);
    assert!(!sync(&player).playing);
    post(&player, Backgrounded);
    post(&player, ALLOW);
    assert!(!sync(&player).playing);
    assert!(opens.try_recv().is_err());
    post(&player, InterruptionBegan);
    assert!(!sync(&player).playing);
    assert_eq!(play(&player, &path), PlayOpenOutcome::Started);
    assert_ne!(first, player.output_generation());
    old.notify(DeviceChanged);
    for event in [ALLOW, OutputFailed, MediaServicesReset, RouteDisconnected] {
        assert!(!player.post_output_event(first, event));
    }
    assert!(sync(&player).playing);
    assert_eq!(opens.try_iter().count(), 1);
    let last = player.output_generation();
    player.stop();
    assert!(!sync(&player).playing);
    assert_eq!(player.output_generation(), 0);
    assert!(!player.post_output_event(last, ALLOW));
    drop(player);
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn disconnect_wins_over_reset_interruption_end_reconnect_and_next_play() {
    let (dir, path) = half_loud_wav("route", 32_000, 0);
    let (player, opens) = fixture();
    assert_eq!(play(&player, &path), PlayOpenOutcome::Started);
    let (signal, sink) = opens.recv_timeout(WAIT).unwrap();
    assert!(sync(&player).playing);
    // 确认拉到的确是有声样本，再验证拔出时不等下一次 poll 即静音。
    {
        let queue = sink.upgrade().unwrap();
        let mut queue = lock(&queue);
        let deadline = Instant::now() + WAIT;
        while !queue.by_ref().take(160).any(|s| s > 0.1) {
            assert!(Instant::now() < deadline);
            std::thread::sleep(Duration::from_millis(1));
        }
        let _state = lock(&player.state);
        post(&player, InterruptionBegan);
        post(&player, RouteDisconnected);
        signal.notify(StreamInvalidated);
        signal.notify(DeviceChanged);
        post(&player, ALLOW);
        assert!(queue.by_ref().take(1024).all(|s| s == 0.0));
    }
    assert!(!sync(&player).playing);
    player.resume();
    assert!(!sync(&player).playing);
    assert!(matches!(
        play(&player, &path),
        PlayOpenOutcome::OutputUnavailable(_)
    ));
    assert!(!sync(&player).playing);
    post(&player, RouteConnected);
    post(&player, MediaServicesReset);
    assert!(!sync(&player).playing);
    assert!(opens.try_recv().is_err());
    player.resume();
    let state = sync(&player);
    assert!(state.playing && state.output_error.is_none());
    assert_eq!(opens.try_iter().count(), 1);
    drop(player);
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn cpal_and_host_reset_coalesce_and_late_sink_cannot_fail_the_replacement() {
    // 同一批通知以生产控制线程调用的 poll 为屏障，避免测试靠墙钟推断同批。
    let state = Arc::new(Mutex::new(PlayerState::default()));
    let mailbox = Arc::new(OutputMailbox::default());
    let (tx, opens) = mpsc::channel();
    let mut control = Control::new(state.clone(), mailbox.clone(), |signal, queue| {
        tx.send(signal).unwrap();
        Ok(queue)
    });
    let generation = control.begin().value();
    control.prepare().unwrap();
    control.player.append(rodio::buffer::SamplesBuffer::new(
        std::num::NonZero::new(1).unwrap(),
        std::num::NonZero::new(8_000).unwrap(),
        vec![0.5; 2048],
    ));
    control.player.play();
    let old = opens.try_recv().unwrap();
    old.notify(StreamInvalidated);
    assert!(mailbox.post(generation, MediaServicesReset));
    control.poll();
    assert!(control.coordinator.is_playing());
    assert_eq!(opens.try_iter().count(), 1);
    old.notify(DeviceChanged);
    control.poll();
    assert!(control.coordinator.is_playing());
    assert!(mailbox.post(generation, OutputFailed));
    control.poll();
    assert!(!control.coordinator.is_playing());
    assert!(lock(&state).output_error.is_some());
    assert!(control.user_resume());
    assert_eq!(opens.try_iter().count(), 1);
    assert!(lock(&state).output_error.is_none());
}

#[test]
fn host_reset_retries_original_queue_and_unplug_during_reopen_prevents_resume() {
    let (dir, path) = half_loud_wav("reset", 32_000, 0);
    let (tx, opens) = mpsc::channel();
    let (go, release) = mpsc::channel();
    let player = Player::with_backend(move |rx, state, tuning, mailbox| {
        let mut calls = 0;
        run_commands(rx, state, tuning, mailbox, |signal, queue| {
            calls += 1;
            tx.send(signal).unwrap();
            match calls {
                2 => Err("cannot reopen".into()),
                4 => {
                    release.recv_timeout(WAIT).unwrap();
                    Ok(queue)
                }
                _ => Ok(queue),
            }
        });
        Ok(())
    });
    assert_eq!(play(&player, &path), PlayOpenOutcome::Started);
    let old = opens.recv_timeout(WAIT).unwrap();
    let generation = player.output_generation();
    post(&player, MediaServicesReset);
    let state = sync(&player);
    assert!(!state.playing);
    assert_eq!(state.output_error.as_deref(), Some("cannot reopen"));
    let failed = opens.recv_timeout(WAIT).unwrap();
    player.resume();
    let state = sync(&player);
    assert!(state.playing && state.output_error.is_none());
    let live = opens.recv_timeout(WAIT).unwrap();
    old.notify(DeviceChanged);
    failed.notify(StreamInvalidated);
    assert!(sync(&player).playing);
    assert!(opens.try_recv().is_err());
    live.notify(StreamInvalidated);
    let _reopening = opens.recv_timeout(WAIT).unwrap();
    post(&player, RouteDisconnected);
    go.send(()).unwrap();
    assert!(!sync(&player).playing);
    assert_eq!(player.output_generation(), generation);
    post(&player, RouteConnected);
    assert!(!sync(&player).playing);
    assert!(opens.try_recv().is_err());
    drop(player);
    let _ = std::fs::remove_dir_all(dir);
}

#[cfg(unix)]
#[test]
fn deferred_and_direct_seek_while_interrupted_do_not_wait_or_rewind_on_rebuild() {
    let (dir, path) = half_loud_wav("paused-seek", 32_000, 8_000);
    let done = Arc::new(AtomicBool::new(false));
    let (player, opens) = fixture();
    player.play_stream(
        7,
        path.to_string_lossy(),
        Some(path.to_string_lossy().into()),
        done.clone(),
        None,
    );
    assert!(sync(&player).playing);
    let (old, _) = opens.recv_timeout(WAIT).unwrap();
    assert!(matches!(player.seek(1_200), Ok(SeekOutcome::Queued)));
    post(&player, InterruptionBegan);
    assert!(!sync(&player).playing);
    done.store(true, Ordering::Release);
    let state = sync(&player);
    assert!(!state.playing && state.seekable && state.pending_seek_ms.is_none());
    assert_eq!(state.position_ms, 1_200);
    std::fs::remove_file(&path).unwrap();
    assert!(matches!(player.seek(1_500), Ok(SeekOutcome::Applied)));
    let state = sync(&player);
    assert!(!state.playing);
    assert_eq!(state.position_ms, 1_500);
    old.notify(StreamInvalidated);
    assert!(!sync(&player).playing);
    assert!(opens.try_recv().is_err());
    post(&player, ALLOW);
    let state = sync(&player);
    assert!(state.playing && state.output_error.is_none());
    assert_eq!(state.position_ms, 1_500);
    let (_, sink) = opens.recv_timeout(WAIT).unwrap();
    let sink = sink.upgrade().unwrap();
    let mut queue = lock(&sink);
    let deadline = Instant::now() + WAIT;
    while !queue.by_ref().take(160).any(|s| s > 0.1) {
        assert!(Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(1));
    }
    assert!(sync(&player).position_ms >= 1_500);
    drop(player);
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn pending_first_bytes_obey_interruption_and_old_completion_cannot_seek_next_request() {
    let (dir, path) = half_loud_wav("late-done", 32_000, 0);
    let part = dir.join("waiting.part");
    std::fs::write(&part, []).unwrap();
    let done = Arc::new(AtomicBool::new(false));
    let (player, opens) = fixture();
    player.play_stream(
        8,
        part.to_string_lossy(),
        Some(path.to_string_lossy().into()),
        done.clone(),
        None,
    );
    assert!(matches!(player.seek(1_000), Ok(SeekOutcome::Queued)));
    post(&player, InterruptionBegan);
    assert!(!sync(&player).playing);
    std::fs::copy(&path, &part).unwrap();
    let state = sync(&player);
    assert!(!state.playing && state.pending_seek_ms == Some(1_000));
    assert!(opens.try_recv().is_err());
    player.pause();
    post(&player, ALLOW);
    assert!(!sync(&player).playing);
    assert_eq!(play(&player, &path), PlayOpenOutcome::Started);
    done.store(true, Ordering::Release);
    let state = sync(&player);
    assert_eq!(state.position_ms, 0);
    assert!(state.playing && state.pending_seek_ms.is_none() && state.seek_error.is_none());
    assert_eq!(opens.try_iter().count(), 1);
    drop(player);
    let _ = std::fs::remove_dir_all(dir);
}
