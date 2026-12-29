package local.eno.eno_mobile

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.Log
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
 * Stability guarantees:
 * - Starts immediately at fixed compact pill dimensions (232x48 dp) so no
 *   oversized initial card flashes before listening.
 * - Strictly idempotent `applyWindowBounds`: ignores duplicate identical calls
 *   so WindowManager never re-layouts on audio/frame updates.
 * - Never dims the underlying wallpaper or foreground app.
 * - Suppresses [EnoFloatingOverlayService] while active so only one surface exists.
 */
class EnoAssistActivity : FlutterActivity() {
    companion object {
        private const val TAG = "ENO_ISLAND"
    }

    private var tools: EnoAndroidTools? = null
    private var sensorBridge: EnoSensorBridge? = null
    private var initialAction: String? = null
    private var lastReplyText: String = ""
    private var lastStatusLabel: String = "eno."
    private var lastBoundsW: Int = -1
    private var lastBoundsH: Int = -1
    private var lastFocusable: Boolean? = null
    private var lastCompact: Boolean? = null

    private fun dp(v: Float): Int = (v * resources.displayMetrics.density).toInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Log.d(TAG, "onCreate: initializing compact non-blocking island window")
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.clearFlags(
            WindowManager.LayoutParams.FLAG_DIM_BEHIND or
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
        )
        // IMPORTANT: Keep FLAG_NOT_TOUCH_MODAL so outside touches pass through to
        // underlying apps, but NEVER set FLAG_NOT_FOCUSABLE on a foreground Activity
        // window — Android's InputDispatcher triggers an ANR ("Application does not
        // have a focused window") whenever a resumed Activity refuses focus.
        window.addFlags(
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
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
        // Start directly in compact pill bounds (or invisible 1x1 host when Native Live Alert mode is selected).
        if (EnoLiveAlertManager.isNativeModePreferred(this)) {
            EnoLiveAlertManager.startOrUpdate(
                this,
                status = "eno.  ·  Listening",
                body = "Listening to you...",
                chipText = "Listening",
            )
        }
        applyWindowBounds(widthDp = 232f, heightDp = 48f, focusable = false, compact = true)
    }

    override fun onResume() {
        super.onResume()
        // Guarantee ONLY ONE ENO surface is ever visible on screen.
        EnoFloatingOverlayService.setSuppressed(true)
    }

    override fun onStop() {
        super.onStop()
        if (EnoLiveAlertManager.isNativeModePreferred(this)) {
            EnoLiveAlertManager.syncIfNativeMode(
                this,
                status = lastStatusLabel,
                reply = lastReplyText,
            )
            return
        }
        // Hand live state back to the persistent non-blocking overlay if active.
        EnoFloatingOverlayService.updateSharedContent(
            status = lastStatusLabel,
            reply = lastReplyText,
        )
        EnoFloatingOverlayService.setSuppressed(false)
    }

    private fun isSplitTopShadeOem(): Boolean {
        val m = "${Build.MANUFACTURER} ${Build.BRAND}".lowercase()
        return m.contains("oppo") || m.contains("oneplus") || m.contains("realme")
    }

