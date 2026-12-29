package local.eno.eno_mobile

import android.animation.ValueAnimator
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import java.util.concurrent.atomic.AtomicBoolean
import android.view.MotionEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import android.view.animation.OvershootInterpolator
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.sqrt

/**
 * Non-blocking native Android Dynamic Island floating companion
 * (`TYPE_APPLICATION_OVERLAY`).
 *
 * Key guarantees:
 * - Never creates a full-screen touch-blocking window (`WRAP_CONTENT` with
 *   `FLAG_NOT_FOCUSABLE | FLAG_NOT_TOUCH_MODAL | FLAG_WATCH_OUTSIDE_TOUCH`),
 *   so users can scroll Instagram, browse Chrome, type in WhatsApp, and use
 *   navigation gestures completely normally while ENO lives at the top cutout.
 * - Anchors dynamically around the device's actual DisplayCutout / status bar.
 * - Preserves one continuous [EnoLivingBearView] instance smoothly scaling
 *   between compact pill (26 dp) and expanded island (46 dp) without resetting.
 * - Tapping outside while expanded collapses back to the compact pill without
 *   intercepting the underlying app's interaction.
 * - Never runs secret background mic/camera capture; provides a clear
 *   persistent notification with an immediate Stop/Hide action.
 */
class EnoFloatingOverlayService : Service(), SensorEventListener {

