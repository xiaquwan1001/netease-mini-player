package com.minincm.minincm

import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.view.Gravity
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat

/**
 * 只读网页容器(目前用于官方年度听歌报告活动页)。
 *
 * 年度报告是官方 H5 活动页, 不是公开 API: 页面登录态依赖 `MUSIC_U` cookie.
 * 问题 1 起 WebView cookie 只是 Rust 会话的投影.
 *
 * **投影必须在 WebView 创建之后、loadUrl 之前再做一次**(2026-12-28 1B301 根因):
 * Chromium/WebView 的 cookie store 是首个 WebView 创建时才懒加载磁盘持久化的旧罐,
 * 在 WebView 创建前经 `CookieManager.setCookie` 写入的内容会被旧罐覆盖/对请求不可见;
 * 旧版升级用户 WebView 罐里残留的旧 `MUSIC_U` 就会让年报 GET_REPORT_DATA 返回
 * 1B301(未登录)并退回同意页。三端口径统一为: 为活动页先清空 jar, 再注入
 * `rust.session_web_cookie()` 的唯一一份 cookie, 然后导航。
 * Dart 拉起本页前仍会先核对 Rust 会话并把 cookie 随 Intent 传入, 这里在 WebView
 * 就绪后重建 cookie 罐再加载。
 *
 * 与登录页刻意不同的两点:
 * 1. 活动页必须伪装成桌面客户端(桌面 UA + 隐藏 iframe 桌面协议桥, 见
 *    [ReportWebBridge])。移动 UA 会被页面当成外部浏览器套「打开 App」唤醒壳并
 *    清空 actions, 页面上同意勾选/开启等按钮全部点不动。
 * 2. 返回键先在页内后退(canGoBack), 退到栈底才关闭本页; 登录页因为 SPA
 *    history 太深才直接关闭, 活动页需要能回到上一屏。
 */
class WebPageActivity : ComponentActivity() {
    private lateinit var webView: WebView
    private lateinit var loadingBar: ProgressBar
    private var injectBridgeOnPageStarted = false

    private val backCallback = object : OnBackPressedCallback(true) {
        override fun handleOnBackPressed() {
            if (::webView.isInitialized && webView.canGoBack()) {
                webView.goBack()
            } else {
                finish()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        onBackPressedDispatcher.addCallback(this, backCallback)

        val url = intent.getStringExtra(EXTRA_URL).orEmpty()
        val title = intent.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }
            ?: "年度听歌报告"
        if (url.isBlank()) {
            finish()
            return
        }

        val activeCookie = intent.getStringExtra(EXTRA_COOKIE)
        CookieManager.getInstance().setAcceptCookie(true)
        loadingBar = ProgressBar(this).apply { visibility = ProgressBar.GONE }

        webView = WebView(this).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.loadsImagesAutomatically = true
            webViewClient = object : WebViewClient() {
                override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
                    loadingBar.visibility = ProgressBar.VISIBLE
                    if (injectBridgeOnPageStarted) {
                        view?.evaluateJavascript(ReportWebBridge.SCRIPT, null)
                    }
                }

                override fun onPageFinished(view: WebView?, url: String?) {
                    loadingBar.visibility = ProgressBar.GONE
                }

                override fun shouldOverrideUrlLoading(
                    view: WebView?,
                    request: WebResourceRequest?,
                ): Boolean {
                    val target = request?.url?.toString() ?: return false
                    val scheme = request.url.scheme?.lowercase()
                    if (scheme == "http" || scheme == "https") return false
                    // 非 http(s) 链接(如 orpheus://)交给系统处理; 没有 App 能接就忽略。
                    return try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(target)))
                        true
                    } catch (_: Exception) {
                        true
                    }
                }
            }
        }
        injectBridgeOnPageStarted = !ReportWebBridge.install(webView)
        CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true)

        val web = FrameLayout(this).apply {
            addView(webView, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
            addView(
                loadingBar,
                FrameLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT, Gravity.CENTER),
            )
        }

        val headerBg = ContextCompat.getColor(this, R.color.login_chrome_bg)
        val headerFg = ContextCompat.getColor(this, R.color.login_chrome_fg)
        val headerStartPadding = dp(16)
        val headerEndPadding = dp(4)
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(headerStartPadding, 0, headerEndPadding, 0)
            setBackgroundColor(headerBg)
        }
        header.addView(
            TextView(this).apply {
                text = title
                textSize = 16f
                setTextColor(headerFg)
                maxLines = 1
                ellipsize = android.text.TextUtils.TruncateAt.END
                layoutParams = LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f)
            },
        )
        header.addView(
            TextView(this).apply {
                text = "关闭"
                textSize = 16f
                setTextColor(headerFg)
                gravity = Gravity.CENTER
                setPadding(dp(16), dp(14), dp(16), dp(14))
                setOnClickListener { finish() }
            },
        )
        webView.setBackgroundColor(headerBg)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(headerBg)
        }
        root.addView(header, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        root.addView(web, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))

        WindowCompat.setDecorFitsSystemWindows(window, false)
        setContentView(root)
        val lightChrome = !isNightMode()
        WindowCompat.getInsetsController(window, root).apply {
            isAppearanceLightStatusBars = lightChrome
            isAppearanceLightNavigationBars = lightChrome
        }
        applyWebInsets(root, header, web, headerStartPadding, headerEndPadding)

        // WebView 已创建: 此刻 cookie store 才完成初始化。清空旧罐并按 Rust 会话
        // 重新投影, 全部完成后再导航(与 Linux ephemeral / Windows DeleteAllCookies 统一)。
        projectCookiesAndLoad(activeCookie, url)
    }

    private fun projectCookiesAndLoad(activeCookie: String?, url: String) {
        val manager = CookieManager.getInstance()
        loadingBar.visibility = ProgressBar.VISIBLE
        manager.removeAllCookies {
            if (isFinishing || isDestroyed || !::webView.isInitialized) return@removeAllCookies
            try {
                val ok = CookieProjector.apply(manager, activeCookie, requireLogin = true)
                if (!ok) {
                    // 不加载匿名页/旧账号页: 让用户回到入口重试或重新登录。
                    finish()
                    return@removeAllCookies
                }
                webView.loadUrl(url)
            } catch (_: Exception) {
                finish()
            }
        }
    }

    private fun dp(value: Int): Int =
        (value * resources.displayMetrics.density).toInt()

    private fun isNightMode(): Boolean =
        (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES

    override fun onDestroy() {
        if (::webView.isInitialized) {
            webView.stopLoading()
            webView.destroy()
        }
        super.onDestroy()
    }

    companion object {
        const val EXTRA_URL = "url"
        const val EXTRA_TITLE = "title"
        const val EXTRA_COOKIE = "cookie"
    }
}
