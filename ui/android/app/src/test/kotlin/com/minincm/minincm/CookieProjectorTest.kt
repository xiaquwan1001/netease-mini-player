package com.minincm.minincm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * CookieProjector 纯逻辑单测(问题 1):
 * - 清键: 只删 LoginCookiePolicy.CLEAR_KEYS;
 * - 注入: Rust 当前会话逐条投影到 music.163.com;
 * - 保留: 设备指纹 / remember-me 在只清登录键后仍在.
 */
class CookieProjectorTest {
    /** 简化版 CookieManager: 按 key 维护每个 url 的 cookie 串, 记录每次 setCookie 调用. */
    private class FakeCookieJar(initial: Map<String, String>) : CookieJar {
        var ignoreWrites = false
        val cookies: MutableMap<String, MutableMap<String, String>> = initial.mapValues { entry ->
            entry.value.split(';').mapNotNull { parsePair(it) }.toMap().toMutableMap()
        }.toMutableMap()
        val setCalls = mutableListOf<Pair<String, String>>()
        var flushCalls = 0

        override fun getCookie(url: String): String {
            val visible = mutableListOf(cookies[url])
            // 投影的 Domain=.music.163.com 对年报子域可见; host-only 登录键也可能同时存在。
            if (url == CookieProjector.REPORT_URL) visible.add(cookies[CookieProjector.TARGET_URL])
            return visible.filterNotNull().flatMap { it.entries }.joinToString("; ") {
                "${it.key}=${it.value}"
            }
        }

        override fun setCookie(url: String, value: String) {
            if (ignoreWrites) return
            setCalls.add(url to value)
            val attrs = value.split(';').map { it.trim() }
            val first = attrs.first()
            val idx = first.indexOf('=')
            if (idx <= 0) return
            val key = first.substring(0, idx).trim()
            val rawValue = first.substring(idx + 1).trim()
            if (key.isEmpty()) return
            val target = cookies.getOrPut(url) { linkedMapOf() }
            if (attrs.any { it.equals("Max-Age=0", ignoreCase = true) }) {
                target.remove(key)
            } else if (rawValue.isNotEmpty()) {
                target[key] = rawValue
            }
        }

        override fun flush() {
            flushCalls += 1
        }

        fun valueOf(url: String, key: String): String? = cookies[url]?.get(key)

        private fun parsePair(piece: String): Pair<String, String>? {
            val idx = piece.indexOf('=')
            if (idx <= 0) return null
            val key = piece.substring(0, idx).trim()
            val value = piece.substring(idx + 1).trim()
            return if (key.isEmpty() || value.isEmpty()) null else key to value
        }
    }

    private fun baseJar() = FakeCookieJar(
        mapOf(
            "https://music.163.com" to
                "MUSIC_U=old; __csrf=oldcsrf; _ntes_nuid=keep; __remember_me=1; MUSIC_A=anon; JSESSIONID-WYYY=w",
            "https://163.com" to "MUSIC_U=old; NMTID=keep2; _ntes_nnid=n,1",
        ),
    )

    @Test
    fun logoutOnlyClearsLoginKeysAndKeepsDeviceFingerprint() {
        val jar = baseJar()
        CookieProjector.apply(jar, null)

        // 登录键在两个域都被删
        assertEquals(null, jar.valueOf("https://music.163.com", "MUSIC_U"))
        assertEquals(null, jar.valueOf("https://music.163.com", "__csrf"))
        assertEquals(null, jar.valueOf("https://music.163.com", "MUSIC_A"))
        assertEquals(null, jar.valueOf("https://music.163.com", "JSESSIONID-WYYY"))
        assertEquals(null, jar.valueOf("https://163.com", "MUSIC_U"))
        // 设备指纹 / remember-me 保留
        assertEquals("keep", jar.valueOf("https://music.163.com", "_ntes_nuid"))
        assertEquals("1", jar.valueOf("https://music.163.com", "__remember_me"))
        assertEquals("keep2", jar.valueOf("https://163.com", "NMTID"))
        assertEquals("n,1", jar.valueOf("https://163.com", "_ntes_nnid"))
        assertEquals(1, jar.flushCalls)
        // 删除动作只针对登录键, 没有任何设备键的 Max-Age=0
        assertTrue(jar.setCalls.none { it.second.contains("_ntes_nuid=") || it.second.contains("__remember_me=") })
        assertTrue(jar.setCalls.none { it.second.contains("removeAll") })
    }

