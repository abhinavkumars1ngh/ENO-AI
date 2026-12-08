package local.eno.eno_mobile

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * Local cached snapshot & privacy preferences shared between Flutter,
 * native Android widgets (ENO Mini, ENO Companion, ENO Wellbeing), and WorkManager.
 * Stores only the minimum widget summary — never raw health records or chat logs.
 */
object EnoWidgetState {
    private const val PREFS = "eno_widget_state_v1"

    fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    // --- Privacy & personality preferences ---
    fun getPreferences(context: Context): Map<String, Any?> {
        val p = prefs(context)
        val metrics = p.getString("selected_metrics", "steps,sleep,heart_rate,activity") ?: "steps,sleep,heart_rate,activity"
        return mapOf(
            "genericMessagesOnly" to p.getBoolean("generic_messages_only", false),
            "showUpcomingEvents" to p.getBoolean("show_upcoming_events", true),
            "hideHealthStats" to p.getBoolean("hide_health_stats", false),
            "hideEventTitles" to p.getBoolean("hide_event_titles", false),
            "updateIntervalMinutes" to p.getInt("update_interval_minutes", 30),
            "selectedMetrics" to metrics.split(",").filter { it.isNotBlank() },
        )
    }

    fun savePreferences(context: Context, map: Map<String, Any?>) {
        val ed = prefs(context).edit()
        (map["genericMessagesOnly"] as? Boolean)?.let { ed.putBoolean("generic_messages_only", it) }
        (map["showUpcomingEvents"] as? Boolean)?.let { ed.putBoolean("show_upcoming_events", it) }
        (map["hideHealthStats"] as? Boolean)?.let { ed.putBoolean("hide_health_stats", it) }
        (map["hideEventTitles"] as? Boolean)?.let { ed.putBoolean("hide_event_titles", it) }
        (map["updateIntervalMinutes"] as? Number)?.let {
            ed.putInt("update_interval_minutes", it.toInt().coerceIn(15, 240))
        }
        (map["selectedMetrics"] as? List<*>)?.let { list ->
            ed.putString("selected_metrics", list.mapNotNull { it?.toString() }.joinToString(","))
        }
        ed.apply()
    }

    // --- Cached Health Snapshot ---
    fun saveHealthSnapshot(context: Context, data: Map<String, Any?>) {
        val granted = data["granted"] == true
        val ed = prefs(context).edit()
        ed.putBoolean("health_granted", granted)
        if (!granted) {
            ed.remove("health_steps")
            ed.remove("health_sleep_min")
            ed.remove("health_hr_bpm")
            ed.remove("health_resting_hr_bpm")
            ed.remove("health_activity_min")
            ed.remove("health_distance_km")
            ed.remove("health_calories")
            ed.apply()
            return
        }
        ed.putInt("health_steps", (data["steps"] as? Number)?.toInt() ?: -1)
        ed.putInt("health_sleep_min", (data["sleepMinutes"] as? Number)?.toInt() ?: -1)
        val hr = (data["heartRateBpm"] as? Number)?.toInt() ?: -1
        ed.putInt("health_hr_bpm", hr)
        val rhr = (data["restingHrBpm"] as? Number)?.toInt() ?: -1
        ed.putInt("health_resting_hr_bpm", rhr)
        val workouts = data["workouts"] as? List<*>
        val actMin = workouts?.sumOf { w -> ((w as? Map<*, *>)?.get("durationMin") as? Number)?.toInt() ?: 0 } ?: 0
        ed.putInt("health_activity_min", actMin)
        ed.putFloat("health_distance_km", ((data["distanceKm"] as? Number)?.toFloat() ?: -1f))
        ed.putInt("health_calories", (data["calories"] as? Number)?.toInt() ?: -1)
        ed.putLong("health_synced_at", System.currentTimeMillis())
        ed.apply()
    }

    fun clearHealthSnapshot(context: Context) {
        prefs(context).edit()
            .putBoolean("health_granted", false)
            .remove("health_steps")
            .remove("health_sleep_min")
            .remove("health_hr_bpm")
            .remove("health_resting_hr_bpm")
            .remove("health_activity_min")
            .remove("health_distance_km")
            .remove("health_calories")
            .remove("health_synced_at")
            .apply()
    }

    // --- Cached Calendar Next-Event Snapshot ---
    fun saveNextEventSnapshot(
        context: Context,
        granted: Boolean,
        eventId: Long?,
        title: String?,
        whenLabel: String?,
        startMillis: Long?,
    ) {
        val ed = prefs(context).edit()
        ed.putBoolean("calendar_granted", granted)
        if (granted && title != null && startMillis != null) {
            ed.putLong("next_event_id", eventId ?: -1L)
            ed.putString("next_event_title", title)
            ed.putString("next_event_when", whenLabel ?: "")
            ed.putLong("next_event_start_millis", startMillis)
        } else {
            ed.remove("next_event_id")
            ed.remove("next_event_title")
            ed.remove("next_event_when")
            ed.remove("next_event_start_millis")
        }
        ed.putLong("calendar_synced_at", System.currentTimeMillis())
        ed.apply()
    }

    fun setAssistantAvailable(context: Context, available: Boolean) {
        prefs(context).edit().putBoolean("assistant_available", available).apply()
    }

    fun markCompletedAction(context: Context) {
        prefs(context).edit().putLong("last_completed_action_at", System.currentTimeMillis()).apply()
    }
}
