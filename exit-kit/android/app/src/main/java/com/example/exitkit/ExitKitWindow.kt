package com.example.exitkit

import android.content.res.Configuration
import android.view.View
import android.widget.FrameLayout
import androidx.annotation.LayoutRes
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.updatePadding

internal fun AppCompatActivity.setExitKitContent(@LayoutRes layout: Int) {
    WindowCompat.setDecorFitsSystemWindows(window, false)
    setContentView(R.layout.activity_shell)
    val content = findViewById<FrameLayout>(R.id.exit_kit_content)
    layoutInflater.inflate(layout, content, true)

    val light = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK != Configuration.UI_MODE_NIGHT_YES
    WindowCompat.getInsetsController(window, window.decorView).apply {
        isAppearanceLightStatusBars = light
        isAppearanceLightNavigationBars = light
    }
    val root = findViewById<View>(R.id.exit_kit_root)
    ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
        val safe = insets.getInsets(
            WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout() or WindowInsetsCompat.Type.ime(),
        )
        view.updatePadding(left = safe.left, top = safe.top, right = safe.right, bottom = safe.bottom)
        WindowInsetsCompat.CONSUMED
    }
    ViewCompat.requestApplyInsets(root)
}
