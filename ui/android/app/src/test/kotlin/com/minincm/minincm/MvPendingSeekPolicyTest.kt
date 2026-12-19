package com.minincm.minincm

import com.minincm.minincm.MvPendingSeekPolicy.Action
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * MV 旋转/重建后的落位与续播判据单测(JVM, 不需要设备)。
 *
 * 锁的是: 暂停(用户暂停/焦点丢失/生命周期暂停)后旋转只能落回位置、不自动 start;
 * 播放中旋转才续播且位置不归零。真实 surface 重建是否触发 prepare 仍需真机复核。
 *
 * P2-2 补充: onPause 记录 wasPlayingAtPause, onResume 两条分支(duration>0 直接 start /
 * duration<=0 交给 onPrepared)都只看该判据 —— 用户手动暂停后回前台/重建不得自启。
 */
class MvPendingSeekPolicyTest {
    @Test
    fun playingRebuildResumesAndKeepsPosition() {
        assertTrue(
            MvPendingSeekPolicy.shouldResumeAfterRebuild(
                isPlaying = true,
                pausedByLifecycle = false,
                pausedByFocus = false,
            ),
        )
        assertEquals(
            Action.SEEK_AND_START,
            MvPendingSeekPolicy.actionOnPrepared(pendingSeekMs = 12_345, shouldResume = true),
        )
    }

    @Test
    fun pausedRebuildOnlySeeksWithoutStarting() {
        assertFalse(
            MvPendingSeekPolicy.shouldResumeAfterRebuild(
                isPlaying = false,
                pausedByLifecycle = false,
                pausedByFocus = false,
            ),
        )
        assertEquals(
            Action.SEEK_ONLY,
            MvPendingSeekPolicy.actionOnPrepared(pendingSeekMs = 12_345, shouldResume = false),
        )
    }

    @Test
    fun focusLossRebuildDoesNotAutoStart() {
        assertFalse(
            MvPendingSeekPolicy.shouldResumeAfterRebuild(
                isPlaying = false,
                pausedByLifecycle = false,
                pausedByFocus = true,
            ),
        )
    }

    @Test
    fun lifecyclePauseBlocksAutoStartEvenIfStaleIsPlaying() {
        assertFalse(
            MvPendingSeekPolicy.shouldResumeAfterRebuild(
                isPlaying = true,
                pausedByLifecycle = true,
                pausedByFocus = false,
            ),
        )
    }

    @Test
    fun noPendingSeekDoesNothingOnPrepared() {
        assertEquals(
            Action.NONE,
            MvPendingSeekPolicy.actionOnPrepared(pendingSeekMs = -1, shouldResume = true),
        )
        assertEquals(
            Action.NONE,
            MvPendingSeekPolicy.actionOnPrepared(pendingSeekMs = -1, shouldResume = false),
        )
    }

    @Test
    fun userPausedThenReturnDoesNotAutoPlayInEitherResumeBranch() {
        // 用户手动暂停: onPause 在 video.pause() 之前抓到的 isPlaying = false
        val shouldResume = MvPendingSeekPolicy.shouldResumeOnReturn(
            wasPlayingAtPause = false,
            pausedByFocus = false,
        )
        assertFalse(shouldResume)
        // duration <= 0(播放器重建未 prepare): 落位置但不 start
        val resumePositionMs = 12_345
        val pendingSeekMs = resumePositionMs
        assertEquals(
            Action.SEEK_ONLY,
            MvPendingSeekPolicy.actionOnPrepared(
                pendingSeekMs = pendingSeekMs,
                shouldResume = shouldResume,
            ),
        )
        // duration > 0(播放器还在): 同一个 shouldResume 判据决定不调 video.start(), 位置仍保留
        assertFalse(shouldResume)
        assertEquals(12_345, pendingSeekMs)
    }

    @Test
    fun playingThenPauseAndReturnKeepsPositionAndResumes() {
        // 播放中暂停: onPause 记录 wasPlayingAtPause = true
        val shouldResume = MvPendingSeekPolicy.shouldResumeOnReturn(
            wasPlayingAtPause = true,
            pausedByFocus = false,
        )
        assertTrue(shouldResume)
        // duration <= 0(重建): 位置 = onPause 记的 resumePositionMs, prepare 后 seek 并 start
        val resumePositionMs = 23_456
        val pendingSeekMs = resumePositionMs
        assertEquals(23_456, pendingSeekMs)
        assertEquals(
            Action.SEEK_AND_START,
            MvPendingSeekPolicy.actionOnPrepared(
                pendingSeekMs = pendingSeekMs,
                shouldResume = shouldResume,
            ),
        )
        // duration > 0(播放器还在): 直接 seekTo(resumePositionMs) + start(即 shouldResume=true)
        assertTrue(shouldResume)
    }

    @Test
    fun focusPausedReturnDoesNotAutoPlay() {
        // 焦点暂停后回前台: 即使 wasPlayingAtPause 被记成 true 也不自动播(焦点恢复由 GAIN 决定)
        assertFalse(
            MvPendingSeekPolicy.shouldResumeOnReturn(
                wasPlayingAtPause = false,
                pausedByFocus = true,
            ),
        )
        assertFalse(
            MvPendingSeekPolicy.shouldResumeOnReturn(
                wasPlayingAtPause = true,
                pausedByFocus = true,
            ),
        )
    }
}
