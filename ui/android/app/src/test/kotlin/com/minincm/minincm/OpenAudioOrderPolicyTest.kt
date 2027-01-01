package com.minincm.minincm

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 外部「打开音频」乱序判定单测(JVM, 不需要设备)。
 *
 * 锁的是: content:// 慢拷贝晚到回主线程时, 若用户已打开更新的音频(序号更大),
 * 旧结果必须被丢弃, 不能覆盖后打开的那个。
 */
class OpenAudioOrderPolicyTest {
    @Test
    fun firstRequestIsAccepted() {
        assertTrue(OpenAudioOrderPolicy.shouldDeliver(lastSeq = 0L, seq = 1L))
    }

    @Test
    fun newerRequestIsAcceptedInOrder() {
        assertTrue(OpenAudioOrderPolicy.shouldDeliver(lastSeq = 1L, seq = 2L))
    }

    @Test
    fun lateResultFromOlderRequestIsDropped() {
        // 先打开的大文件 A(seq=1) 慢拷贝晚到, 后打开的 B(seq=2) 已排队/交付
        assertFalse(OpenAudioOrderPolicy.shouldDeliver(lastSeq = 2L, seq = 1L))
        // 同一请求重复回主线程也只交付一次
        assertFalse(OpenAudioOrderPolicy.shouldDeliver(lastSeq = 2L, seq = 2L))
    }
}
