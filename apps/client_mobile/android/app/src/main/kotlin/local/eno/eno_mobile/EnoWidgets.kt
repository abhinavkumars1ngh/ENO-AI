package local.eno.eno_mobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.view.View
import android.widget.RemoteViews
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

object EnoWidgetUpdater {
    private const val WORK_NAME = "eno_widget_periodic_refresh"
    private val bgExecutor = Executors.newSingleThreadExecutor()
    @Volatile
    private var lastRefreshMs: Long = 0L

    fun schedulePeriodicRefresh(context: Context) {
        val appCtx = context.applicationContext
        bgExecutor.execute {
            try {
                val mins = EnoWidgetState.prefs(appCtx)
                    .getInt("update_interval_minutes", 30)
                    .coerceIn(15, 240)
                    .toLong()
                val req = PeriodicWorkRequestBuilder<EnoWidgetRefreshWorker>(mins, TimeUnit.MINUTES).build()
                WorkManager.getInstance(appCtx).enqueueUniquePeriodicWork(
                    WORK_NAME,
                    ExistingPeriodicWorkPolicy.UPDATE,
                    req,
                )
            } catch (_: Throwable) {}
        }
    }

    fun refreshAllWidgets(context: Context, force: Boolean = false) {
        val now = System.currentTimeMillis()
        if (!force && now - lastRefreshMs < 3000L) return
        lastRefreshMs = now
        val appCtx = context.applicationContext
        bgExecutor.execute {
            try {
                val mgr = AppWidgetManager.getInstance(appCtx)
                val miniIds = mgr.getAppWidgetIds(ComponentName(appCtx, EnoMiniWidgetProvider::class.java))
                if (miniIds.isNotEmpty()) EnoMiniWidgetProvider.updateWidgets(appCtx, mgr, miniIds)

                val compIds = mgr.getAppWidgetIds(ComponentName(appCtx, EnoCompanionWidgetProvider::class.java))
                if (compIds.isNotEmpty()) EnoCompanionWidgetProvider.updateWidgets(appCtx, mgr, compIds)

                val wellIds = mgr.getAppWidgetIds(ComponentName(appCtx, EnoWellbeingWidgetProvider::class.java))
                if (wellIds.isNotEmpty()) EnoWellbeingWidgetProvider.updateWidgets(appCtx, mgr, wellIds)
            } catch (_: Throwable) {}
        }
    }

    internal fun assistPendingIntent(context: Context, requestCode: Int, actionExtra: String): PendingIntent {
        val intent = Intent(context, EnoAssistActivity::class.java).apply {
            action = "local.eno.action.WIDGET_${actionExtra.uppercase(Locale.ROOT)}_$requestCode"
            putExtra("eno_assist_action", actionExtra)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        return PendingIntent.getActivity(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    internal fun mainAppPendingIntent(context: Context, requestCode: Int, openTab: String, eventId: Long? = null): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            action = "local.eno.action.OPEN_${openTab.uppercase(Locale.ROOT)}_$requestCode"
            putExtra("eno_open_tab", openTab)
            if (eventId != null && eventId > 0) putExtra("eno_event_id", eventId)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        return PendingIntent.getActivity(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}

class EnoWidgetRefreshWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {
    override suspend fun doWork(): Result {
        try {
            EnoCalendarManager(applicationContext).refreshNextEventCache()
        } catch (_: Throwable) {}
        try {
            EnoWidgetUpdater.refreshAllWidgets(applicationContext)
        } catch (_: Throwable) {}
        return Result.success()
    }
}

class EnoBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        EnoWidgetUpdater.schedulePeriodicRefresh(context)
        EnoWidgetUpdater.refreshAllWidgets(context)
    }
}

/** Widget A — ENO Mini (2x2) */
class EnoMiniWidgetProvider : AppWidgetProvider() {
    override fun onEnabled(context: Context) {
        EnoWidgetUpdater.schedulePeriodicRefresh(context)
    }

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        updateWidgets(context, appWidgetManager, appWidgetIds)
    }

    companion object {
        fun updateWidgets(context: Context, mgr: AppWidgetManager, ids: IntArray) {
            val mood = EnoWidgetPersonality.resolve(context, "mini")
            val available = EnoWidgetState.prefs(context).getBoolean("assistant_available", true)
            for (id in ids) {
                val views = RemoteViews(context.packageName, R.layout.eno_widget_mini).apply {
                    setImageViewResource(R.id.mini_bear, mood.poseDrawableRes)
                    setTextViewText(R.id.mini_bubble, mood.message)
                    setTextViewText(R.id.mini_status, if (available) "Tap to talk" else "Offline · Tap to check")
                    setOnClickPendingIntent(
                        R.id.mini_root,
                        EnoWidgetUpdater.assistPendingIntent(context, id * 10 + 1, "talk"),
                    )
                }
                mgr.updateAppWidget(id, views)
            }
        }
    }
}

/** Widget B — ENO Companion (4x2) */
class EnoCompanionWidgetProvider : AppWidgetProvider() {
    override fun onEnabled(context: Context) {
        EnoWidgetUpdater.schedulePeriodicRefresh(context)
    }

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        updateWidgets(context, appWidgetManager, appWidgetIds)
    }

