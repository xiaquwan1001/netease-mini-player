package com.minincm.minincm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.pow

/**
 * 淡出被提前打断时的收尾计划单测(JVM, 不需要设备)。
 *
 * 锁的是候选 6 的口径: cancelFade 打断淡出且仍有排队的暂停/停止时,
 * 必须先恢复目标音量再执行该动作(否则暂停落地后音量停在中途);
 * 没有排队动作时不动音量。
 *
 * P2-4 补充: 淡出挂起期间增益变化(configure)不截断淡出、不立即执行 pending,
 * 淡出收尾时用**新**目标音量恢复; setUserVolume 打断并落地 pending 的口径不变(在 Service 侧)。
 */
class FadeCancelPolicyTest {
    @Test
    fun interruptedFadeOutRestoresTargetBeforeRunningPending() {
        val plan = FadeCancelPolicy.plan(hasPendingAfterFadeOut = true)
        assertTrue(plan.restoreTargetVolume)
        assertTrue(plan.runPendingAction)
    }

    @Test
    fun noPendingActionLeavesVolumeAlone() {
        val plan = FadeCancelPolicy.plan(hasPendingAfterFadeOut = false)
        assertFalse(plan.restoreTargetVolume)
        assertFalse(plan.runPendingAction)
    }

    @Test
    fun gainChangeDuringRunningFadeOutIsDeferredToFadeOutEnd() {
        // pending 动作与淡出动画都在 ⇒ 增益变化只记目标, 不 cancelFade、不立即暂停
        assertTrue(
            FadeOutGainPolicy.shouldDeferGainChange(
                fadeOutPending = true,
                fadeAnimatorRunning = true,
            ),
        )
        // 光有 pending 没有动画(没人会来收尾) ⇒ 不延后, 走既有 cancelFade 兜底落地
        assertFalse(
            FadeOutGainPolicy.shouldDeferGainChange(
                fadeOutPending = true,
                fadeAnimatorRunning = false,
            ),
        )
        // 没挂起淡出 ⇒ 不延后, 走既有 last-wins 增益接管
        assertFalse(
            FadeOutGainPolicy.shouldDeferGainChange(
                fadeOutPending = false,
                fadeAnimatorRunning = true,
            ),
        )
        assertFalse(
            FadeOutGainPolicy.shouldDeferGainChange(
                fadeOutPending = false,
                fadeAnimatorRunning = false,
            ),
        )
    }

    @Test
    fun deferredGainChangeDoesNotRunPendingBeforeFadeOutEnds() {
        val events = mutableListOf<String>()
        var pending: (() -> Unit)? = { events += "pause" }
        // 模拟 applyGainChange 在淡出挂起时到达
        val deferred = FadeOutGainPolicy.shouldDeferGainChange(
            fadeOutPending = pending != null,
            fadeAnimatorRunning = true,
        )
        if (deferred) {
            // 只更新目标增益(appliedGainDb = gainDb); 淡出仍在跑, pending 未执行
            events += "gain-updated"
        } else {
            pending?.invoke()
            pending = null
        }
        assertEquals(listOf("gain-updated"), events)
        assertTrue(pending != null)
        // 淡出 onDone: 先把音量恢复到**新**目标, 再落地 pending
        val restored = FadeOutGainPolicy.targetVolumeFor(userVolume = 0.8f, gainDb = -6.0)
        events += "restore:$restored"
        pending?.invoke()
        pending = null
        assertEquals("gain-updated", events[0])
        assertTrue(events[1].startsWith("restore:"))
        assertEquals("pause", events[2])
    }

    @Test
    fun fadeOutCompletionRestoresNewTargetVolumeNotOldOne() {
        // 淡出开始时的旧目标(0 dB, 用户音量 0.8) = 0.8
        val oldTarget = FadeOutGainPolicy.targetVolumeFor(userVolume = 0.8f, gainDb = 0.0)
        assertEquals(0.8f, oldTarget, 1e-4f)
        // 淡出挂起期间 configure 把目标改成 -6 dB ⇒ 收尾恢复的是新目标, 不是旧值
        val newTarget = FadeOutGainPolicy.targetVolumeFor(userVolume = 0.8f, gainDb = -6.0)
        assertEquals(0.8f * 10f.pow(-6f / 20f), newTarget, 1e-4f)
        assertTrue(newTarget < oldTarget)
        assertTrue(newTarget > 0f)
        // 正增益在系统音量满时自然封顶 1.0
        assertEquals(1.0f, FadeOutGainPolicy.targetVolumeFor(userVolume = 1.0f, gainDb = 12.0), 1e-4f)
        // 增益 0 dB / 系统音量 0.5 保持原值
        assertEquals(0.5f, FadeOutGainPolicy.targetVolumeFor(userVolume = 0.5f, gainDb = 0.0), 1e-4f)
    }
}