    companion object {
        private const val TAG = "ENO_OVERLAY"
        private const val CHANNEL_ID = "eno_floating_companion"
        private const val NOTIF_ID = 4912
        private const val ACTION_STOP = "local.eno.eno_mobile.STOP_FLOATING_OVERLAY"
        const val PREFS_ISLAND = "eno_island_prefs"
        const val KEY_USE_CUSTOM = "island_use_custom_pos"
        const val KEY_OFFSET_X_DP = "island_offset_x_dp"
        const val KEY_OFFSET_Y_DP = "island_offset_y_dp"

        @Volatile
        private var activeInstance: EnoFloatingOverlayService? = null

        private val overlayAttached = AtomicBoolean(false)

        @Volatile
        private var suppressedByActivity: Boolean = false

        @Volatile
        private var sharedStatusText: String = "eno."

        @Volatile
        private var sharedReplyText: String = ""

        fun setSuppressed(suppressed: Boolean) {
            suppressedByActivity = suppressed
            activeInstance?.applySuppression(suppressed)
        }

        fun updateSharedContent(status: String, reply: String) {
            sharedStatusText = status
            sharedReplyText = reply
            activeInstance?.applySharedContent(status, reply)
        }

        fun updateSharedPose(pose: String, bubble: String) {
            activeInstance?.applyPoseFromApp(pose, bubble)
        }

        fun refreshPositionFromPrefs() {
            activeInstance?.applySavedPositionNow()
        }

        fun getSavedPosition(context: Context): Map<String, Any> {
            val p = context.getSharedPreferences(PREFS_ISLAND, Context.MODE_PRIVATE)
            return mapOf(
                "useCustom" to p.getBoolean(KEY_USE_CUSTOM, false),
                "offsetXDp" to p.getFloat(KEY_OFFSET_X_DP, 0f).toDouble(),
                "offsetYDp" to p.getFloat(KEY_OFFSET_Y_DP, 10f).toDouble(),
            )
        }

        fun savePosition(context: Context, useCustom: Boolean, offsetXDp: Float, offsetYDp: Float) {
            context.getSharedPreferences(PREFS_ISLAND, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(KEY_USE_CUSTOM, useCustom)
                .putFloat(KEY_OFFSET_X_DP, offsetXDp.coerceIn(-160f, 160f))
                .putFloat(KEY_OFFSET_Y_DP, offsetYDp.coerceIn(0f, 180f))
                .apply()
            refreshPositionFromPrefs()
        }
    }

    private lateinit var windowManager: WindowManager
    private lateinit var sensorManager: SensorManager
    private var sensorThread: HandlerThread? = null
    private var rootView: LinearLayout? = null
    private var bearView: EnoLivingBearView? = null
    private var statusView: TextView? = null
    private var replyView: TextView? = null
    private var actionsRow: LinearLayout? = null
    private var bubbleView: TextView? = null
    private var params: WindowManager.LayoutParams? = null
    private var expanded = false
    private var lastShakeMs = 0L
    private var userDraggedHorizontally = false

    private fun applySuppression(suppressed: Boolean) {
        rootView?.post {
            rootView?.visibility = if (suppressed) View.GONE else View.VISIBLE
        }
    }

    private fun applySharedContent(status: String, reply: String) {
        rootView?.post {
            statusView?.text = status.ifBlank { "eno." }
            replyView?.text = reply
            replyView?.visibility =
                if (expanded && reply.isNotBlank()) View.VISIBLE else View.GONE
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Android 8+ requires startForeground() immediately on startForegroundService()
        // even when stopping right away, preventing ForegroundServiceDidNotStartInTime ANR.
        try {
            startForeground(NOTIF_ID, buildNotification())
        } catch (t: Throwable) {
            Log.e(TAG, "startForeground failed", t)
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_STOP || !Settings.canDrawOverlays(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        // Never draw the old custom overlay window when Native Live Alert mode is active.
        if (EnoLiveAlertManager.isNativeModePreferred(this)) {
            EnoLiveAlertManager.startOrUpdate(this)
            stopSelf()
            return START_NOT_STICKY
        }
        if (rootView == null) {
            attachDynamicIslandOverlay()
            registerLightweightMotion()
        }
        return START_STICKY
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        repositionAroundCutout()
    }

    private fun buildNotification(): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = NotificationChannel(
                CHANNEL_ID,
                "ENO Dynamic Island",
                NotificationManager.IMPORTANCE_LOW,
            )
            ch.description = "Keeps ENO's compact top Dynamic Island available while you use other apps"
            val nm = getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(ch)
        }
        val stopIntent = Intent(this, EnoFloatingOverlayService::class.java)
            .setAction(ACTION_STOP)
        val stopPending = PendingIntent.getService(
            this,
            901,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("ENO Dynamic Island is active")
            .setContentText("Tap here to hide ENO anytime.")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(stopPending)
            .setOngoing(true)
            .build()
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun isSplitTopShadeOem(): Boolean {
        val m = "${Build.MANUFACTURER} ${Build.BRAND}".lowercase()
        return m.contains("oppo") || m.contains("oneplus") || m.contains("realme")
    }

    /** Computes a safe top Y offset anchored neatly around the device's cutout.
     *  On Oppo / OnePlus / Realme (ColorOS), the system split Notification &
     *  Quick Settings shade intercepts touches inside the status bar strip, so
     *  we anchor just below the status bar where taps & drags work reliably. */
    private fun computeCutoutTopY(): Int {
        val prefs = getSharedPreferences(PREFS_ISLAND, Context.MODE_PRIVATE)
        if (prefs.getBoolean(KEY_USE_CUSTOM, false)) {
            return (prefs.getFloat(KEY_OFFSET_Y_DP, 10f) * resources.displayMetrics.density).toInt()
                .coerceIn(0, resources.displayMetrics.heightPixels - dp(80))
        }
        var safeTop = 0
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val insets = windowManager.currentWindowMetrics.windowInsets
                val cutout = insets.displayCutout
                val statusTop = insets.getInsets(WindowInsets.Type.statusBars()).top
                safeTop = maxOf(cutout?.safeInsetTop ?: 0, statusTop)
                if (isSplitTopShadeOem()) {
                    return (if (safeTop > 0) safeTop else dp(38)) + dp(8)
                }
                if (cutout != null && cutout.safeInsetTop > 0) {
                    val top = (cutout.safeInsetTop - dp(34)) / 2
                    return top.coerceIn(dp(4), dp(14))
                }
                if (statusTop > 0) {
                    return ((statusTop - dp(34)) / 2).coerceIn(dp(4), dp(14))
                }
            } catch (_: Throwable) {}
        }
        return if (isSplitTopShadeOem()) dp(46) else dp(8)
    }

    private fun computeInitialX(): Int {
        val prefs = getSharedPreferences(PREFS_ISLAND, Context.MODE_PRIVATE)
        if (prefs.getBoolean(KEY_USE_CUSTOM, false)) {
            return (prefs.getFloat(KEY_OFFSET_X_DP, 0f) * resources.displayMetrics.density).toInt()
        }
        return 0
    }

    private fun applySavedPositionNow() {
        rootView?.post {
            val lp = params ?: return@post
            val container = rootView ?: return@post
            lp.x = computeInitialX()
            lp.y = computeCutoutTopY()
            try {
                windowManager.updateViewLayout(container, lp)
            } catch (_: Throwable) {}
        }
    }

    private fun repositionAroundCutout() {
        val lp = params ?: return
        val container = rootView ?: return
        if (!userDraggedHorizontally) {
            lp.x = computeInitialX()
        }
        lp.y = computeCutoutTopY()
        try {
            windowManager.updateViewLayout(container, lp)
        } catch (_: Throwable) {}
    }

    private fun attachDynamicIslandOverlay() {
        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(12), dp(6), dp(12), dp(6))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F70A0A0A"))
                cornerRadius = dp(24).toFloat()
                setStroke(dp(1), Color.parseColor("#2AFFFFFF"))
            }
            elevation = dp(8).toFloat()
            scaleX = 0.72f
            scaleY = 0.72f
            alpha = 0f
        }

