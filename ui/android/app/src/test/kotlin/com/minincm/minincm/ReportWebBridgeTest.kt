package com.minincm.minincm

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ReportWebBridgeTest {
    @Test
    fun usesDesktopClientUaSoThePageKeepsInPageActions() {
        val ua = ReportWebBridge.USER_AGENT
        // 页面 isSupportedReportDesktop(): Windows + NeteaseMusicDesktop/>=3.1.45
        assertTrue(ua.contains("Windows NT"))
        assertTrue(ua.contains("NeteaseMusicDesktop/3.1.45"))
        // 不能带 Mobile, 否则仍会命中外部移动浏览器分支(套唤醒壳/清空 actions)
        assertFalse(ua.contains("Mobile"))
    }

    @Test
    fun guardsParentOverrideOnSubframesAndUnrelatedOrigins() {
        val script = ReportWebBridge.SCRIPT
        val override = script.indexOf("Object.defineProperty(window, 'parent'")
        assertTrue(script.indexOf("window !== window.top") in 0 until override)
        assertTrue(script.indexOf("location.origin !== 'https://sg.music.163.com'") in 0 until override)
    }

    @Test
    fun injectsDesktopJsBridgeForUserAndImageRequests() {
        val script = ReportWebBridge.SCRIPT
        assertTrue(script.contains("'parent'"))
        assertTrue(script.contains("jsbridge"))
        assertTrue(script.contains("isFromMnb"))
        assertTrue(script.contains("user.isLogin"))
        assertTrue(script.contains("annualReport.saveImage"))
    }
}
