package com.minincm.minincm

import android.webkit.CookieManager

/**
 * WebView cookie 投影(问题 1): Rust `Session.cookie` 是唯一事实源, WebView 只是投影.
 *
 * - 登录/切号: [apply] 先按 [LoginCookiePolicy] 只删登录键, 再把 Rust 当前会话
 *   (`session_web_cookie`, 已合并设备指纹)逐条投影到 `music.163.com` 并 flush;
 * - 登出/未登录([apply] 传 null): 只删登录键, 保留设备指纹与"记住上次账号"类 cookie,
 *   **不再 removeAllCookies** (与 LoginCookiePolicy 口径一致).
 *
 * 纯逻辑通过 [CookieJar] 注入, JVM 单测见 CookieProjectorTest.
 */
internal interface CookieJar {
    fun getCookie(url: String): String?
    fun setCookie(url: String, value: String)
    fun flush()
}

private class CookieManagerJar(private val manager: CookieManager) : CookieJar {
    override fun getCookie(url: String): String? = manager.getCookie(url)
    override fun setCookie(url: String, value: String) = manager.setCookie(url, value)
    override fun flush() = manager.flush()
}

internal object CookieProjector {
    // 年报域可能残留上个账号的 host-only 登录键, 先清子域再清父域。
    const val REPORT_URL = "https://sg.music.163.com"
    val CLEAR_URLS = listOf(REPORT_URL, "https://music.163.com", "https://163.com")

    /** Rust 会话唯一投影目标域. */
    const val TARGET_URL: String = "https://music.163.com/"

    /** 要删的登录键(委托 [LoginCookiePolicy], 单一策略源). */
    fun keysToClear(rawCookie: String): List<String> = LoginCookiePolicy.keysToClear(rawCookie)

    /**
     * 把 Rust cookie 串解析成可注入的 `key=value` 列表(去空白/空键/空值).
     * 保留全部有效键(含设备指纹/remember-me/登录键); 值里的 `=` 原样保留.
     */
    fun injectionPairs(activeCookie: String): List<String> =
        activeCookie.split(';').mapNotNull { piece ->
            val trimmed = piece.trim()
            val idx = trimmed.indexOf('=')
            if (idx <= 0) return@mapNotNull null
            val key = trimmed.substring(0, idx).trim()
            val value = trimmed.substring(idx + 1).trim()
            if (key.isEmpty() || value.isEmpty()) null else "$key=$value"
        }

    /** 只删登录键: host-only 与 `Domain=.<host>` 各写一次过期 Set-Cookie. */
    fun clearLoginKeys(jar: CookieJar) {
        for (url in CLEAR_URLS) {
            val raw = jar.getCookie(url) ?: continue
            val host = url.substringAfter("://", url)
            for (key in keysToClear(raw)) {
                jar.setCookie(url, "$key=; Max-Age=0; Path=/")
                jar.setCookie(url, "$key=; Domain=.$host; Max-Age=0; Path=/")
            }
        }
    }

    /** 入口: 清登录键 → 有会话则逐条注入 → flush. */
    fun apply(jar: CookieJar, activeCookie: String?, requireLogin: Boolean = false): Boolean {
        clearLoginKeys(jar)
        if (!activeCookie.isNullOrBlank()) {
            for (pair in injectionPairs(activeCookie)) {
                jar.setCookie(TARGET_URL, "$pair; Domain=.music.163.com; Path=/; Secure")
            }
        }
        jar.flush()
        if (!requireLogin) return true
        // setCookie/flush 不报错也可能写入失败, 或存在冲突的同名 host-only cookie。
        // 必须能在实际活动域读到当前 MUSIC_U, 不能把匿名/旧账号误报成没有听歌记录。
        val expected = musicUsers(activeCookie).singleOrNull() ?: return false
        return musicUsers(jar.getCookie(REPORT_URL)) == setOf(expected)
    }

    private fun musicUsers(raw: String?): Set<String> =
        injectionPairs(raw.orEmpty()).filter { it.startsWith("MUSIC_U=") }.toSet()

    fun apply(manager: CookieManager, activeCookie: String?, requireLogin: Boolean = false) =
        apply(CookieManagerJar(manager), activeCookie, requireLogin)

    fun clearLoginKeys(manager: CookieManager) =
        clearLoginKeys(CookieManagerJar(manager))
}