        // Top compact Dynamic Island pill row (Living Bear | cutout space | status)
        val topRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val bear = EnoLivingBearView(this).apply {
            setPose("waving", EnoLivingBearView.Accent.WAKING)
            layoutParams = LinearLayout.LayoutParams(dp(26), dp(26))
            contentDescription = "ENO living bear companion"
        }
        bearView = bear
        topRow.addView(bear)

        val cutoutSpacer = View(this).apply {
            layoutParams = LinearLayout.LayoutParams(dp(28), dp(1))
        }
        topRow.addView(cutoutSpacer)

        val status = TextView(this).apply {
            text = sharedStatusText.ifBlank { "eno." }
            textSize = 13f
            setTextColor(Color.WHITE)
            setPadding(dp(4), 0, dp(2), 0)
        }
        statusView = status
        topRow.addView(status)
        container.addView(topRow)

        val reply = TextView(this).apply {
            text = sharedReplyText
            textSize = 13.5f
            setTextColor(Color.parseColor("#ECEFEF"))
            visibility = View.GONE
            maxLines = 4
            setPadding(dp(4), dp(8), dp(4), dp(2))
            maxWidth = dp(290)
        }
        replyView = reply
        container.addView(reply)

        val bubble = TextView(this).apply {
            textSize = 12f
            setTextColor(Color.parseColor("#E8D59E"))
            visibility = View.GONE
            setPadding(dp(4), dp(4), dp(4), dp(2))
            maxLines = 2
        }
        bubbleView = bubble
        container.addView(bubble)

