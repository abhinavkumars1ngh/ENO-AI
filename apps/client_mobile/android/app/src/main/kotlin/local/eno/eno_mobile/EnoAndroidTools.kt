package local.eno.eno_mobile

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.ContentValues
import android.content.pm.PackageManager
import android.provider.CalendarContract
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
    private val calendarStructuredCode = 8404

    private var pendingCalendarRead: MethodChannel.Result? = null
    private var pendingCalendarStructured: MethodChannel.Result? = null
    private var pendingCalendarWrite: Pair<MethodCall, MethodChannel.Result>? = null

    private val healthPermissions = setOf(
        HealthPermission.getReadPermission(StepsRecord::class),
        HealthPermission.getReadPermission(TotalCaloriesBurnedRecord::class),
        HealthPermission.getReadPermission(ExerciseSessionRecord::class),
    )

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "local.eno/android_tools").setMethodCallHandler { call, result ->
            when (call.method) {
                "readCalendar" -> handleReadCalendar(result)
                "getCalendarEvents" -> handleGetCalendarEvents(result)
                "addCalendarEvent" -> handleAddCalendarEvent(call, result)
                "readHealth" -> handleReadHealth(result)
                "getHealthSummary" -> handleGetHealthSummary(result)
                "requestHealthPermissions" -> handleRequestHealthPermissions(result)
                else -> result.notImplemented()
            }
        }
    }

    fun onRequestPermissionsResult(code: Int, results: IntArray): Boolean {
        val granted = results.isNotEmpty() && results.all { it == PackageManager.PERMISSION_GRANTED }
        if (code == calendarReadCode && pendingCalendarRead != null) {
            val res = pendingCalendarRead!!
            pendingCalendarRead = null
            if (granted) queryCalendar(res) else res.success("Calendar permission was denied. Enable Calendar access for ENO AI in Android Settings.")
            return true
        }
        if (code == calendarStructuredCode && pendingCalendarStructured != null) {
            val res = pendingCalendarStructured!!
            pendingCalendarStructured = null
            if (granted) {
                queryCalendarStructured(res)
            } else {
                res.success(
                    mapOf(
                        "granted" to false,
                        "events" to emptyList<Map<String, Any?>>(),
                        "message" to "Calendar permission was denied. Allow Calendar access for ENO AI in Settings.",
                    )
                )
            }
            return true
        }
        if (code == calendarWriteCode && pendingCalendarWrite != null) {
            val (call, res) = pendingCalendarWrite!!
            pendingCalendarWrite = null
            if (granted) insertCalendarEvent(call, res) else res.success("Calendar write permission was denied. Enable Calendar access for ENO AI in Android Settings.")
            return true
        }
        return false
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
        if (activity.checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED) {
            queryCalendarStructured(result)
        } else {
            pendingCalendarStructured = result
            activity.requestPermissions(
                arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR),
                calendarStructuredCode,
            )
        }
    }

    private fun queryCalendarStructured(result: MethodChannel.Result) {
        scope.launch {
            val payload = withContext(Dispatchers.IO) {
                try {
                    val now = System.currentTimeMillis()
                    val twoWeeksLater = now + 14L * 24L * 60L * 60L * 1000L
                    val builder = CalendarContract.Instances.CONTENT_URI.buildUpon()
                    ContentUris.appendId(builder, now)
                    ContentUris.appendId(builder, twoWeeksLater)

                    val projection = arrayOf(
                        CalendarContract.Instances.TITLE,
                        CalendarContract.Instances.BEGIN,
                        CalendarContract.Instances.END,
                        CalendarContract.Instances.EVENT_LOCATION,
                        CalendarContract.Instances.ALL_DAY,
                    )
                    val fmt = SimpleDateFormat("EEE, MMM d · h:mm a", Locale.getDefault())
                    val dayFmt = SimpleDateFormat("EEE, MMM d · All day", Locale.getDefault())
                    val events = mutableListOf<Map<String, Any?>>()
                    activity.contentResolver.query(
                        builder.build(),
                        projection,
                        null,
                        null,
                        "${CalendarContract.Instances.BEGIN} ASC",
                    )?.use { cursor ->
                        while (cursor.moveToNext() && events.size < 25) {
                            val title = cursor.getString(0)?.takeIf { it.isNotBlank() } ?: "(Untitled)"
                            val begin = cursor.getLong(1)
                            val end = cursor.getLong(2)
                            val loc = cursor.getString(3)?.takeIf { it.isNotBlank() } ?: ""
                            val allDay = cursor.getInt(4) == 1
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
                    mapOf(
                        "granted" to true,
                        "events" to events,
                        "message" to if (events.isEmpty()) "No upcoming events in the next 14 days." else "",
                    )
                } catch (e: Exception) {
                    mapOf(
                        "granted" to true,
                        "events" to emptyList<Map<String, Any?>>(),
                        "message" to "Could not read Android Calendar (${e.javaClass.simpleName}).",
                    )
                }
            }
            result.success(payload)
        }
    }

    private fun queryCalendar(result: MethodChannel.Result) {
        scope.launch {
            val summary = withContext(Dispatchers.IO) {
                try {
                    val now = System.currentTimeMillis()
                    val weekLater = now + 7L * 24L * 60L * 60L * 1000L
                    val builder = CalendarContract.Instances.CONTENT_URI.buildUpon()
                    ContentUris.appendId(builder, now)
                    ContentUris.appendId(builder, weekLater)

                    val projection = arrayOf(
                        CalendarContract.Instances.TITLE,
                        CalendarContract.Instances.BEGIN,
                        CalendarContract.Instances.EVENT_LOCATION,
                    )
                    val fmt = SimpleDateFormat("EEE MMM d, h:mm a", Locale.getDefault())
                    val items = mutableListOf<String>()
                    activity.contentResolver.query(
                        builder.build(),
                        projection,
                        null,
                        null,
                        "${CalendarContract.Instances.BEGIN} ASC",
                    )?.use { cursor ->
                        while (cursor.moveToNext() && items.size < 12) {
                            val title = cursor.getString(0)?.takeIf { it.isNotBlank() } ?: "(Untitled)"
                            val begin = cursor.getLong(1)
                            val loc = cursor.getString(2)?.takeIf { it.isNotBlank() }
                            val line = if (loc != null) {
                                "- $title (${fmt.format(Date(begin))}, $loc)"
                            } else {
                                "- $title (${fmt.format(Date(begin))})"
                            }
                            items.add(line)
                        }
                    }
                    if (items.isEmpty()) {
                        "No upcoming calendar events found for the next 7 days."
                    } else {
                        "Upcoming Google/Android Calendar events (next 7 days):\n" + items.joinToString("\n")
                    }
                } catch (e: Exception) {
                    "Could not read Android Calendar (${e.javaClass.simpleName})."
                }
            }
            result.success(summary)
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
                } catch (e: Exception) {
                    "Could not create calendar event (${e.javaClass.simpleName})."
                }
            }
            result.success(outcome)
        }
    }

    private fun handleRequestHealthPermissions(result: MethodChannel.Result) {
        try {
            val status = HealthConnectClient.getSdkStatus(activity)
            if (status != HealthConnectClient.SDK_AVAILABLE) {
                result.success(false)
                return
            }
            val contract = PermissionController.createRequestPermissionResultContract()
            val permIntent = contract.createIntent(activity, healthPermissions)
            activity.startActivityForResult(permIntent, healthPermCode)
            result.success(true)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    private fun handleGetHealthSummary(result: MethodChannel.Result) {
        scope.launch {
            try {
                val status = HealthConnectClient.getSdkStatus(activity)
                if (status != HealthConnectClient.SDK_AVAILABLE) {
                    result.success(
                        mapOf(
                            "sdkAvailable" to false,
                            "granted" to false,
                            "steps" to 0,
                            "calories" to 0,
                            "workouts" to emptyList<Map<String, Any?>>(),
                            "message" to "Google Health Connect is not installed or unavailable on this phone. Install Health Connect from the Play Store.",
                        )
                    )
                    return@launch
                }
                val client = HealthConnectClient.getOrCreate(activity)
                val granted = withContext(Dispatchers.IO) {
                    client.permissionController.getGrantedPermissions()
                }
                if (!granted.containsAll(healthPermissions)) {
                    result.success(
                        mapOf(
                            "sdkAvailable" to true,
                            "granted" to false,
                            "steps" to 0,
                            "calories" to 0,
                            "workouts" to emptyList<Map<String, Any?>>(),
                            "message" to "Tap Connect Google Health below to allow Steps, Calories, and Exercise.",
                        )
                    )
                    return@launch
                }
                val payload = withContext(Dispatchers.IO) {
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
                    val steps = (agg[StepsRecord.COUNT_TOTAL] ?: 0L).toInt()
                    val kcal = agg[TotalCaloriesBurnedRecord.ENERGY_TOTAL]?.inKilocalories?.toInt() ?: 0
                    val fmt = SimpleDateFormat("h:mm a", Locale.getDefault())
                    val sessions = client.readRecords(
                        ReadRecordsRequest(
                            recordType = ExerciseSessionRecord::class,
                            timeRangeFilter = TimeRangeFilter.between(startOfDay, now),
                        )
                    ).records
                    val workouts = sessions.map { rec ->
                        val mins = Duration.between(rec.startTime, rec.endTime).toMinutes().coerceAtLeast(1).toInt()
                        mapOf(
                            "title" to (rec.title?.takeIf { it.isNotBlank() } ?: "Workout"),
                            "when" to fmt.format(Date.from(rec.startTime)),
                            "durationMin" to mins,
                        )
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
                result.success(payload)
            } catch (e: Exception) {
                result.success(
                    mapOf(
                        "sdkAvailable" to true,
                        "granted" to false,
                        "steps" to 0,
                        "calories" to 0,
                        "workouts" to emptyList<Map<String, Any?>>(),
                        "message" to "Could not read Google Health Connect (${e.javaClass.simpleName}).",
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
                    result.success(
                        "Google Health Connect is not installed or unavailable on this phone. Install Health Connect from the Play Store to share steps and workouts with ENO."
                    )
                    return@launch
                }
                val client = HealthConnectClient.getOrCreate(activity)
                val granted = withContext(Dispatchers.IO) {
                    client.permissionController.getGrantedPermissions()
                }
                if (!granted.containsAll(healthPermissions)) {
                    val contract = PermissionController.createRequestPermissionResultContract()
                    val permIntent = contract.createIntent(activity, healthPermissions)
                    activity.startActivityForResult(permIntent, healthPermCode)
                    result.success(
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
                result.success(summary)
            } catch (e: Exception) {
                result.success("Could not read Google Health Connect right now (${e.javaClass.simpleName}).")
            }
        }
    }
}
