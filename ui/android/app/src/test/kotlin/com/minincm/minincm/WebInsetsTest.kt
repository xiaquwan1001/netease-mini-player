package com.minincm.minincm

import org.junit.Assert.assertEquals
import org.junit.Test

class WebInsetsTest {
    @Test
    fun keepsMarginEvenWhenThePhoneReportsNoInsets() {
        assertEquals(48, webSideInset(0, 0, 3f))
        assertEquals(40, webSideInset(0, 0, 2.5f))
    }

    @Test
    fun protectsBothGestureEdgesAndDoesNotDoubleCountLandscapeCutout() {
        assertEquals(84, webSideInset(0, 72, 3f))
        assertEquals(126, webSideInset(126, 72, 3f))
        assertEquals(48, webSideInset(15, 18, 3f))
    }
}