    companion object {
        fun updateWidgets(context: Context, mgr: AppWidgetManager, ids: IntArray) {
            val mood = EnoWidgetPersonality.resolve(context, "companion")
            val p = EnoWidgetState.prefs(context)
            val showEvents = p.getBoolean("show_upcoming_events", true)
            val hideTitles = p.getBoolean("hide_event_titles", false)
            val nextTitle = p.getString("next_event_title", null)
            val nextWhen = p.getString("next_event_when", null)
            val nextId = p.getLong("next_event_id", -1L)

            for (id in ids) {
                val views = RemoteViews(context.packageName, R.layout.eno_widget_companion).apply {
                    setImageViewResource(R.id.comp_bear, mood.poseDrawableRes)
                    setTextViewText(R.id.comp_bubble, mood.message)
                    if (showEvents && !nextTitle.isNullOrBlank()) {
                        val label = if (hideTitles) "Upcoming event · ${nextWhen ?: ""}" else "Next: $nextTitle · ${nextWhen ?: ""}"
                        setTextViewText(R.id.comp_event, label)
                        setViewVisibility(R.id.comp_event, View.VISIBLE)
                        setOnClickPendingIntent(
                            R.id.comp_event,
                            EnoWidgetUpdater.mainAppPendingIntent(context, id * 10 + 4, "planner", nextId),
                        )
                    } else {
                        setViewVisibility(R.id.comp_event, View.GONE)
                    }
                    setOnClickPendingIntent(
                        R.id.comp_talk,
                        EnoWidgetUpdater.assistPendingIntent(context, id * 10 + 2, "talk"),
                    )
                    setOnClickPendingIntent(
                        R.id.comp_bear,
                        EnoWidgetUpdater.assistPendingIntent(context, id * 10 + 2, "talk"),
                    )
                    setOnClickPendingIntent(
                        R.id.comp_photo,
                        EnoWidgetUpdater.assistPendingIntent(context, id * 10 + 3, "photo"),
                    )
                }
                mgr.updateAppWidget(id, views)
            }
        }
    }
}