        // Expanded quick-action strip (hidden when collapsed so pill stays unobtrusive)
        val actions = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_HORIZONTAL
            visibility = View.GONE
            setPadding(0, dp(8), 0, dp(2))
        }
        actions.addView(makeActionChip("Talk", primary = true) {
            collapseIsland()
            launchAssist(null)
        })
        actions.addView(makeActionChip("Photo") {
            collapseIsland()
            launchAssist("photo")
        })
        actions.addView(makeActionChip("Plan") {
            collapseIsland()
            launchPlanner()
        })
        actions.addView(makeActionChip("App") {
            collapseIsland()
            launchMainApp()
        })
        actions.addView(makeActionChip("Hide") {
            stopSelf()
        })
        actionsRow = actions
        container.addView(actions)

        val overlayType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayType,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            x = computeInitialX()
            y = computeCutoutTopY()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
        params = lp

        // Collapse automatically when user taps outside in another app (never blocks touch!)
        container.setOnTouchListener { _, event ->
            if (event.action == MotionEvent.ACTION_OUTSIDE && expanded) {
                collapseIsland()
                return@setOnTouchListener false
            }
            false
        }

        // Tapping the bear directly gives affectionate petting without hijacking expand
        bear.setOnTouchListener { _, event ->
            if (event.action == MotionEvent.ACTION_UP) {
                val nx = (event.x / bear.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                val ny = (event.y / bear.height.coerceAtLeast(1)).coerceIn(0f, 1f)
                bear.triggerPetReaction(nx, ny)
                true
            } else {
                event.action == MotionEvent.ACTION_DOWN
            }
        }

        // Tapping or dragging anywhere on the pill header expands/collapses or moves smoothly
        var initX = 0
        var initY = 0
        var touchX = 0f
        var touchY = 0f
        var moved = false
        val minDragY = if (isSplitTopShadeOem()) computeCutoutTopY() else dp(4)
        val pillDragListener = View.OnTouchListener { _, event ->
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    initX = lp.x
                    initY = lp.y
                    touchX = event.rawX
                    touchY = event.rawY
                    moved = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (event.rawX - touchX).toInt()
                    val dy = (event.rawY - touchY).toInt()
                    if (abs(dx) > dp(8) || abs(dy) > dp(8)) {
                        moved = true
                        userDraggedHorizontally = true
                        lp.x = initX + dx
                        lp.y = (initY + dy).coerceIn(minDragY, resources.displayMetrics.heightPixels - dp(120))
                        try { windowManager.updateViewLayout(container, lp) } catch (_: Throwable) {}
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!moved) {
                        if (expanded) collapseIsland() else expandIsland()
                    } else {
                        // Persist dragged position so Dynamic Island stays where the user placed it!
                        val d = resources.displayMetrics.density.coerceAtLeast(1f)
                        savePosition(
                            this,
                            useCustom = true,
                            offsetXDp = lp.x / d,
                            offsetYDp = lp.y / d,
                        )
                    }
                    true
                }
                else -> false
            }
        }
        topRow.setOnTouchListener(pillDragListener)
        status.setOnTouchListener(pillDragListener)

        if (!overlayAttached.compareAndSet(false, true)) {
            Log.d(TAG, "attachDynamicIslandOverlay: already attached, reusing single window")
            return
        }
        Log.d(TAG, "attachDynamicIslandOverlay: adding single TYPE_APPLICATION_OVERLAY window")
        rootView = container
        if (suppressedByActivity) {
            container.visibility = View.GONE
        }
        try {
            windowManager.addView(container, lp)
            // Smooth spring emergence from the camera cutout
            container.animate()
                .scaleX(1f)
                .scaleY(1f)
                .alpha(1f)
                .setDuration(260L)
                .setInterpolator(OvershootInterpolator(1.08f))
                .start()
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to attach overlay window", t)
            overlayAttached.set(false)
            stopSelf()
        }
    }

    private var bearSizeAnimator: ValueAnimator? = null

    private fun animateBearSize(targetDp: Int) {
        val bear = bearView ?: return
        val lp = bear.layoutParams ?: return
        val start = lp.width
        val end = dp(targetDp)
        if (start == end) return
        bearSizeAnimator?.cancel()
        bearSizeAnimator = ValueAnimator.ofInt(start, end).apply {
            duration = 240L
            interpolator = DecelerateInterpolator()
            addUpdateListener { anim ->
                val v = anim.animatedValue as Int
                lp.width = v
                lp.height = v
                bear.layoutParams = lp
            }
            start()
        }
    }

    private fun expandIsland() {
        if (expanded) return
        expanded = true
        actionsRow?.visibility = View.VISIBLE
        if (sharedReplyText.isNotBlank()) {
            replyView?.text = sharedReplyText
            replyView?.visibility = View.VISIBLE
        }
        animateBearSize(44)
        rootView?.animate()?.scaleX(1.02f)?.scaleY(1.02f)?.setDuration(140L)?.withEndAction {
            rootView?.animate()?.scaleX(1f)?.scaleY(1f)?.setDuration(120L)?.start()
        }?.start()
    }

    private fun collapseIsland() {
        if (!expanded) return
        expanded = false
        actionsRow?.visibility = View.GONE
        replyView?.visibility = View.GONE
        animateBearSize(26)
    }

    private fun makeActionChip(label: String, primary: Boolean = false, onClick: () -> Unit): TextView {
        return TextView(this).apply {
            text = label
            textSize = 12f
            setTextColor(if (primary) Color.parseColor("#0A0A0A") else Color.WHITE)
            setPadding(dp(10), dp(6), dp(10), dp(6))
            background = GradientDrawable().apply {
                setColor(if (primary) Color.parseColor("#E8D59E") else Color.parseColor("#1E2221"))
                cornerRadius = dp(14).toFloat()
            }
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply {
                marginEnd = dp(5)
            }
            setOnClickListener { onClick() }
        }
    }

    private fun launchAssist(action: String?) {
        val intent = Intent(this, EnoAssistActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (action != null) putExtra("eno_assist_action", action)
        }
        startActivity(intent)
    }

    private fun launchPlanner() {
        val intent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            putExtra("eno_open_tab", "planner")
        }
        startActivity(intent)
    }

    private fun launchMainApp() {
        val intent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        startActivity(intent)
    }

    private fun registerLightweightMotion() {
        val accel = sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
        val thread = HandlerThread("eno_overlay_sensor").apply { start() }
        sensorThread = thread
        sensorManager.registerListener(
            this,
            accel,
            SensorManager.SENSOR_DELAY_NORMAL,
            Handler(thread.looper),
        )
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (event.sensor.type != Sensor.TYPE_ACCELEROMETER) return
        val x = event.values[0]
        val y = event.values[1]
        val z = event.values[2]
        val mag = sqrt(x * x + y * y + z * z)
        val delta = abs(mag - 9.81f)
        val now = System.currentTimeMillis()

        bearView?.setMotionTilt((-x * 2.4f).coerceIn(-18f, 18f))

        if (delta > 11.5f && now - lastShakeMs > 2500L) {
            lastShakeMs = now
            bearView?.post {
                bearView?.setPose("thinking", EnoLivingBearView.Accent.CURIOUS)
                bubbleView?.text = "Whoa! Steady!"
                bubbleView?.visibility = View.VISIBLE
                bearView?.postDelayed({
                    bearView?.setPose("waving", EnoLivingBearView.Accent.NONE)
                    bubbleView?.visibility = View.GONE
                }, 2200L)
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    private fun applyPoseFromApp(pose: String, bubble: String) {
        bearView?.post {
            bearView?.setPose(pose)
            statusView?.text = when (pose) {
                "listening" -> "Listening"
                "thinking" -> "Thinking"
                "celebrating" -> "Done ✓"
                else -> "eno."
            }
            if (bubble.isNotEmpty()) {
                bubbleView?.text = bubble
                bubbleView?.visibility = View.VISIBLE
                bubbleView?.postDelayed({ bubbleView?.visibility = View.GONE }, 3000L)
            }
        }
    }

    override fun onDestroy() {
        Log.d(TAG, "onDestroy: removing single overlay window and stopping sensors")
        bearSizeAnimator?.cancel()
        bearSizeAnimator = null
        activeInstance = null
        overlayAttached.set(false)
        try {
            sensorManager.unregisterListener(this)
        } catch (_: Throwable) {}
        try {
            sensorThread?.quitSafely()
        } catch (_: Throwable) {}
        sensorThread = null
        rootView?.let {
            try {
                windowManager.removeView(it)
            } catch (_: Throwable) {}
        }
        rootView = null
        super.onDestroy()
    }
}
