package local.eno.eno_mobile

import android.content.Context
import java.util.Calendar

/**
 * Lightweight, calm, non-manipulative local personality engine for ENO widgets.
 * Chooses an appropriate pixel-art bear expression and short warm message from
 * authorized local context (time of day, upcoming events, recent action, steps).
 * Never guilt-trips, never fabricates emotions, and respects privacy preferences.
 */
object EnoWidgetPersonality {
    data class MoodState(
        val poseDrawableRes: Int,
        val message: String,
    )

    private val genericMessages = listOf(
        "One thing at a time.",
        "What's on your mind?",
        "Take your time.",
        "A little room to breathe.",
        "Ready when you are.",
    )

    fun resolve(context: Context, kind: String): MoodState {
        val p = EnoWidgetState.prefs(context)
        val genericOnly = p.getBoolean("generic_messages_only", false)
        val hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
        val daySeed = Calendar.getInstance().get(Calendar.DAY_OF_YEAR) + hour

        if (genericOnly) {
            val pose = when {
                hour >= 22 || hour < 6 -> R.drawable.eno_bear_sleepy
                hour < 12 -> R.drawable.eno_bear_waving
                hour >= 18 -> R.drawable.eno_bear_relaxing
                else -> R.drawable.eno_bear_sitting
            }
            return MoodState(pose, genericMessages[daySeed % genericMessages.size])
        }

        val lastActionAt = p.getLong("last_completed_action_at", 0L)
        if (System.currentTimeMillis() - lastActionAt in 1L..(15L * 60_000L)) {
            return MoodState(R.drawable.eno_bear_celebrating, "All sorted. Ready when you are.")
        }

        val showEvents = p.getBoolean("show_upcoming_events", true)
        val nextStart = p.getLong("next_event_start_millis", -1L)
        val minutesUntil = if (nextStart > 0) (nextStart - System.currentTimeMillis()) / 60_000L else -1L
        if (showEvents && minutesUntil in 1L..90L) {
            return MoodState(R.drawable.eno_bear_reading, "You've got something coming up.")
        }

        if (kind == "wellbeing") {
            val healthGranted = p.getBoolean("health_granted", false)
            val steps = p.getInt("health_steps", -1)
            val sleepMin = p.getInt("health_sleep_min", -1)
            return when {
                !healthGranted -> MoodState(R.drawable.eno_bear_sitting, "Take today at your own pace.")
                steps >= 6000 -> MoodState(R.drawable.eno_bear_exercising, "Nice work getting some movement today.")
                hour in 6..10 && sleepMin > 0 -> MoodState(R.drawable.eno_bear_happy, "Hope you slept well.")
                hour in 11..17 && steps in 0..2499 -> MoodState(R.drawable.eno_bear_encouraging, "A little movement might feel nice.")
                hour >= 22 || hour < 6 -> MoodState(R.drawable.eno_bear_sleepy, "A little room to breathe.")
                else -> MoodState(R.drawable.eno_bear_relaxing, "Take today at your own pace.")
            }
        }

        if (kind == "mini") {
            return when {
                hour >= 22 || hour < 6 -> MoodState(R.drawable.eno_bear_sleepy, "A little room to breathe.")
                hour < 12 -> MoodState(R.drawable.eno_bear_waving, "What's on your mind?")
                hour < 17 -> MoodState(R.drawable.eno_bear_listening, "One thing at a time.")
                else -> MoodState(R.drawable.eno_bear_relaxing, "Take your time.")
            }
        }

        // Companion
        return when {
            hour >= 22 || hour < 6 -> MoodState(R.drawable.eno_bear_sleepy, "Winding down for the night.")
            hour < 12 -> MoodState(R.drawable.eno_bear_waving, "Morning! What's on your mind?")
            hour < 17 -> MoodState(R.drawable.eno_bear_happy, "Let's make today manageable.")
            else -> MoodState(R.drawable.eno_bear_relaxing, "Enjoy your evening.")
        }
    }
}
