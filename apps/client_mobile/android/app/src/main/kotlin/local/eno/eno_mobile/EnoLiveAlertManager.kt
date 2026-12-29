package local.eno.eno_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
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
 * capsule manager styled to closely mirror ENO's dark Dynamic Island.
 *
 * Uses Android's official Promoted Ongoing Notification API
 * (`POST_PROMOTED_NOTIFICATIONS`, `setRequestPromotedOngoing(true)`,
 * `setShortCriticalText(...)`, dark `setColorized(true)` surface, and pose-animated
 * crisp pixel-art ENO bear medallions).
 *
 * Strictly separates:
 * - `KEY_MODE` ("native_live" vs "custom_overlay"): persisted user preference,
 *   NEVER flipped when the user taps Hide/Dismiss on a notification.
 * - `KEY_VISIBLE`: whether the Live Alert capsule is currently posted.
 */
object EnoLiveAlertManager {
    private const val TAG = "ENO_LIVE_ALERT"
    private const val CHANNEL_ID = "eno_live_alert_capsule"
    private const val NOTIF_ID = 4920
    private const val PREFS = "eno_live_alert_prefs"
    private const val KEY_MODE = "island_preferred_mode"
    private const val KEY_VISIBLE = "live_alert_visible"
    const val MODE_NATIVE_LIVE = "native_live"
    const val MODE_CUSTOM_OVERLAY = "custom_overlay"
    const val ACTION_DISMISS = "local.eno.eno_mobile.DISMISS_LIVE_ALERT"

    private val mainHandler = Handler(Looper.getMainLooper())
    private val medallionCache = ConcurrentHashMap<String, Bitmap>()
    private var animRunnable: Runnable? = null
    private var animFrameIdx = 0

    @Volatile
    private var lastTitle: String = "eno."

    @Volatile
    private var lastBody: String = "Ready when you are."

    @Volatile
    private var lastChipText: String = "eno."

    @Volatile
    private var lastPose: String = "happy"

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

    fun canPostPromoted(context: Context): Boolean {
        if (!isSupported()) return false
        return try {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return false
            val m = nm.javaClass.getMethod("canPostPromotedNotifications")
            (m.invoke(nm) as? Boolean) == true
        } catch (t: Throwable) {
            Log.w(TAG, "canPostPromotedNotifications reflection failed: ${t.message}")
            false
        }
    }

