package local.eno.eno_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.Log

/**
 * Native Android 16 (API 36) Live Updates / ColorOS 16 Live Alerts (Fluid Cloud)
 * capsule manager.
 *
 * Uses Android's official Promoted Ongoing Notification API
 * (`POST_PROMOTED_NOTIFICATIONS`, `setRequestPromotedOngoing(true)`,
 * `setShortCriticalText(...)`) with a standard promotable style (no RemoteViews)
 * so ColorOS 16 & Android 16 render ENO natively inside the system Dynamic Island
 * around the punch-hole camera without blocking the notification shade!
 */
object EnoLiveAlertManager {
    private const val TAG = "ENO_LIVE_ALERT"
    private const val CHANNEL_ID = "eno_live_alert_capsule"
    private const val NOTIF_ID = 4920
    private const val PREFS = "eno_live_alert_prefs"
    private const val KEY_ACTIVE = "live_alert_active"
    const val ACTION_DISMISS = "local.eno.eno_mobile.DISMISS_LIVE_ALERT"

    @Volatile
    private var lastTitle: String = "ENO · Ready"

    @Volatile
    private var lastBody: String = "Tap Talk or this capsule anytime to speak with ENO."

    @Volatile
    private var lastChipText: String = "ENO"

    fun isSupported(): Boolean = Build.VERSION.SDK_INT >= 36

    fun isActive(context: Context): Boolean {
        return context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getBoolean(KEY_ACTIVE, false)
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
            // Fallback to app notification settings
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

    fun startOrUpdate(
        context: Context,
        status: String? = null,
        body: String? = null,
        chipText: String? = null,
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        if (!status.isNullOrBlank()) lastTitle = status
        if (!body.isNullOrBlank()) lastBody = body
        if (!chipText.isNullOrBlank()) lastChipText = chipText.take(10)

        appCtx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_ACTIVE, true)
            .apply()

        val nm = appCtx.getSystemService(NotificationManager::class.java)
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

        val talkIntent = Intent(appCtx, EnoAssistActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val talkPending = PendingIntent.getActivity(
            appCtx,
            4921,
            talkIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val photoIntent = Intent(appCtx, EnoAssistActivity::class.java).apply {
            putExtra("eno_action", "photo")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val photoPending = PendingIntent.getActivity(
            appCtx,
            4922,
            photoIntent,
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
            .setColor(Color.parseColor("#24483C"))
            .setWhen(System.currentTimeMillis())
            .setShowWhen(false)
            .setContentIntent(talkPending)
            .addExtras(extras)
            .addAction(
                Notification.Action.Builder(null, "Talk", talkPending).build(),
            )
            .addAction(
                Notification.Action.Builder(null, "Photo", photoPending).build(),
            )
            .addAction(
                Notification.Action.Builder(null, "Hide", dismissPending).build(),
            )

        // Attach crisp ENO bear large icon if available
        try {
            appCtx.assets.open("flutter_assets/assets/bear/happy.png").use { stream ->
                BitmapFactory.decodeStream(stream)?.let { bmp ->
                    builder.setLargeIcon(bmp)
                }
            }
        } catch (_: Throwable) {}

        // Apply official Android 16 (API 36) Live Update / Promoted Ongoing builder methods
        if (Build.VERSION.SDK_INT >= 36) {
            runCatching {
                builder.javaClass
                    .getMethod("setRequestPromotedOngoing", Boolean::class.javaPrimitiveType)
                    .invoke(builder, true)
            }.onFailure { Log.w(TAG, "setRequestPromotedOngoing failed: ${it.message}") }

            runCatching {
                builder.javaClass
                    .getMethod("setShortCriticalText", CharSequence::class.java)
                    .invoke(builder, lastChipText)
            }.onFailure { Log.w(TAG, "setShortCriticalText failed: ${it.message}") }
        }

        val notif = builder.build()
        var promotable = false
        if (Build.VERSION.SDK_INT >= 36) {
            promotable = runCatching {
                (notif.javaClass.getMethod("hasPromotableCharacteristics").invoke(notif) as? Boolean) == true
            }.getOrDefault(false)
        }
        Log.i(TAG, "Posting ENO Live Alert (api=${Build.VERSION.SDK_INT}, canPostPromoted=${canPostPromoted(appCtx)}, promotable=$promotable, chip=$lastChipText)")

        try {
            nm.notify(NOTIF_ID, notif)
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to post Live Alert notification", t)
            return mapOf("ok" to false, "message" to "Could not post Live Alert: ${t.message}")
        }

        return getStatus(appCtx) + mapOf(
            "ok" to true,
            "promotable" to promotable,
        )
    }

    fun syncIfActive(context: Context, status: String, reply: String) {
        if (!isActive(context)) return
        val cleanStatus = status.trim().ifBlank { "Ready" }
        val chip = when {
            cleanStatus.contains("listen", true) -> "Listening"
            cleanStatus.contains("think", true) -> "Thinking"
            cleanStatus.contains("speak", true) -> "Speaking"
            else -> "ENO"
        }
        startOrUpdate(
            context = context,
            status = "ENO · $cleanStatus",
            body = reply.trim().ifBlank { "Tap Talk or this capsule anytime to speak with ENO." },
            chipText = chip,
        )
    }

    fun stop(context: Context) {
        val appCtx = context.applicationContext
        appCtx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_ACTIVE, false)
            .apply()
        try {
            appCtx.getSystemService(NotificationManager::class.java)?.cancel(NOTIF_ID)
        } catch (_: Throwable) {}
    }

    fun getStatus(context: Context): Map<String, Any?> {
        return mapOf(
            "supported" to isSupported(),
            "active" to isActive(context),
            "canPostPromoted" to canPostPromoted(context),
            "sdkInt" to Build.VERSION.SDK_INT,
        )
    }
}

class EnoLiveAlertReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == EnoLiveAlertManager.ACTION_DISMISS) {
            EnoLiveAlertManager.stop(context)
        }
    }
}
