package local.eno.eno_mobile

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.CalendarContract
import android.provider.Settings
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.records.TotalCaloriesBurnedRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Native Android Calendar (CalendarContract / Google Calendar) and Google Health Connect bridge
 * exposed to Flutter via MethodChannel("local.eno/android_tools").
 */
class EnoAndroidTools(private val activity: Activity) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val calendarReadCode = 8401
    private val calendarWriteCode = 8402
    private val healthPermCode = 8403
    private val calendarSheetPermCode = 8404

    private var pendingCalendarRead: MethodChannel.Result? = null
    private var pendingCalendarWrite: Pair<MethodCall, MethodChannel.Result>? = null

    private val healthPermissions = setOf(
        HealthPermission.getReadPermission(StepsRecord::class),
        HealthPermission.getReadPermission(TotalCaloriesBurnedRecord::class),
        HealthPermission.getReadPermission(ExerciseSessionRecord::class),
    )

    private fun safeSuccess(result: MethodChannel.Result, value: Any?) {
        try {
            result.success(value)
        } catch (_: Throwable) {}
    }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "local.eno/android_tools").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "readCalendar" -> handleReadCalendar(result)
                    "getCalendarEvents" -> handleGetCalendarEvents(result)
                    "requestCalendarPermissions" -> handleRequestCalendarPermissions(result)
                    "addCalendarEvent" -> handleAddCalendarEvent(call, result)
                    "readHealth" -> handleReadHealth(result)
                    "getHealthSummary" -> handleGetHealthSummary(result)
                    "requestHealthPermissions" -> handleRequestHealthPermissions(result)
                    "openHealthSettings" -> safeSuccess(result, openHealthSettingsIntent())
                    "openAppSettings" -> {
                        openAppSettingsIntent()
                        safeSuccess(result, true)
                    }
                    else -> result.notImplemented()
                }
            } catch (t: Throwable) {
                safeSuccess(result, null)
            }
        }
    }

    private fun openAppSettingsIntent() {
        try {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.fromParts("package", activity.packageName, null)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
        } catch (_: Throwable) {}
    }

    private fun openHealthSettingsIntent(): Boolean {
        val candidates = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            candidates.add(
                Intent("android.health.connect.action.MANAGE_HEALTH_PERMISSIONS").apply {
                    putExtra(Intent.EXTRA_PACKAGE_NAME, activity.packageName)
                }
            )
        }
        candidates.add(Intent(HealthConnectClient.ACTION_HEALTH_CONNECT_SETTINGS))
        candidates.add(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.fromParts("package", activity.packageName, null)
            }
        )
        for (intent in candidates) {
            try {
                activity.startActivity(intent)
                return true
            } catch (_: Throwable) {}
        }
        return false
    }

    fun onRequestPermissionsResult(code: Int, results: IntArray): Boolean {
        val readGranted =
            activity.checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED
        val writeGranted =
            activity.checkSelfPermission(Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED

        if (code == calendarSheetPermCode) {
            return true
        }
        if (code == calendarReadCode && pendingCalendarRead != null) {
            val res = pendingCalendarRead!!
            pendingCalendarRead = null
            if (readGranted) queryCalendar(res) else safeSuccess(res, "Calendar permission was denied. Enable Calendar access for ENO AI in Android Settings.")
            return true
        }
        if (code == calendarWriteCode && pendingCalendarWrite != null) {
            val (call, res) = pendingCalendarWrite!!
            pendingCalendarWrite = null
            if (readGranted && writeGranted) insertCalendarEvent(call, res) else safeSuccess(res, "Calendar write permission was denied. Enable Calendar access for ENO AI in Android Settings.")
            return true
        }
        return false
    }

    private fun handleRequestCalendarPermissions(result: MethodChannel.Result) {
        try {
            activity.requestPermissions(
                arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR),
                calendarSheetPermCode,
            )
            safeSuccess(result, true)
        } catch (_: Throwable) {
            openAppSettingsIntent()
            safeSuccess(result, false)
        }
    }

    private fun handleReadCalendar(result: MethodChannel.Result) {
        if (activity.checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED) {
            queryCalendar(result)
        } else {
            pendingCalendarRead = result
            activity.requestPermissions(arrayOf(Manifest.permission.READ_CALENDAR), calendarReadCode)
        }
    }

    private fun handleGetCalendarEvents(result: MethodChannel.Result) {
        // Mirror Health Connect's safe non-blocking pattern: never auto-launch a
        // permission dialog while the bottom sheet is animating open.
        if (activity.checkSelfPermission(Manifest.permission.READ_CALENDAR) != PackageManager.PERMISSION_GRANTED) {
            safeSuccess(
                result,
                mapOf(
                    "granted" to false,
                    "events" to emptyList<Map<String, Any?>>(),
                    "message" to "Tap Allow Calendar Access (or Open App Settings) to let ENO read your Google Calendar events, then tap Refresh.",
                )
            )
            return
        }
        queryCalendarStructured(result)
    }

    private fun fetchUpcomingEvents(daysAhead: Long, maxItems: Int): Pair<List<Map<String, Any?>>, String> {
        val now = System.currentTimeMillis()
        val endLimit = now + daysAhead * 24L * 60L * 60L * 1000L
        val fmt = SimpleDateFormat("EEE, MMM d · h:mm a", Locale.getDefault())
        val dayFmt = SimpleDateFormat("EEE, MMM d · All day", Locale.getDefault())
        val events = mutableListOf<Map<String, Any?>>()

        var primaryError: String? = null
        try {
            val builder = CalendarContract.Instances.CONTENT_URI.buildUpon()
            ContentUris.appendId(builder, now)
            ContentUris.appendId(builder, endLimit)
            val projection = arrayOf(
                CalendarContract.Instances.TITLE,
                CalendarContract.Instances.BEGIN,
                CalendarContract.Instances.END,
                CalendarContract.Instances.EVENT_LOCATION,
                CalendarContract.Instances.ALL_DAY,
            )
            activity.contentResolver.query(
                builder.build(),
                projection,
                null,
                null,
                "${CalendarContract.Instances.BEGIN} ASC",
            )?.use { cursor ->
                while (cursor.moveToNext() && events.size < maxItems) {
                    val title = if (cursor.isNull(0)) "(Untitled)" else (cursor.getString(0)?.takeIf { it.isNotBlank() } ?: "(Untitled)")
                    val begin = if (cursor.isNull(1)) now else cursor.getLong(1)
                    val end = if (cursor.isNull(2)) begin else cursor.getLong(2)
                    val loc = if (cursor.isNull(3)) "" else (cursor.getString(3) ?: "")
                    val allDay = !cursor.isNull(4) && cursor.getInt(4) == 1
                    events.add(
                        mapOf(
                            "title" to title,
                            "when" to (if (allDay) dayFmt.format(Date(begin)) else fmt.format(Date(begin))),
                            "startMillis" to begin,
                            "endMillis" to end,
                            "location" to loc,
                            "allDay" to allDay,
                        )
                    )
                }
            }
        } catch (t: Throwable) {
            primaryError = "${t.javaClass.simpleName}: ${t.message ?: ""}".trim()
        }

        if (events.isEmpty()) {
            try {
                val projection = arrayOf(
                    CalendarContract.Events.TITLE,
                    CalendarContract.Events.DTSTART,
                    CalendarContract.Events.DTEND,
                    CalendarContract.Events.EVENT_LOCATION,
                    CalendarContract.Events.ALL_DAY,
                )
                val selection =
                    "${CalendarContract.Events.DTSTART} >= ? AND ${CalendarContract.Events.DTSTART} <= ? AND ${CalendarContract.Events.DELETED} != 1"
                val args = arrayOf(now.toString(), endLimit.toString())
                activity.contentResolver.query(
                    CalendarContract.Events.CONTENT_URI,
                    projection,
                    selection,
                    args,
                    "${CalendarContract.Events.DTSTART} ASC",
                )?.use { cursor ->
                    while (cursor.moveToNext() && events.size < maxItems) {
                        val title = if (cursor.isNull(0)) "(Untitled)" else (cursor.getString(0)?.takeIf { it.isNotBlank() } ?: "(Untitled)")
                        val begin = if (cursor.isNull(1)) now else cursor.getLong(1)
                        val end = if (cursor.isNull(2)) begin else cursor.getLong(2)
                        val loc = if (cursor.isNull(3)) "" else (cursor.getString(3) ?: "")
                        val allDay = !cursor.isNull(4) && cursor.getInt(4) == 1
                        events.add(
                            mapOf(
                                "title" to title,
                                "when" to (if (allDay) dayFmt.format(Date(begin)) else fmt.format(Date(begin))),
                                "startMillis" to begin,
                                "endMillis" to end,
                                "location" to loc,
                                "allDay" to allDay,
                            )
                        )
                    }
                }
            } catch (t: Throwable) {
                val fallbackErr = "${t.javaClass.simpleName}: ${t.message ?: ""}".trim()
                return Pair(emptyList(), "Could not read Android Calendar ($fallbackErr).")
            }
        }

        if (events.isNotEmpty()) return Pair(events, "")

        var calCount = 0
        try {
            activity.contentResolver.query(
                CalendarContract.Calendars.CONTENT_URI,
                arrayOf(CalendarContract.Calendars._ID),
                null,
                null,
                null,
            )?.use { c -> calCount = c.count }
        } catch (_: Throwable) {}

        val msg = when {
            primaryError != null -> "Calendar query error ($primaryError)."
            calCount == 0 -> "No synced Google/Android calendar accounts found on this phone. Open the Google Calendar app to ensure your account is synced."
            else -> "Connected ($calCount calendar(s) synced), no upcoming events in the next $daysAhead days."
        }
        return Pair(events, msg)
    }

    private fun queryCalendarStructured(result: MethodChannel.Result) {
        scope.launch {
            val payload = withContext(Dispatchers.IO) {
                try {
                    val (events, msg) = fetchUpcomingEvents(daysAhead = 14L, maxItems = 25)
                    mapOf(
                        "granted" to true,
                        "events" to events,
                        "message" to msg,
                    )
                } catch (t: Throwable) {
                    mapOf(
                        "granted" to true,
                        "events" to emptyList<Map<String, Any?>>(),
                        "message" to "Could not read calendar (${t.javaClass.simpleName}).",
                    )
                }
            }
            safeSuccess(result, payload)
        }
    }

    private fun queryCalendar(result: MethodChannel.Result) {
        scope.launch {
            val summary = withContext(Dispatchers.IO) {
                try {
                    val (events, msg) = fetchUpcomingEvents(daysAhead = 7L, maxItems = 12)
                    if (events.isEmpty()) {
                        msg.ifEmpty { "No upcoming calendar events found for the next 7 days." }
                    } else {
                        val lines = events.map { e ->
                            val title = e["title"] as? String ?: "(Untitled)"
                            val whenStr = e["when"] as? String ?: ""
                            val loc = e["location"] as? String ?: ""
                            if (loc.isNotEmpty()) "- $title ($whenStr, $loc)" else "- $title ($whenStr)"
                        }
                        "Upcoming Google/Android Calendar events (next 7 days):\n" + lines.joinToString("\n")
                    }
                } catch (t: Throwable) {
                    "Could not read Android Calendar (${t.javaClass.simpleName})."
                }
            }
            safeSuccess(result, summary)
        }
    }

    private fun handleAddCalendarEvent(call: MethodCall, result: MethodChannel.Result) {
        val perms = arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
        if (perms.all { activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }) {
            insertCalendarEvent(call, result)
        } else {
            pendingCalendarWrite = Pair(call, result)
            activity.requestPermissions(perms, calendarWriteCode)
        }
    }

    private fun insertCalendarEvent(call: MethodCall, result: MethodChannel.Result) {
        val title = (call.argument<String>("title") ?: "ENO Reminder").trim()
        val startMillis = call.argument<Long>("startMillis") ?: (System.currentTimeMillis() + 3600_000L)
        val durationMinutes = (call.argument<Int>("durationMinutes") ?: 30).coerceIn(5, 480)
        scope.launch {
            val outcome = withContext(Dispatchers.IO) {
                try {
                    var calId: Long? = null
                    activity.contentResolver.query(
                        CalendarContract.Calendars.CONTENT_URI,
                        arrayOf(CalendarContract.Calendars._ID, CalendarContract.Calendars.IS_PRIMARY),
                        "${CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL} >= ?",
                        arrayOf(CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR.toString()),
                        "${CalendarContract.Calendars.IS_PRIMARY} DESC",
                    )?.use { c ->
                        if (c.moveToFirst()) calId = c.getLong(0)
                    }
                    val targetCal = calId ?: return@withContext "No writable calendar account found on this phone."
                    val values = ContentValues().apply {
                        put(CalendarContract.Events.CALENDAR_ID, targetCal)
                        put(CalendarContract.Events.TITLE, title)
                        put(CalendarContract.Events.DTSTART, startMillis)
                        put(CalendarContract.Events.DTEND, startMillis + durationMinutes * 60_000L)
                        put(CalendarContract.Events.EVENT_TIMEZONE, TimeZone.getDefault().id)
                    }
                    val inserted = activity.contentResolver.insert(CalendarContract.Events.CONTENT_URI, values)
                    if (inserted != null) {
                        val fmt = SimpleDateFormat("EEE MMM d, h:mm a", Locale.getDefault())
                        "Added '$title' to your calendar for ${fmt.format(Date(startMillis))}."
                    } else {
                        "Could not add '$title' to your calendar."
                    }
                } catch (t: Throwable) {
                    "Could not create calendar event (${t.javaClass.simpleName}: ${t.message ?: ""})."
                }
            }
            safeSuccess(result, outcome)
        }
    }

    private fun handleRequestHealthPermissions(result: MethodChannel.Result) {
        try {
            val status = HealthConnectClient.getSdkStatus(activity)
            if (status != HealthConnectClient.SDK_AVAILABLE) {
                safeSuccess(result, openHealthSettingsIntent())
                return
            }
            val contract = PermissionController.createRequestPermissionResultContract()
            val permIntent = contract.createIntent(activity, healthPermissions)
            activity.startActivityForResult(permIntent, healthPermCode)
            safeSuccess(result, true)
        } catch (_: Throwable) {
            safeSuccess(result, openHealthSettingsIntent())
        }
    }

    private fun handleGetHealthSummary(result: MethodChannel.Result) {
        scope.launch {
            try {
                val status = HealthConnectClient.getSdkStatus(activity)
                if (status != HealthConnectClient.SDK_AVAILABLE) {
                    safeSuccess(
                        result,
                        mapOf(
                            "sdkAvailable" to false,
                            "granted" to false,
                            "steps" to 0,
                            "calories" to 0,
                            "workouts" to emptyList<Map<String, Any?>>(),
                            "message" to "Google Health Connect is not installed or needs an update. Install or enable Health Connect in Android Settings / Play Store.",
                        )
                    )
                    return@launch
                }
                val client = HealthConnectClient.getOrCreate(activity)
                val granted = withContext(Dispatchers.IO) {
                    client.permissionController.getGrantedPermissions()
                }
                val hasSteps = granted.contains(HealthPermission.getReadPermission(StepsRecord::class))
                if (!hasSteps) {
                    safeSuccess(
                        result,
                        mapOf(
                            "sdkAvailable" to true,
                            "granted" to false,
                            "steps" to 0,
                            "calories" to 0,
                            "workouts" to emptyList<Map<String, Any?>>(),
                            "message" to "Tap Connect Google Health (or Open Health Settings) to allow Steps, Calories, and Exercise for ENO AI, then tap Refresh.",
                        )
                    )
                    return@launch
                }
                val payload = withContext(Dispatchers.IO) {
                    val zone = ZoneId.systemDefault()
                    val startOfDay = LocalDate.now(zone).atStartOfDay(zone).toInstant()
                    val now = Instant.now()
                    val metrics = mutableSetOf<androidx.health.connect.client.aggregate.AggregateMetric<*>>(
                        StepsRecord.COUNT_TOTAL,
                    )
                    if (granted.contains(HealthPermission.getReadPermission(TotalCaloriesBurnedRecord::class))) {
                        metrics.add(TotalCaloriesBurnedRecord.ENERGY_TOTAL)
                    }
                    val agg = client.aggregate(
                        AggregateRequest(
                            metrics = metrics,
                            timeRangeFilter = TimeRangeFilter.between(startOfDay, now),
                        )
                    )
                    val steps = (agg[StepsRecord.COUNT_TOTAL] ?: 0L).toInt()
                    val kcal = agg[TotalCaloriesBurnedRecord.ENERGY_TOTAL]?.inKilocalories?.toInt() ?: 0
                    val fmt = SimpleDateFormat("h:mm a", Locale.getDefault())
                    val workouts = if (granted.contains(HealthPermission.getReadPermission(ExerciseSessionRecord::class))) {
                        client.readRecords(
                            ReadRecordsRequest(
                                recordType = ExerciseSessionRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(startOfDay, now),
                            )
                        ).records.map { rec ->
                            val mins = Duration.between(rec.startTime, rec.endTime).toMinutes().coerceAtLeast(1).toInt()
                            mapOf(
                                "title" to (rec.title?.takeIf { it.isNotBlank() } ?: "Workout"),
                                "when" to fmt.format(Date.from(rec.startTime)),
                                "durationMin" to mins,
                            )
                        }
                    } else {
                        emptyList()
                    }
                    mapOf(
                        "sdkAvailable" to true,
                        "granted" to true,
                        "steps" to steps,
                        "calories" to kcal,
                        "workouts" to workouts,
                        "message" to "",
                    )
                }
                safeSuccess(result, payload)
            } catch (t: Throwable) {
                safeSuccess(
                    result,
                    mapOf(
                        "sdkAvailable" to true,
                        "granted" to false,
                        "steps" to 0,
                        "calories" to 0,
                        "workouts" to emptyList<Map<String, Any?>>(),
                        "message" to "Could not read Google Health Connect (${t.javaClass.simpleName}: ${t.message ?: ""}).",
                    )
                )
            }
        }
    }

    private fun handleReadHealth(result: MethodChannel.Result) {
        scope.launch {
            try {
                val status = HealthConnectClient.getSdkStatus(activity)
                if (status != HealthConnectClient.SDK_AVAILABLE) {
                    safeSuccess(
                        result,
                        "Google Health Connect is not installed or unavailable on this phone. Install Health Connect from the Play Store to share steps and workouts with ENO."
                    )
                    return@launch
                }
                val client = HealthConnectClient.getOrCreate(activity)
                val granted = withContext(Dispatchers.IO) {
                    client.permissionController.getGrantedPermissions()
                }
                if (!granted.contains(HealthPermission.getReadPermission(StepsRecord::class))) {
                    openHealthSettingsIntent()
                    safeSuccess(
                        result,
                        "Opened Google Health Connect permissions. Allow Steps, Calories, and Exercise for ENO AI, then ask again."
                    )
                    return@launch
                }
                val summary = withContext(Dispatchers.IO) {
                    val zone = ZoneId.systemDefault()
                    val startOfDay = LocalDate.now(zone).atStartOfDay(zone).toInstant()
                    val now = Instant.now()
                    val agg = client.aggregate(
                        AggregateRequest(
                            metrics = setOf(
                                StepsRecord.COUNT_TOTAL,
                                TotalCaloriesBurnedRecord.ENERGY_TOTAL,
                            ),
                            timeRangeFilter = TimeRangeFilter.between(startOfDay, now),
                        )
                    )
                    val steps = agg[StepsRecord.COUNT_TOTAL] ?: 0L
                    val kcal = agg[TotalCaloriesBurnedRecord.ENERGY_TOTAL]?.inKilocalories?.toInt() ?: 0
                    val workouts = client.readRecords(
                        ReadRecordsRequest(
                            recordType = ExerciseSessionRecord::class,
                            timeRangeFilter = TimeRangeFilter.between(startOfDay, now),
                        )
                    ).records
                    val workoutNote = if (workouts.isEmpty()) {
                        "0 workouts logged today"
                    } else {
                        "${workouts.size} workout(s) logged today"
                    }
                    "Google Health Connect (today): $steps steps, ~$kcal kcal burned, $workoutNote."
                }
                safeSuccess(result, summary)
            } catch (t: Throwable) {
                safeSuccess(result, "Could not read Google Health Connect right now (${t.javaClass.simpleName}).")
            }
        }
    }
}
