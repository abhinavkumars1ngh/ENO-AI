package local.eno.eno_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import java.util.concurrent.ConcurrentHashMap

/**
 * Native Android 16 (API 36) Live Updates / ColorOS 16 Live Alerts (Fluid Cloud)
 * capsule builder & state coordinator.
 *
 * Why earlier builds went blank on Power-button press:
 * 1. ColorOS 16 hides an app's Live Alert capsule whenever ANY Activity of that
 *    app (`EnoAssistActivity`) enters the foreground. Running voice -> LLM -> TTS
 *    headlessly inside [EnoLiveAlertVoiceService] keeps ZERO Activity in the
 *    foreground, so ColorOS keeps the punch-hole Live Alert capsule 100% visible!
 * 2. Android 16's `setShortCriticalText` takes `java.lang.String` (not CharSequence).
 *    With `compileSdk = 36`, we call `setShortCriticalText`, `setRequestPromotedOngoing`,
 *    and `Notification.ProgressStyle` directly!
 */
object EnoLiveAlertManager {
    private const val TAG = "ENO_LIVE_ALERT"
    const val CHANNEL_ID = "eno_live_alert_capsule"
    const val NOTIF_ID = 4920
    const val PREFS = "eno_live_alert_prefs"
    private const val KEY_MODE = "island_preferred_mode"
    private const val KEY_VISIBLE = "live_alert_visible"
    const val MODE_NATIVE_LIVE = "native_live"
    const val MODE_CUSTOM_OVERLAY = "custom_overlay"
    const val ACTION_DISMISS = "local.eno.eno_mobile.DISMISS_LIVE_ALERT"
    const val KEY_TEXT_REPLY = "eno_live_reply_text"

    private val mainHandler = Handler(Looper.getMainLooper())
    private val rawBearCache = ConcurrentHashMap<String, Bitmap>()
    private var animRunnable: Runnable? = null
    private var animFrameIdx = 0

    @Volatile private var lastTitle: String = "eno."
    @Volatile private var lastBody: String = "Ready when you are."
    @Volatile private var lastChipText: String = "eno."
    @Volatile private var lastPose: String = "happy"
    @Volatile private var lastPhase: String = "idle" // idle | listening | thinking | speaking
    @Volatile private var lastTiltDeg: Float = 0f
    @Volatile private var lastShiftX: Float = 0f
    @Volatile private var lastShiftY: Float = 0f
    @Volatile private var lastSquashY: Float = 1f
    @Volatile private var lastMotionBurst: String = "" // "" | "shake" | "pet"

    fun isSupported(): Boolean = Build.VERSION.SDK_INT >= 36

