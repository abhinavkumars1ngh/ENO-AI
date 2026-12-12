package local.eno.eno_mobile

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.view.WindowInsets
import android.view.WindowManager
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Bounded, non-blocking, un-dimmed Dynamic Island host Activity.
 *
 * - Never dims the underlying wallpaper or foreground app (`FLAG_DIM_BEHIND` cleared).
 * - Sizes the window tightly to the visible Dynamic Island surface with
 *   `FLAG_NOT_TOUCH_MODAL` (+ `FLAG_NOT_FOCUSABLE` unless explicitly typing),
 *   so all touches outside the visible ENO surface pass directly through to
 *   Instagram, Chrome, WhatsApp, or the home screen.
 * - Suppresses [EnoFloatingOverlayService] while visible so two ENO surfaces
 *   NEVER appear simultaneously, and hands live state back seamlessly when
 *   the user switches apps.
 */
class EnoAssistActivity : FlutterActivity() {
    private var tools: EnoAndroidTools? = null
    private var sensorBridge: EnoSensorBridge? = null
    private var initialAction: String? = null
    private var lastReplyText: String = ""
    private var lastStatusLabel: String = "eno."

    private fun dp(v: Float): Int = (v * resources.displayMetrics.density).toInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        window.addFlags(
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
        )
        window.setGravity(Gravity.TOP or Gravity.CENTER_HORIZONTAL)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                dimAmount = 0f
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
        // Start tightly bounded around the top island rather than full-screen.
        applyWindowBounds(widthDp = 360f, heightDp = 240f, focusable = false, compact = false)
    }

    override fun onResume() {
        super.onResume()
        // Guarantee ONLY ONE ENO surface is ever visible on screen.
        EnoFloatingOverlayService.setSuppressed(true)
    }

    override fun onStop() {
        super.onStop()
        // Hand live state back to the persistent non-blocking overlay if active.
        EnoFloatingOverlayService.updateSharedContent(
            status = lastStatusLabel,
            reply = lastReplyText,
        )
        EnoFloatingOverlayService.setSuppressed(false)
    }

    private fun computeCutoutTopY(compact: Boolean): Int {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val insets = windowManager.currentWindowMetrics.windowInsets
                val cutout = insets.displayCutout
                if (cutout != null && cutout.safeInsetTop > 0) {
                    return if (compact) {
                        ((cutout.safeInsetTop - dp(38f)) / 2).coerceIn(dp(4f), dp(14f))
                    } else {
                        ((cutout.safeInsetTop - dp(36f)) / 2).coerceIn(dp(4f), dp(12f))
                    }
                }
                val statusTop = insets.getInsets(WindowInsets.Type.statusBars()).top
                if (statusTop > 0) {
                    return ((statusTop - dp(36f)) / 2).coerceIn(dp(4f), dp(12f))
                }
            } catch (_: Throwable) {}
        }
        return dp(6f)
    }

    private fun applyWindowBounds(
        widthDp: Float,
        heightDp: Float,
        focusable: Boolean,
        compact: Boolean,
    ) {
        val screenW = resources.displayMetrics.widthPixels
        val screenH = resources.displayMetrics.heightPixels
        val targetW = dp(widthDp).coerceIn(dp(180f), screenW)
        val targetH = dp(heightDp).coerceIn(dp(44f), (screenH * 0.62f).toInt())

        val lp = window.attributes
        lp.gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
        lp.width = targetW
        lp.height = targetH
        lp.y = computeCutoutTopY(compact)
        lp.dimAmount = 0f

        if (focusable) {
            lp.flags = (lp.flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv()) or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        } else {
            lp.flags = lp.flags or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        }
        window.attributes = lp
    }

    override fun getBackgroundMode(): FlutterActivityLaunchConfigs.BackgroundMode {
        return FlutterActivityLaunchConfigs.BackgroundMode.transparent
    }

    override fun getInitialRoute(): String = "/assist"

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        initialAction = intent.getStringExtra("eno_assist_action")
            ?: intent.getStringExtra("eno_action")
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        initialAction = intent?.getStringExtra("eno_assist_action")
            ?: intent?.getStringExtra("eno_action")
        tools = EnoAndroidTools(this).also { it.attach(engine.dartExecutor.binaryMessenger) }
        sensorBridge = EnoSensorBridge(this).also { it.attach(engine.dartExecutor.binaryMessenger) }

        MethodChannel(engine.dartExecutor.binaryMessenger, "local.eno/assist")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialAction" -> {
                        val action = initialAction
                        initialAction = null
                        result.success(action)
                    }
                    "setWindowBounds" -> {
                        val w = (call.argument<Number>("widthDp") ?: 360).toFloat()
                        val h = (call.argument<Number>("heightDp") ?: 220).toFloat()
                        val focusable = call.argument<Boolean>("focusable") ?: false
                        val compact = call.argument<Boolean>("compact") ?: false
                        runOnUiThread {
                            applyWindowBounds(w, h, focusable, compact)
                        }
                        result.success(null)
                    }
                    "syncIslandContent" -> {
                        lastStatusLabel = call.argument<String>("status") ?: "eno."
                        lastReplyText = call.argument<String>("reply") ?: ""
                        EnoFloatingOverlayService.updateSharedContent(
                            status = lastStatusLabel,
                            reply = lastReplyText,
                        )
                        result.success(null)
                    }
                    "handOffToOverlay" -> {
                        lastStatusLabel = call.argument<String>("status") ?: "eno."
                        lastReplyText = call.argument<String>("reply") ?: ""
                        if (Settings.canDrawOverlays(this)) {
                            EnoFloatingOverlayService.updateSharedContent(
                                status = lastStatusLabel,
                                reply = lastReplyText,
                            )
                            val svc = Intent(this, EnoFloatingOverlayService::class.java)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(svc)
                            } else {
                                startService(svc)
                            }
                            EnoFloatingOverlayService.setSuppressed(false)
                            finish()
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    }
                    "dismiss" -> {
                        finish()
                        result.success(null)
                    }
                    "openFullApp" -> {
                        val launch = Intent(this, MainActivity::class.java).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        }
                        startActivity(launch)
                        finish()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        if (tools?.onRequestPermissionsResult(code, results) == true) return
        super.onRequestPermissionsResult(code, permissions, results)
    }

    override fun onDestroy() {
        sensorBridge?.dispose()
        sensorBridge = null
        EnoFloatingOverlayService.setSuppressed(false)
        super.onDestroy()
    }
}
