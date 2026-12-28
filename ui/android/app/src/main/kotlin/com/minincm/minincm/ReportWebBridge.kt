package com.minincm.minincm

import android.webkit.WebView
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature

/**
 * 年度报告活动页在 Android WebView 里的宿主伪装。
 *
 * 根因(2026-12-28 核对): 活动页按 UA 判定宿主身份。移动 UA + 非网易云 App
 * 会被页面包进移动端「打开 App」唤醒壳, 并且页面 actions 被清空成 {}:
 * 同意勾选框调用 actions.mutate 变成空操作, 点击又被外层唤醒壳劫持成
 * orpheus:// 深链。页面能显示、却所有按钮都点不动 —— 与按钮是否贴近系统
 * 手势条/触控落点坐标无关。
 *
 * 与 Linux WebKitGTK 宿主(ui/linux/runner/webview_host.cc)保持同一口径:
 * 用 Windows 桌面客户端 UA(>=3.1.45) 让页面走桌面客户端分支(不包唤醒壳、
 * 保留 actions)。代价是页面会经 window.parent 请求桌面 jsbridge
 * (user.isLogin / annualReport.saveImage 等), 所以文档起点注入一个同源隐藏
 * iframe 仿桌面桥; 数据仍由页面带 MUSIC_U cookie 走 web API 拉取。
 * 登录页不能套这套: LoginActivity 的官方移动授权页必须用移动 UA。
 */
internal object ReportWebBridge {
    const val USER_AGENT =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 " +
            "NeteaseMusicDesktop/3.1.45"

    private const val REPORT_ORIGIN = "https://sg.music.163.com"

    // 与 Linux 的 TOP_FRAME 一致；旧 WebView 的 evaluateJavascript 兜底也要校验来源。
    val SCRIPT: String =
        """
        (function () {
          if (window !== window.top || location.origin !== '$REPORT_ORIGIN') return;
          var proxy = null;
          function ensureParent() {
            if (proxy) return proxy;
            var host = document.body || document.documentElement;
            if (!host) return window;
            var frame = document.createElement('iframe');
            frame.setAttribute('aria-hidden', 'true');
            frame.style.cssText = 'display:none;width:0;height:0;border:0;';
            host.appendChild(frame);
            proxy = frame.contentWindow;
            var doc = proxy.document;
            doc.open();
            doc.write('<!doctype html><html><body><script>' +
              'window.addEventListener("message", function (e) {' +
              '  var d;' +
              '  try { d = JSON.parse(e.data); } catch (err) { return; }' +
              '  if (!d || d.type !== "jsbridge" || !d.isFromMnb) return;' +
              '  var result;' +
              '  if (d.method === "user.isLogin") result = {code: 200, login: true};' +
              '  else if (d.method === "annualReport.saveImage") result = {code: 200, status: "success"};' +
              '  else result = {code: 200};' +
              '  e.source.postMessage(JSON.stringify({' +
              '    type: "jsbridge", isFromMnb: false, seq: d.seq, result: result' +
              '  }), "*");' +
              '});' +
              '</script></body></html>');
            doc.close();
            return proxy;
          }
          try {
            Object.defineProperty(window, 'parent', {
              get: function () { return ensureParent(); },
              configurable: true
            });
          } catch (e) {}
        })();
        """.trimIndent()

    /**
     * 配好活动页 UA 并安装桌面协议桥。
     *
     * @return true = 桥已在文档起点注入; false = 当前 WebView 不支持
     * [WebViewFeature.DOCUMENT_START_SCRIPT], 调用方需在 onPageStarted 里兜底注入。
     */
    fun install(webView: WebView): Boolean {
        webView.settings.userAgentString = USER_AGENT
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            return false
        }
        WebViewCompat.addDocumentStartJavaScript(webView, SCRIPT, setOf(REPORT_ORIGIN))
        return true
    }
}