    fun openPromotionSettings(context: Context) {
        try {
            val intent = Intent("android.settings.APP_NOTIFICATION_PROMOTION_SETTINGS").apply {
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

    /**
     * Renders crisp nearest-neighbor ENO pixel bear on a dark obsidian circular
     * medallion with a warm gold accent ring — matching ENO's black Dynamic Island.
     */
    private fun getBearMedallion(context: Context, pose: String): Bitmap? {
        val safePose = when (pose) {
            "listening", "thinking", "waving", "happy", "celebrating", "neutral" -> pose
            else -> "happy"
        }
        medallionCache[safePose]?.let { if (!it.isRecycled) return it }
        return try {
            context.assets.open("flutter_assets/assets/bear/$safePose.png").use { stream ->
                val raw = BitmapFactory.decodeStream(stream) ?: return null
                val size = 128
                val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(out)
                val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    color = Color.parseColor("#111214")
                    style = Paint.Style.FILL
                }
                canvas.drawCircle(size / 2f, size / 2f, size / 2f, bgPaint)
                val ringColor = when (safePose) {
                    "listening" -> Color.parseColor("#5FA582")
                    "thinking" -> Color.parseColor("#8DA2E8")
                    else -> Color.parseColor("#E5B84E")
                }
                val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    color = ringColor
                    style = Paint.Style.STROKE
                    strokeWidth = 5f
                }
                canvas.drawCircle(size / 2f, size / 2f, size / 2f - 2.5f, ringPaint)
                val pad = 16
                val pixelPaint = Paint().apply {
                    isFilterBitmap = false
                    isDither = false
                }
                canvas.drawBitmap(
                    raw,
                    Rect(0, 0, raw.width, raw.height),
                    Rect(pad, pad, size - pad, size - pad),
                    pixelPaint,
                )
                raw.recycle()
                medallionCache[safePose] = out
                out
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun stopBearAnimation() {
        animRunnable?.let { mainHandler.removeCallbacks(it) }
        animRunnable = null
    }

    private fun startBearAnimationIfActive(context: Context, frames: List<String>) {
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
                postNotificationInternal(appCtx, pose = frames[animFrameIdx])
                mainHandler.postDelayed(this, 850L)
            }
        }
        animRunnable = task
        mainHandler.postDelayed(task, 850L)
    }

    fun startOrUpdate(
        context: Context,
        status: String? = null,
        body: String? = null,
        chipText: String? = null,
        pose: String? = null,
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        if (!status.isNullOrBlank()) lastTitle = status
        if (!body.isNullOrBlank()) lastBody = body
        if (!chipText.isNullOrBlank()) lastChipText = chipText.take(10)
        if (!pose.isNullOrBlank()) lastPose = pose

        appCtx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_MODE, MODE_NATIVE_LIVE)
            .putBoolean(KEY_VISIBLE, true)
            .apply()

        val result = postNotificationInternal(appCtx, pose = lastPose)

        // Gently animate bear frames inside the capsule during active states!
        val frames = when {
            lastChipText.contains("listen", true) -> listOf("listening", "waving")
            lastChipText.contains("think", true) -> listOf("thinking", "neutral")
            lastChipText.contains("speak", true) -> listOf("happy", "celebrating")
            else -> emptyList()
        }
        if (frames.isNotEmpty()) {
            startBearAnimationIfActive(appCtx, frames)
        } else {
            stopBearAnimation()
        }

        return result
    }

    private fun postNotificationInternal(context: Context, pose: String): Map<String, Any?> {
        val nm = context.getSystemService(NotificationManager::class.java)
            ?: return mapOf("ok" to false, "message" to "NotificationManager unavailable.")

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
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

        val talkIntent = Intent(context, EnoAssistActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val talkPending = PendingIntent.getActivity(
            context,
            4921,
            talkIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val photoIntent = Intent(context, EnoAssistActivity::class.java).apply {
            putExtra("eno_action", "photo")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val photoPending = PendingIntent.getActivity(
            context,
            4922,
            photoIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val dismissIntent = Intent(context, EnoLiveAlertReceiver::class.java).apply {
            action = ACTION_DISMISS
        }
        val dismissPending = PendingIntent.getBroadcast(
            context,
            4923,
            dismissIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }

        val extras = Bundle().apply {
            putBoolean("android.requestPromotedOngoing", true)
        }

        builder
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(lastTitle)
            .setContentText(lastBody)
            .setStyle(Notification.BigTextStyle().bigText(lastBody))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            // Note: Android 16 hasPromotableCharacteristics() rejects setColorized(true)
            // on non-foreground-service notifications and demotes them out of the Live Alert
            // capsule — keep warm ENO gold accent without setColorized(true)!
            .setColor(Color.parseColor("#E5B84E"))
            .setWhen(System.currentTimeMillis())
            .setShowWhen(false)
            .setContentIntent(talkPending)
            .addExtras(extras)
            .addAction(Notification.Action.Builder(null, "Talk", talkPending).build())
            .addAction(Notification.Action.Builder(null, "Camera", photoPending).build())
            .addAction(Notification.Action.Builder(null, "Hide", dismissPending).build())

        getBearMedallion(context, pose)?.let { builder.setLargeIcon(it) }

        if (Build.VERSION.SDK_INT >= 36) {
            runCatching {
                builder.javaClass
                    .getMethod("setRequestPromotedOngoing", Boolean::class.javaPrimitiveType)
                    .invoke(builder, true)
            }
            runCatching {
                builder.javaClass
                    .getMethod("setShortCriticalText", CharSequence::class.java)
                    .invoke(builder, lastChipText)
            }
        }

        val notif = builder.build()
        var promotable = false
        if (Build.VERSION.SDK_INT >= 36) {
            promotable = runCatching {
                (notif.javaClass.getMethod("hasPromotableCharacteristics").invoke(notif) as? Boolean) == true
            }.getOrDefault(false)
        }

        try {
            nm.notify(NOTIF_ID, notif)
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to post Live Alert notification", t)
            return mapOf("ok" to false, "message" to "Could not post Live Alert: ${t.message}")
        }

        return getStatus(context) + mapOf(
            "ok" to true,
            "promotable" to promotable,
        )
    }

    fun syncIfNativeMode(context: Context, status: String, reply: String) {
        if (!isNativeModePreferred(context)) return
        val cleanStatus = status.trim().ifBlank { "eno." }
        val (chip, pose) = when {
            cleanStatus.contains("listen", true) -> "Listening" to "listening"
            cleanStatus.contains("think", true) -> "Thinking" to "thinking"
            cleanStatus.contains("speak", true) -> "Speaking" to "happy"
            else -> "eno." to "waving"
        }
        val title = if (cleanStatus.equals("eno.", true) || cleanStatus.equals("ready", true)) {
            "eno."
        } else {
            "eno.  ·  $cleanStatus"
        }
        val cleanReply = reply.trim().ifBlank { "Ready when you are." }
        startOrUpdate(
            context = context,
            status = title,
            body = cleanReply,
            chipText = chip,
            pose = pose,
        )
    }

    /**
     * Hides/dismisses the current Live Alert capsule WITHOUT changing the user's
     * preferred mode! Pressing Power button again will still launch Native Live Alert.
     */
    fun dismissCapsuleOnly(context: Context) {
        stopBearAnimation()
        val appCtx = context.applicationContext
        appCtx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_VISIBLE, false)
            .apply()
        try {
            appCtx.getSystemService(NotificationManager::class.java)?.cancel(NOTIF_ID)
        } catch (_: Throwable) {}
    }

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
