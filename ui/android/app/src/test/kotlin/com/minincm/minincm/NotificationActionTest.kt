package com.minincm.minincm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationActionTest {
    @Test
    fun likeMustMatchTheMediaItemAndHaveAnOwner() {
        val target = LikeTarget(trackId = 77, accountId = 19)
        assertTrue(target.matches("77"))
        assertFalse(target.matches("1"))
        assertFalse(target.matches(null))
        assertFalse(target.matches(""))
        assertFalse(target.copy(trackId = -1).matches("-1"))
        assertFalse(target.copy(accountId = 0).matches("77"))
    }

    @Test
    fun queuePreservesClickTargetAndOriginalDeadline() {
        val action = NotificationAction("ncm.LIKE", LikeTarget(77, 19), atMs = 1000)
        assertTrue(action.isFresh(61_000))
        assertFalse(action.isFresh(61_001))
        assertFalse(action.isFresh(999))
        assertEquals(
            mapOf("trackId" to 77L, "accountId" to 19L, "atMs" to 1000L, "clickId" to action.clickId),
            action.arguments(),
        )
        val another = NotificationAction("ncm.LIKE", LikeTarget(77, 19), atMs = 1000)
        assertTrue(another.clickId > action.clickId)
        assertNull(NotificationAction("ncm.MODE").arguments())
    }
}