    private fun computeCutoutTopY(compact: Boolean): Int {
        val prefs = getSharedPreferences(EnoFloatingOverlayService.PREFS_ISLAND, MODE_PRIVATE)
        if (prefs.getBoolean(EnoFloatingOverlayService.KEY_USE_CUSTOM, false)) {
            return dp(prefs.getFloat(EnoFloatingOverlayService.KEY_OFFSET_Y_DP, 10f))
                .coerceIn(0, (resources.displayMetrics.heightPixels * 0.45f).toInt())
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val insets = windowManager.currentWindowMetrics.windowInsets
                val cutout = insets.displayCutout
                val statusTop = insets.getInsets(WindowInsets.Type.statusBars()).top
                val safeTop = maxOf(cutout?.safeInsetTop ?: 0, statusTop)
                if (isSplitTopShadeOem()) {
                    return (if (safeTop > 0) safeTop else dp(38f)) + dp(8f)
                }
                if (cutout != null && cutout.safeInsetTop > 0) {
                    return if (compact) {
                        ((cutout.safeInsetTop - dp(38f)) / 2).coerceIn(dp(4f), dp(14f))
                    } else {
                        ((cutout.safeInsetTop - dp(36f)) / 2).coerceIn(dp(4f), dp(12f))
                    }
                }
                if (statusTop > 0) {
                    return ((statusTop - dp(36f)) / 2).coerceIn(dp(4f), dp(12f))
                }
            } catch (_: Throwable) {}
        }
        return if (isSplitTopShadeOem()) dp(46f) else dp(6f)
    }

    private fun applyWindowBounds(
        widthDp: Float,
        heightDp: Float,
        focusable: Boolean,
        compact: Boolean,
    ) {
        val nativeLiveMode = EnoLiveAlertManager.isNativeModePreferred(this)
        val screenW = resources.displayMetrics.widthPixels
        val screenH = resources.displayMetrics.heightPixels
        // When Native ColorOS/Android 16 Live Alert is enabled, hide the custom compact
        // pill (1x1) so ONLY the system's native punch-hole Live Alert capsule appears!
        val targetW = if (nativeLiveMode && compact) 1 else dp(widthDp).coerceIn(dp(180f), screenW)
        val targetH = if (nativeLiveMode && compact) 1 else dp(heightDp).coerceIn(dp(44f), (screenH * 0.68f).toInt())

        // Strict idempotency: skip WindowManager relayout when bounds are unchanged.
        if (targetW == lastBoundsW &&
            targetH == lastBoundsH &&
            focusable == lastFocusable &&
            compact == lastCompact
        ) {
            return
        }
        lastBoundsW = targetW
        lastBoundsH = targetH
        lastFocusable = focusable
        lastCompact = compact
        Log.d(TAG, "applyWindowBounds: ${widthDp.toInt()}x${heightDp.toInt()}dp compact=$compact nativeLive=$nativeLiveMode focusable=$focusable")

        val lp = window.attributes
        val prefs = getSharedPreferences(EnoFloatingOverlayService.PREFS_ISLAND, MODE_PRIVATE)
        lp.gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
        lp.width = targetW
        lp.height = targetH
        lp.x = if (!nativeLiveMode && prefs.getBoolean(EnoFloatingOverlayService.KEY_USE_CUSTOM, false)) {
            dp(prefs.getFloat(EnoFloatingOverlayService.KEY_OFFSET_X_DP, 0f))
        } else {
            0
        }
        lp.y = if (nativeLiveMode && !compact) {
            // Sit cleanly below the native ColorOS Live Alert capsule when expanded
            computeCutoutTopY(compact = false) + dp(12f)
        } else {
            computeCutoutTopY(compact)
        }
        lp.dimAmount = 0f

        // Always keep the foreground Activity window focusable (prevents Android
        // "Application does not have a focused window" ANR) while FLAG_NOT_TOUCH_MODAL
        // ensures all touches outside the bounded island pass straight through.
        lp.flags = (lp.flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv()) or
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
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
        EnoInPhoneEngine.getInstance(applicationContext).attach(engine.dartExecutor.binaryMessenger)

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
                        EnoLiveAlertManager.syncIfNativeMode(
                            this,
                            status = lastStatusLabel,
                            reply = lastReplyText,
                        )
                        result.success(null)
                    }
                    "handOffToOverlay" -> {
                        lastStatusLabel = call.argument<String>("status") ?: "eno."
                        lastReplyText = call.argument<String>("reply") ?: ""
                        if (EnoLiveAlertManager.isNativeModePreferred(this)) {
                            EnoLiveAlertManager.syncIfNativeMode(
                                this,
                                status = lastStatusLabel,
                                reply = lastReplyText,
                            )
                            finish()
                            result.success(true)
                        } else if (Settings.canDrawOverlays(this)) {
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
