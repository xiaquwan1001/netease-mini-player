package com.minincm.minincm

import java.util.concurrent.atomic.AtomicLong

/** 点击时的红心归属。图标还是上一首或账号尚未就绪时，不能构造可写的动作。 */
internal data class LikeTarget(val trackId: Long, val accountId: Long) {
    fun matches(mediaId: String?): Boolean =
        trackId > 0 && accountId > 0 && mediaId?.toLongOrNull() == trackId
}

/** 直连和无 Activity 兜底用同一份快照，排队、拉起、反复握手都不刷新时间戳。 */
internal data class NotificationAction(
    val command: String,
    val target: LikeTarget? = null,
    val atMs: Long = System.currentTimeMillis(),
    val clickId: Long = nextId.incrementAndGet(),
) {
    private companion object {
        val nextId = AtomicLong()
    }

    fun isFresh(nowMs: Long = System.currentTimeMillis()): Boolean = nowMs - atMs in 0..60_000L

    fun arguments(): Map<String, Long>? = target?.let {
        mapOf("trackId" to it.trackId, "accountId" to it.accountId, "atMs" to atMs, "clickId" to clickId)
    }
}
