package local.eno.eno_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.IBinder
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.sqrt

/**
 * User-enabled native Android floating companion bear (TYPE_APPLICATION_OVERLAY).
 *
 * - Draggable across the screen and snaps cleanly to the nearest left/right edge.
 * - Keeps overlay bounds limited strictly to the visible bear/action pill so it
 *   never blocks interaction with underlying apps.
 * - Reacts visually to local shake/tilt while visible; stops sensors immediately
 *   when hidden or destroyed.
 * - Never starts background microphone or camera capture; Talk/Photo launch
 *   the foreground [EnoAssistActivity] when tapped by the user.
 */
class EnoFloatingOverlayService : Service(), SensorEventListener {

    companion object {
        private const val CHANNEL_ID = "eno_floating_companion"
        private const val NOTIF_ID = 4912
        private const val ACTION_STOP = "local.eno.eno_mobile.STOP_FLOATING_OVERLAY"

        @Volatile
        private var activeInstance: EnoFloatingOverlayService? = null

        fun updateSharedPose(pose: String, bubble: String) {
            activeInstance?.applyPoseFromApp(pose, bubble)
        }
    }

    private lateinit var windowManager: WindowManager
    private lateinit var sensorManager: SensorManager
    private var rootView: LinearLayout? = null
    private var bearView: EnoLivingBearView? = null
    private var actionsRow: LinearLayout? = null
    private var bubbleView: TextView? = null
    private var params: WindowManager.LayoutParams? = null
    private var expanded = false
    private var lastShakeMs = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP || !Settings.canDrawOverlays(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        startForeground(NOTIF_ID, buildNotification())
        if (rootView == null) {
            attachOverlayView()
            registerLightweightMotion()
        }
        return START_STICKY
    }

    private fun buildNotification(): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = NotificationChannel(
                CHANNEL_ID,
                "ENO Floating Companion",
                NotificationManager.IMPORTANCE_LOW,
            )
            ch.description = "Shows the user-enabled floating ENO bear"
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
            .setContentTitle("ENO floating bear is active")
            .setContentText("Tap to hide anytime.")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(stopPending)
            .setOngoing(true)
            .build()
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun attachOverlayView() {
        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(10), dp(7), dp(10), dp(7))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F50A0A0A"))
                cornerRadius = dp(26).toFloat()
                setStroke(dp(1), Color.parseColor("#33FFFFFF"))
            }
            elevation = dp(8).toFloat()
        }

        val bubble = TextView(this).apply {
            textSize = 11.5f
            setTextColor(Color.parseColor("#E8D59E"))
            visibility = View.GONE
            setPadding(dp(6), dp(2), dp(6), dp(4))
        }
        bubbleView = bubble
        container.addView(bubble)

        val mainRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val bear = EnoLivingBearView(this).apply {
            setPose("waving", EnoLivingBearView.Accent.WAKING)
            layoutParams = LinearLayout.LayoutParams(dp(44), dp(44))
            contentDescription = "ENO living bear companion"
        }
        bearView = bear
        mainRow.addView(bear)

        val actions = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = View.GONE
            setPadding(dp(6), 0, 0, 0)
        }
        actions.addView(makeActionChip("Talk") {
            launchAssist(null)
            collapseActions()
        })
        actions.addView(makeActionChip("Photo") {
            launchAssist("photo")
            collapseActions()
        })
        actions.addView(makeActionChip("Plan") {
            launchPlanner()
            collapseActions()
        })
        actions.addView(makeActionChip("Hide") {
            stopSelf()
        })
        actionsRow = actions
        mainRow.addView(actions)
        container.addView(mainRow)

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
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = dp(16)
            y = dp(180)
        }
        params = lp

        var initX = 0
        var initY = 0
        var touchX = 0f
        var touchY = 0f
        var moved = false

        bear.setOnTouchListener { _, event ->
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
                    if (abs(dx) > dp(6) || abs(dy) > dp(6)) moved = true
                    lp.x = initX + dx
                    lp.y = initY + dy
                    try {
                        windowManager.updateViewLayout(container, lp)
                    } catch (_: Throwable) {}
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!moved) {
                        val nx = (event.x / bear.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                        val ny = (event.y / bear.height.coerceAtLeast(1)).coerceIn(0f, 1f)
                        bear.triggerPetReaction(nx, ny)
                        toggleActions()
                    } else {
                        // Snap cleanly to the nearest left/right screen edge.
                        val screenW = resources.displayMetrics.widthPixels
                        lp.x = if (lp.x + container.width / 2 < screenW / 2) {
                            dp(10)
                        } else {
                            (screenW - container.width - dp(10)).coerceAtLeast(dp(10))
                        }
                        try {
                            windowManager.updateViewLayout(container, lp)
                        } catch (_: Throwable) {}
                    }
                    true
                }
                else -> false
            }
        }

        rootView = container
        try {
            windowManager.addView(container, lp)
        } catch (_: Throwable) {
            stopSelf()
        }
    }

    private fun makeActionChip(label: String, onClick: () -> Unit): TextView {
        return TextView(this).apply {
            text = label
            textSize = 12f
            setTextColor(Color.parseColor("#FAF6ED"))
            setPadding(dp(10), dp(6), dp(10), dp(6))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#24483C"))
                cornerRadius = dp(14).toFloat()
            }
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply {
                marginEnd = dp(4)
            }
            setOnClickListener { onClick() }
        }
    }

    private fun toggleActions() {
        expanded = !expanded
        actionsRow?.visibility = if (expanded) View.VISIBLE else View.GONE
    }

    private fun collapseActions() {
        expanded = false
        actionsRow?.visibility = View.GONE
    }

    private fun launchAssist(action: String?) {
        val intent = Intent(this, EnoAssistActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (action != null) putExtra("eno_action", action)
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

    private fun registerLightweightMotion() {
        val accel = sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
        sensorManager.registerListener(this, accel, SensorManager.SENSOR_DELAY_UI)
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (event.sensor.type != Sensor.TYPE_ACCELEROMETER) return
        val x = event.values[0]
        val y = event.values[1]
        val z = event.values[2]
        val mag = sqrt(x * x + y * y + z * z)
        val delta = abs(mag - 9.81f)
        val now = System.currentTimeMillis()

        // Gentle tilt visual lean on the living bear
        bearView?.setMotionTilt((-x * 2.4f).coerceIn(-18f, 18f))

        // Deliberate shake reaction with cooldown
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
            if (bubble.isNotEmpty()) {
                bubbleView?.text = bubble
                bubbleView?.visibility = View.VISIBLE
                bubbleView?.postDelayed({ bubbleView?.visibility = View.GONE }, 3000L)
            }
        }
    }

    override fun onDestroy() {
        activeInstance = null
        try {
            sensorManager.unregisterListener(this)
        } catch (_: Throwable) {}
        rootView?.let {
            try {
                windowManager.removeView(it)
            } catch (_: Throwable) {}
        }
        rootView = null
        super.onDestroy()
    }
}