    @Test
    fun loginProjectsRustSessionAndOverwritesStaleCredentials() {
        val jar = baseJar()
        val active = "MUSIC_U=new; __csrf=c2; _ntes_nuid=rustdev; __remember_me=true; NMTID=t2"
        CookieProjector.apply(jar, active)

        assertEquals("new", jar.valueOf(CookieProjector.TARGET_URL, "MUSIC_U"))
        assertEquals("c2", jar.valueOf(CookieProjector.TARGET_URL, "__csrf"))
        assertEquals("rustdev", jar.valueOf(CookieProjector.TARGET_URL, "_ntes_nuid"))
        assertEquals("true", jar.valueOf(CookieProjector.TARGET_URL, "__remember_me"))
        // 注入目标只有 music.163.com, 且每条都带 Domain=.music.163.com
        val injections = jar.setCalls.filter { it.first == CookieProjector.TARGET_URL }
        assertEquals(5, injections.size)
        assertTrue(injections.all { it.second.contains("Domain=.music.163.com") })
        assertEquals(1, jar.flushCalls)
    }

    @Test
    fun reportAfterUpgradeReplacesStaleSubdomainLoginAndChecksActualVisibility() {
        val report = CookieProjector.REPORT_URL
        val jar = FakeCookieJar(mapOf(report to "MUSIC_U=old; __remember_me=1"))
        assertTrue(CookieProjector.apply(jar, "MUSIC_U=new=; __csrf=c2", requireLogin = true))
        assertEquals("1", jar.valueOf(report, "__remember_me"))
        assertFalse(jar.getCookie(report).contains("MUSIC_U=old"))
        assertTrue(jar.getCookie(report).contains("MUSIC_U=new="))
        assertFalse(CookieProjector.apply(baseJar(), null, requireLogin = true))
        assertFalse(CookieProjector.apply(baseJar(), "MUSIC_A=guest", requireLogin = true))
    }

    @Test
    fun reportRejectsMissingOrConflictingWebViewLogin() {
        val jar = FakeCookieJar(emptyMap()).apply { ignoreWrites = true }
        assertFalse(CookieProjector.apply(jar, "MUSIC_U=new", requireLogin = true))
        val conflicting = FakeCookieJar(mapOf(CookieProjector.REPORT_URL to "MUSIC_U=old; MUSIC_U2=new"))
        conflicting.ignoreWrites = true
        conflicting.cookies[CookieProjector.TARGET_URL] = mutableMapOf("MUSIC_U" to "new")
        assertFalse(CookieProjector.apply(conflicting, "MUSIC_U=new", requireLogin = true))
    }

    @Test
    fun injectionPairsDropsInvalidPiecesAndKeepsValuesWithEquals() {
        val pairs = CookieProjector.injectionPairs(
            " MUSIC_U=abc=def ; ; novalue; =empty; __csrf= c ; empty= ; _ntes_nuid=n ",
        )
        assertEquals(
            listOf("MUSIC_U=abc=def", "__csrf=c", "_ntes_nuid=n"),
            pairs,
        )
    }

    @Test
    fun keysToClearSharesLoginCookiePolicy() {
        val raw = "MUSIC_U=x; MUSIC_A=y; __csrf=z; JSESSIONID-WYYY=w; os=android; _ntes_nuid=n"
        assertEquals(
            listOf("MUSIC_U", "MUSIC_A", "__csrf", "JSESSIONID-WYYY"),
            CookieProjector.keysToClear(raw),
        )
        assertTrue(LoginCookiePolicy.hasLoginCookie(raw))
        assertFalse(LoginCookiePolicy.hasLoginCookie("_ntes_nuid=n; __remember_me=1"))
    }
}