/** Widget C — ENO Wellbeing (4x3 / 4x4) */
class EnoWellbeingWidgetProvider : AppWidgetProvider() {
    override fun onEnabled(context: Context) {
        EnoWidgetUpdater.schedulePeriodicRefresh(context)
    }

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        updateWidgets(context, appWidgetManager, appWidgetIds)
    }

    companion object {
        private fun formatMetric(context: Context, key: String): Pair<String, String> {
            val p = EnoWidgetState.prefs(context)
            val granted = p.getBoolean("health_granted", false)
            if (!granted) {
                val label = when (key) {
                    "steps" -> "Steps today"
                    "sleep" -> "Sleep"
                    "heart_rate" -> "Latest HR"
                    "resting_hr" -> "Resting HR"
                    "activity" -> "Activity"
                    "distance" -> "Distance"
                    "calories" -> "Calories"
                    else -> "Health"
                }
                return Pair(label, "Not connected")
            }
            return when (key) {
                "steps" -> {
                    val v = p.getInt("health_steps", -1)
                    Pair("Steps today", if (v >= 0) "$v" else "No data")
                }
                "sleep" -> {
                    val m = p.getInt("health_sleep_min", -1)
                    Pair("Sleep", if (m > 0) "${m / 60}h ${m % 60}m" else "No data")
                }
                "heart_rate" -> {
                    val v = p.getInt("health_hr_bpm", -1)
                    Pair("Latest HR", if (v > 0) "$v bpm" else "No data")
                }
                "resting_hr" -> {
                    val v = p.getInt("health_resting_hr_bpm", -1)
                    Pair("Resting HR", if (v > 0) "$v bpm" else "No data")
                }
                "activity" -> {
                    val v = p.getInt("health_activity_min", -1)
                    Pair("Activity", if (v > 0) "$v min" else "No data")
                }
                "distance" -> {
                    val v = p.getFloat("health_distance_km", -1f)
                    Pair("Distance", if (v > 0f) String.format(Locale.US, "%.1f km", v) else "No data")
                }
                "calories" -> {
                    val v = p.getInt("health_calories", -1)
                    Pair("Calories", if (v > 0) "$v kcal" else "No data")
                }
                else -> Pair("Steps today", "No data")
            }
        }

        fun updateWidgets(context: Context, mgr: AppWidgetManager, ids: IntArray) {
            val mood = EnoWidgetPersonality.resolve(context, "wellbeing")
            val p = EnoWidgetState.prefs(context)
            val hideHealth = p.getBoolean("hide_health_stats", false)
            val showEvents = p.getBoolean("show_upcoming_events", true)
            val hideTitles = p.getBoolean("hide_event_titles", false)
            val nextTitle = p.getString("next_event_title", null)
            val nextWhen = p.getString("next_event_when", null)
            val nextId = p.getLong("next_event_id", -1L)

            val selected = (p.getString("selected_metrics", "steps,sleep,heart_rate,activity") ?: "steps,sleep,heart_rate,activity")
                .split(",")
                .filter { it.isNotBlank() }
                .let { list ->
                    val defaults = listOf("steps", "sleep", "heart_rate", "activity")
                    (list + defaults).distinct().take(4)
                }

            val syncedAt = p.getLong("health_synced_at", 0L)
            val syncLabel = if (syncedAt > 0 && p.getBoolean("health_granted", false)) {
                "Updated ${SimpleDateFormat("h:mm a", Locale.getDefault()).format(Date(syncedAt))}"
            } else {
                "Tap Health to connect"
            }

            val m1 = formatMetric(context, selected[0])
            val m2 = formatMetric(context, selected[1])
            val m3 = formatMetric(context, selected[2])
            val m4 = formatMetric(context, selected[3])

            for (id in ids) {
                val views = RemoteViews(context.packageName, R.layout.eno_widget_wellbeing).apply {
                    setImageViewResource(R.id.well_bear, mood.poseDrawableRes)
                    setTextViewText(R.id.well_bubble, mood.message)
                    setTextViewText(R.id.well_synced, syncLabel)

                    if (showEvents && !nextTitle.isNullOrBlank()) {
                        val label = if (hideTitles) "Upcoming event · ${nextWhen ?: ""}" else "Next: $nextTitle · ${nextWhen ?: ""}"
                        setTextViewText(R.id.well_event, label)
                        setViewVisibility(R.id.well_event, View.VISIBLE)
                        setOnClickPendingIntent(
                            R.id.well_event,
                            EnoWidgetUpdater.mainAppPendingIntent(context, id * 10 + 5, "planner", nextId),
                        )
                    } else {
                        setViewVisibility(R.id.well_event, View.GONE)
                    }

                    if (hideHealth) {
                        setViewVisibility(R.id.well_stats_row1, View.GONE)
                        setViewVisibility(R.id.well_stats_row2, View.GONE)
                    } else {
                        setViewVisibility(R.id.well_stats_row1, View.VISIBLE)
                        setViewVisibility(R.id.well_stats_row2, View.VISIBLE)
                        setTextViewText(R.id.well_stat_1_label, m1.first)
                        setTextViewText(R.id.well_stat_1_val, m1.second)
                        setTextViewText(R.id.well_stat_2_label, m2.first)
                        setTextViewText(R.id.well_stat_2_val, m2.second)
                        setTextViewText(R.id.well_stat_3_label, m3.first)
                        setTextViewText(R.id.well_stat_3_val, m3.second)
                        setTextViewText(R.id.well_stat_4_label, m4.first)
                        setTextViewText(R.id.well_stat_4_val, m4.second)
                    }

                    setOnClickPendingIntent(
                        R.id.well_talk_btn,
                        EnoWidgetUpdater.assistPendingIntent(context, id * 10 + 6, "talk"),
                    )
                    setOnClickPendingIntent(
                        R.id.well_health_btn,
                        EnoWidgetUpdater.mainAppPendingIntent(context, id * 10 + 7, "health"),
                    )
                    setOnClickPendingIntent(
                        R.id.well_bear,
                        EnoWidgetUpdater.assistPendingIntent(context, id * 10 + 6, "talk"),
                    )
                }
                mgr.updateAppWidget(id, views)
            }
        }
    }
}
