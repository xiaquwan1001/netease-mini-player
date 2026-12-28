package com.minincm.minincm

import android.view.View
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat

// 厂商不一定报告曲面屏防误触区。即使左右 inset 为 0 也留出 16dp；若返回手势
// 更宽则再移入 4dp。各系统区域从同一边缘量起，取最大值而非累加。
internal fun webSideInset(occluded: Int, gesture: Int, density: Float): Int =
    maxOf(occluded, (16 * density + 0.5f).toInt(), gesture + (4 * density + 0.5f).toInt())

internal fun applyWebInsets(root: View, header: View, web: View, start: Int, end: Int) {
    ViewCompat.setOnApplyWindowInsetsListener(root) { _, insets ->
        val bars = insets.getInsets(
            WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout() or
                WindowInsetsCompat.Type.ime(),
        )
        val gestures = insets.getInsets(WindowInsetsCompat.Type.systemGestures())
        val density = root.resources.displayMetrics.density
        header.setPadding(start + bars.left, bars.top, end + bars.right, 0)
        // 缩小真实 WebView 视口，而非仅盖住网页边沿。旋转/键盘变化后从原始值重算。
        web.setPadding(
            webSideInset(bars.left, gestures.left, density),
            0,
            webSideInset(bars.right, gestures.right, density),
            maxOf(bars.bottom, gestures.bottom),
        )
        WindowInsetsCompat.CONSUMED
    }
    ViewCompat.requestApplyInsets(root)
}