    fun getPreferredMode(context: Context): String {
        val defaultMode = if (isSupported()) MODE_NATIVE_LIVE else MODE_CUSTOM_OVERLAY
        return context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_MODE, defaultMode) ?: defaultMode
    }

    fun isNativeModePreferred(context: Context): Boolean =
        isSupported() && getPreferredMode(context) == MODE_NATIVE_LIVE

    fun setPreferredMode(context: Context, mode: String) {
        val clean = if (mode == MODE_NATIVE_LIVE && isSupported()) {
            MODE_NATIVE_LIVE
        } else {
            MODE_CUSTOM_OVERLAY
        }
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_MODE, clean)
            .apply()
    }

    fun isVisible(context: Context): Boolean {
        return context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getBoolean(KEY_VISIBLE, false)
    }

    fun setVisibleFlag(context: Context, visible: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_VISIBLE, visible)
            .apply()
    }

    fun saveAssistantConfig(
        context: Context,
        engineMode: String,
        cloudProvider: String,
        cloudKey: String,
        cloudModel: String,
        persona: String,
        responseMode: String,
    ) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString("cfg_engine_mode", engineMode)
            .putString("cfg_cloud_provider", cloudProvider)
            .putString("cfg_cloud_key", cloudKey)
            .putString("cfg_cloud_model", cloudModel)
            .putString("cfg_persona", persona)
            .putString("cfg_response_mode", responseMode)
            .apply()
    }

    fun canPostPromoted(context: Context): Boolean {
        if (!isSupported()) return false
        return try {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return false
            nm.canPostPromotedNotifications()
        } catch (t: Throwable) {
            Log.w(TAG, "canPostPromotedNotifications error: ${t.message}")
            false
        }
    }

    fun openPromotionSettings(context: Context) {
        try {
            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_PROMOTION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
        } catch (_: Throwable) {
            try {
                val fallback = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(fallback)
            } catch (_: Throwable) {
                val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:${context.packageName}")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(details)
            }
        }
    }

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            val ch = NotificationChannel(
                CHANNEL_ID,
                "ENO Live Alert",
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = "Shows ENO inside your phone's native Live Alerts / Dynamic Island capsule"
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            nm.createNotificationChannel(ch)
        }
    }

    private fun loadRawBear(context: Context, pose: String): Bitmap? {
        val safePose = when (pose) {
            "listening", "thinking", "waving", "happy", "celebrating",
            "neutral", "hearts", "exercising", "idle", "sleepy" -> pose
            else -> "happy"
        }
        rawBearCache[safePose]?.let { if (!it.isRecycled) return it }
        return try {
            context.assets.open("flutter_assets/assets/bear/$safePose.png").use { stream ->
                val raw = BitmapFactory.decodeStream(stream) ?: return null
                rawBearCache[safePose] = raw
                raw
            }
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Gyro- and accelerometer-reactive obsidian rounded-square ENO pixel bear tile.
     * Physically tilts, shifts toward gravity, squashes/stretches, and reacts with
     * expressive particles (? / ♪ / ✦ / ♥ / !) to phone motion and touch!
     */
    private fun renderBearTile(
        context: Context,
        pose: String,
        phase: String = "idle",
        tiltDeg: Float = lastTiltDeg,
        shiftX: Float = lastShiftX,
        shiftY: Float = lastShiftY,
        squashY: Float = lastSquashY,
        motionBurst: String = lastMotionBurst,
    ): Bitmap? {
        val effectivePose = when (motionBurst) {
            "shake" -> "exercising"
            "pet" -> "hearts"
            else -> pose
        }
        val raw = loadRawBear(context, effectivePose) ?: return null
        val size = 192
        val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        val rect = RectF(4f, 4f, size - 4f, size - 4f)
        val radius = 44f

        // Deep obsidian card surface matching ENO's signature dark island
        val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.parseColor("#0E0D0B")
            style = Paint.Style.FILL
        }
        canvas.drawRoundRect(rect, radius, radius, bgPaint)

        // Subtle warm rim reflecting live state or motion burst
        val rimColor = when {
            motionBurst == "pet" -> Color.parseColor("#F08A9D")
            motionBurst == "shake" -> Color.parseColor("#E5B84E")
            phase == "listening" -> Color.parseColor("#5FA582")
            phase == "thinking" -> Color.parseColor("#8DA2E8")
            else -> Color.parseColor("#3D3526")
        }
        val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = rimColor
            style = Paint.Style.STROKE
            strokeWidth = 4f
        }
        canvas.drawRoundRect(rect, radius, radius, ringPaint)

        // Clip inside rounded bubble so tilting/sliding bear stays neatly framed
        canvas.save()
        val clipPath = android.graphics.Path().apply {
            addRoundRect(RectF(8f, 8f, size - 8f, size - 8f), radius - 4f, radius - 4f, android.graphics.Path.Direction.CW)
        }
        canvas.clipPath(clipPath)

        // Apply live gyro/gravity physics transform (lean + slide + squash-and-stretch)
        val cx = size / 2f + shiftX.coerceIn(-22f, 22f)
        val cy = size / 2f + 6f + shiftY.coerceIn(-18f, 18f)
        val sy = squashY.coerceIn(0.84f, 1.16f)
        val sx = (2f - sy).coerceIn(0.86f, 1.14f)
        canvas.translate(cx, cy)
        canvas.rotate(tiltDeg.coerceIn(-28f, 28f))
        canvas.scale(sx, sy)

        val bearHalf = 66
        val pixelPaint = Paint().apply {
            isFilterBitmap = false
            isDither = false
        }
        canvas.drawBitmap(
            raw,
            Rect(0, 0, raw.width, raw.height),
            Rect(-bearHalf, -bearHalf, bearHalf, bearHalf),
            pixelPaint,
        )
        canvas.restore()

        // Floating personality particle in top-left corner
        val particle = when {
            motionBurst == "pet" -> "♥"
            motionBurst == "shake" -> "!"
            phase == "thinking" || effectivePose == "thinking" -> "?"
            phase == "listening" || effectivePose == "listening" -> "♪"
            effectivePose == "waving" || effectivePose == "celebrating" -> "✦"
            else -> "·"
        }
        val particlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = when {
                motionBurst == "pet" -> Color.parseColor("#F08A9D")
                phase == "listening" -> Color.parseColor("#7ED4A8")
                else -> Color.parseColor("#E5B84E")
            }
            textSize = 36f
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
        canvas.drawText(particle, 20f, 44f, particlePaint)
        return out
    }

    fun updateMotionPhysics(
        context: Context,
        tiltDeg: Float,
        shiftX: Float,
        shiftY: Float,
        squashY: Float = 1f,
        motionBurst: String = "",
    ) {
        lastTiltDeg = tiltDeg
        lastShiftX = shiftX
        lastShiftY = shiftY
        lastSquashY = squashY
        lastMotionBurst = motionBurst
        val appCtx = context.applicationContext
        if (!isVisible(appCtx) || !isNativeModePreferred(appCtx)) return
        val notif = buildNotification(appCtx)
        try {
            appCtx.getSystemService(NotificationManager::class.java)?.notify(NOTIF_ID, notif)
        } catch (_: Throwable) {}
    }

    private fun buildStatusSubText(context: Context): String {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val engine = prefs.getString("cfg_engine_mode", "cloud") ?: "cloud"
        val persona = prefs.getString("cfg_persona", "Lewis") ?: "Lewis"
        val engineLabel = if (engine.equals("inPhone", ignoreCase = true)) {
            "InPhone · Offline"
        } else {
            "Cloud · Live"
        }
        return "$engineLabel · $persona · British"
    }


    /**
     * Builds the official Android 16 / ColorOS 16 Promoted Live Update Notification.
     * - Uses `Notification.ProgressStyle` with a moving ENO bear tracker icon during
     *   active `listening` and `thinking` phases so the capsule feels lively & interactive!
     * - Uses `Notification.BigTextStyle` during `speaking` and `idle` so full answers
     *   are readable cleanly inside the expanded ColorOS capsule.
     * - Routes `Talk` / `Ask Again` / `Stop` directly to [EnoLiveAlertVoiceService]
     *   (zero foreground Activity -> ColorOS NEVER hides the punch-hole capsule!).
     */
    fun buildNotification(
        context: Context,
        title: String = lastTitle,
        body: String = lastBody,
        chipText: String = lastChipText,
        pose: String = lastPose,
        phase: String = lastPhase,
        @Suppress("UNUSED_PARAMETER") progress: Int = -1,
    ): Notification {
        val appCtx = context.applicationContext
        ensureChannel(appCtx)

        lastTitle = title
        lastBody = body
        lastChipText = chipText.take(10)
        lastPose = pose
        lastPhase = phase

        val listenIntent = Intent(appCtx, EnoLiveAlertVoiceService::class.java).apply {
            action = EnoLiveAlertVoiceService.ACTION_START_LISTEN
        }
        val listenPending = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            PendingIntent.getForegroundService(
                appCtx,
                4921,
                listenIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        } else {
            PendingIntent.getService(
                appCtx,
                4921,
                listenIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        val stopTurnIntent = Intent(appCtx, EnoLiveAlertVoiceService::class.java).apply {
            action = EnoLiveAlertVoiceService.ACTION_STOP_TURN
        }
        val stopTurnPending = PendingIntent.getService(
            appCtx,
            4924,
            stopTurnIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val typeIntent = Intent(appCtx, EnoLiveTypeActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val typePending = PendingIntent.getActivity(
            appCtx,
            4925,
            typeIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val bearPlayIntent = Intent(appCtx, EnoLiveBearPlayActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val bearPlayPending = PendingIntent.getActivity(
            appCtx,
            4927,
            bearPlayIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val dismissIntent = Intent(appCtx, EnoLiveAlertReceiver::class.java).apply {
            action = ACTION_DISMISS
        }
        val dismissPending = PendingIntent.getBroadcast(
            appCtx,
            4923,
            dismissIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(appCtx, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(appCtx)
        }

        val accentColor = when (phase) {
            "listening" -> Color.parseColor("#5FA582")
            "thinking" -> Color.parseColor("#8DA2E8")
            else -> Color.parseColor("#E5B84E")
        }

        val subText = buildStatusSubText(appCtx)

        builder
            .setSmallIcon(R.drawable.ic_eno_stat)
            .setContentTitle(title)
            .setContentText(body)
            .setSubText(subText)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setColor(accentColor)
            .setWhen(System.currentTimeMillis())
            .setShowWhen(false)
            .setContentIntent(bearPlayPending)
            .setStyle(Notification.BigTextStyle().bigText(body))

        renderBearTile(appCtx, pose, phase)?.let { builder.setLargeIcon(it) }

        builder.addExtras(Bundle().apply {
            putBoolean("android.requestPromotedOngoing", true)
            putBoolean("oplus_smallicon_use_app_icon", false)
        })
        if (Build.VERSION.SDK_INT >= 36) {
            builder.setShortCriticalText(lastChipText)
        }

        // Clean 3-button controls with reliable native Type pill on ColorOS 16
        when (phase) {
            "listening" -> {
                builder.addAction(Notification.Action.Builder(null, "Done", stopTurnPending).build())
                builder.addAction(Notification.Action.Builder(null, "Type", typePending).build())
                builder.addAction(Notification.Action.Builder(null, "Hide", dismissPending).build())
            }
            "thinking", "speaking" -> {
                builder.addAction(Notification.Action.Builder(null, "Ask again", listenPending).build())
                builder.addAction(Notification.Action.Builder(null, "Type", typePending).build())
                builder.addAction(Notification.Action.Builder(null, "Stop", stopTurnPending).build())
            }
            else -> {
                builder.addAction(Notification.Action.Builder(null, "Talk", listenPending).build())
                builder.addAction(Notification.Action.Builder(null, "Type", typePending).build())
                builder.addAction(Notification.Action.Builder(null, "Hide", dismissPending).build())
            }
        }

        return builder.build()
    }

    private fun stopBearAnimation() {
        animRunnable?.let { mainHandler.removeCallbacks(it) }
        animRunnable = null
    }

    fun startBearAnimation(context: Context, frames: List<String>) {
        stopBearAnimation()
        if (frames.size < 2) return
        val appCtx = context.applicationContext
        val task = object : Runnable {
            override fun run() {
                if (!isVisible(appCtx) || !isNativeModePreferred(appCtx)) {
                    stopBearAnimation()
                    return
                }
                animFrameIdx = (animFrameIdx + 1) % frames.size
                val nm = appCtx.getSystemService(NotificationManager::class.java)
                val notif = buildNotification(appCtx, pose = frames[animFrameIdx])
                try { nm?.notify(NOTIF_ID, notif) } catch (_: Throwable) {}
                mainHandler.postDelayed(this, 650L)
            }
        }
        animRunnable = task
        mainHandler.postDelayed(task, 650L)
    }

    fun startOrUpdate(
        context: Context,
        status: String? = null,
        body: String? = null,
        chipText: String? = null,
        pose: String? = null,
        phase: String = "idle",
        progress: Int = -1,
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        setPreferredMode(appCtx, MODE_NATIVE_LIVE)
        setVisibleFlag(appCtx, true)

        // Pin via ForegroundService so ColorOS 16 keeps the capsule permanently alive!
        EnoLiveAlertVoiceService.pinCapsule(appCtx)

        val notif = buildNotification(
            context = appCtx,
            title = status ?: lastTitle,
            body = body ?: lastBody,
            chipText = chipText ?: lastChipText,
            pose = pose ?: lastPose,
            phase = phase,
            progress = progress,
        )
        val promotable = if (Build.VERSION.SDK_INT >= 36) {
            notif.hasPromotableCharacteristics()
        } else false

        try {
            appCtx.getSystemService(NotificationManager::class.java)?.notify(NOTIF_ID, notif)
        } catch (t: Throwable) {
            return mapOf("ok" to false, "message" to "Could not post Live Alert: ${t.message}")
        }

        val frames = when (phase) {
            "listening" -> listOf("listening", "waving")
            "thinking" -> listOf("thinking", "neutral")
            "speaking" -> listOf("happy", "celebrating")
            else -> listOf("happy", "waving")
        }
        startBearAnimation(appCtx, frames)

        Log.i(TAG, "Posted Live Alert (phase=$phase, chip=$lastChipText, promotable=$promotable)")
        return getStatus(appCtx) + mapOf("ok" to true, "promotable" to promotable)
    }

    fun syncIfNativeMode(context: Context, status: String, reply: String) {
        if (!isNativeModePreferred(context)) return
        val cleanStatus = status.trim().ifBlank { "eno." }
        val (phase, chip, pose) = when {
            cleanStatus.contains("listen", true) -> Triple("listening", "Listening", "listening")
            cleanStatus.contains("think", true) -> Triple("thinking", "Thinking", "thinking")
            cleanStatus.contains("speak", true) -> Triple("speaking", "Speaking", "happy")
            else -> Triple("idle", "eno.", "happy")
        }
        val title = if (phase == "idle") "eno." else "eno.  ·  $chip"
        startOrUpdate(
            context = context,
            status = title,
            body = reply.trim().ifBlank { "Ready when you are." },
            chipText = chip,
            pose = pose,
            phase = phase,
            progress = if (phase == "listening") 45 else -1,
        )
    }

    fun dismissCapsuleOnly(context: Context) {
        stopBearAnimation()
        val appCtx = context.applicationContext
        setVisibleFlag(appCtx, false)
        EnoLiveAlertVoiceService.stopServiceCleanly(appCtx)
        try {
            appCtx.getSystemService(NotificationManager::class.java)?.cancel(NOTIF_ID)
        } catch (_: Throwable) {}
    }

    fun getCurrentBody(): String = lastBody
    fun getCurrentSubText(context: Context): String = buildStatusSubText(context)

    fun getStatus(context: Context): Map<String, Any?> {
        return mapOf(
            "supported" to isSupported(),
            "mode" to getPreferredMode(context),
            "active" to isVisible(context),
            "canPostPromoted" to canPostPromoted(context),
            "sdkInt" to Build.VERSION.SDK_INT,
        )
    }
}

class EnoLiveAlertReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == EnoLiveAlertManager.ACTION_DISMISS) {
            EnoLiveAlertManager.dismissCapsuleOnly(context)
        }
    }
}
