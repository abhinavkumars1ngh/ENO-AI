package local.eno.eno_mobile

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.CalendarContract
import android.provider.Settings
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.aggregate.AggregateMetric
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.ActiveCaloriesBurnedRecord
import androidx.health.connect.client.records.BasalBodyTemperatureRecord
import androidx.health.connect.client.records.BasalMetabolicRateRecord
import androidx.health.connect.client.records.BloodGlucoseRecord
import androidx.health.connect.client.records.BloodPressureRecord
import androidx.health.connect.client.records.BodyFatRecord
import androidx.health.connect.client.records.BodyTemperatureRecord
import androidx.health.connect.client.records.BodyWaterMassRecord
import androidx.health.connect.client.records.BoneMassRecord
import androidx.health.connect.client.records.CervicalMucusRecord
import androidx.health.connect.client.records.DistanceRecord
import androidx.health.connect.client.records.ElevationGainedRecord
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.FloorsClimbedRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.HeartRateVariabilityRmssdRecord
import androidx.health.connect.client.records.HeightRecord
import androidx.health.connect.client.records.HydrationRecord
import androidx.health.connect.client.records.IntermenstrualBleedingRecord
import androidx.health.connect.client.records.LeanBodyMassRecord
import androidx.health.connect.client.records.MenstruationFlowRecord
import androidx.health.connect.client.records.MenstruationPeriodRecord
import androidx.health.connect.client.records.NutritionRecord
import androidx.health.connect.client.records.OvulationTestRecord
import androidx.health.connect.client.records.OxygenSaturationRecord
import androidx.health.connect.client.records.RespiratoryRateRecord
import androidx.health.connect.client.records.RestingHeartRateRecord
import androidx.health.connect.client.records.SexualActivityRecord
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.records.TotalCaloriesBurnedRecord
import androidx.health.connect.client.records.Vo2MaxRecord
import androidx.health.connect.client.records.WeightRecord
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
import java.time.temporal.ChronoUnit
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.math.roundToInt

/**
 * Native Android Calendar (Google Calendar) and full Google Health Connect bridge
 * (Activity, Body Measurements, Cycle Tracking, Nutrition, Sleep, Vitals)
 * exposed to Flutter via MethodChannel("local.eno/android_tools").
 */
class EnoAndroidTools(private val activity: Activity) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val calendarManager = EnoCalendarManager(activity)
    private val calendarReadCode = 8401
    private val calendarWriteCode = 8402
    private val healthPermCode = 8403
    private val calendarSheetPermCode = 8404

    private var pendingCalendarRead: MethodChannel.Result? = null
    private var pendingCalendarWrite: Pair<MethodCall, MethodChannel.Result>? = null
    private var pendingLaunchTab: String? = null
    private var pendingLaunchEventId: Long? = null

    fun captureLaunchIntent(intent: Intent?) {
        val tab = intent?.getStringExtra("eno_open_tab")
        if (!tab.isNullOrBlank()) {
            pendingLaunchTab = tab
            val eid = intent.getLongExtra("eno_event_id", -1L)
            pendingLaunchEventId = if (eid > 0L) eid else null
        }
    }

    private val healthPermissions = setOf(
        // Activity
        HealthPermission.getReadPermission(StepsRecord::class),
        HealthPermission.getReadPermission(DistanceRecord::class),
        HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class),
        HealthPermission.getReadPermission(TotalCaloriesBurnedRecord::class),
        HealthPermission.getReadPermission(ExerciseSessionRecord::class),
        HealthPermission.getReadPermission(FloorsClimbedRecord::class),
        HealthPermission.getReadPermission(ElevationGainedRecord::class),
        HealthPermission.getReadPermission(Vo2MaxRecord::class),
        // Body measurements
        HealthPermission.getReadPermission(WeightRecord::class),
        HealthPermission.getReadPermission(HeightRecord::class),
        HealthPermission.getReadPermission(BodyFatRecord::class),
        HealthPermission.getReadPermission(LeanBodyMassRecord::class),
        HealthPermission.getReadPermission(BasalMetabolicRateRecord::class),
        HealthPermission.getReadPermission(BoneMassRecord::class),
        HealthPermission.getReadPermission(BodyWaterMassRecord::class),
        // Cycle tracking
        HealthPermission.getReadPermission(MenstruationFlowRecord::class),
        HealthPermission.getReadPermission(MenstruationPeriodRecord::class),
        HealthPermission.getReadPermission(OvulationTestRecord::class),
        HealthPermission.getReadPermission(IntermenstrualBleedingRecord::class),
        HealthPermission.getReadPermission(CervicalMucusRecord::class),
        HealthPermission.getReadPermission(SexualActivityRecord::class),
        // Nutrition & Hydration
        HealthPermission.getReadPermission(NutritionRecord::class),
        HealthPermission.getReadPermission(HydrationRecord::class),
        // Sleep
        HealthPermission.getReadPermission(SleepSessionRecord::class),
        // Vitals
        HealthPermission.getReadPermission(HeartRateRecord::class),
        HealthPermission.getReadPermission(RestingHeartRateRecord::class),
        HealthPermission.getReadPermission(HeartRateVariabilityRmssdRecord::class),
        HealthPermission.getReadPermission(BloodPressureRecord::class),
        HealthPermission.getReadPermission(BloodGlucoseRecord::class),
        HealthPermission.getReadPermission(OxygenSaturationRecord::class),
        HealthPermission.getReadPermission(RespiratoryRateRecord::class),
        HealthPermission.getReadPermission(BodyTemperatureRecord::class),
        HealthPermission.getReadPermission(BasalBodyTemperatureRecord::class),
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
                    "consumeLaunchTarget" -> {
                        val tab = pendingLaunchTab
                        val eid = pendingLaunchEventId
                        pendingLaunchTab = null
                        pendingLaunchEventId = null
                        safeSuccess(result, if (tab != null) mapOf("tab" to tab, "eventId" to eid) else null)
                    }
                    "listCalendars" -> {
                        scope.launch {
                            val data = withContext(Dispatchers.IO) {
                                mapOf(
                                    "calendars" to calendarManager.listCalendars().map { it.toMap() },
                                    "selectedCalendarId" to calendarManager.getSelectedCalendarId(),
                                )
                            }
                            safeSuccess(result, data)
                        }
                    }
                    "selectCalendar" -> {
                        val id = (call.argument<Number>("calendarId"))?.toLong() ?: -1L
                        scope.launch {
                            val res = withContext(Dispatchers.IO) { calendarManager.selectCalendar(id) }
                            EnoWidgetUpdater.refreshAllWidgets(activity)
                            safeSuccess(result, res)
                        }
                    }
                    "createCalendarEvent" -> {
                        scope.launch {
                            val res = withContext(Dispatchers.IO) {
                                calendarManager.createEvent(
                                    operationId = call.argument<String>("operationId"),
                                    title = call.argument<String>("title") ?: "ENO Event",
                                    startMillis = (call.argument<Number>("startMillis"))?.toLong()
                                        ?: (System.currentTimeMillis() + 3600_000L),
                                    endMillis = (call.argument<Number>("endMillis"))?.toLong()
                                        ?: (System.currentTimeMillis() + 5400_000L),
                                    location = call.argument<String>("location"),
                                    allDay = call.argument<Boolean>("allDay") ?: false,
                                    reminderMinutes = call.argument<Int>("reminderMinutes"),
                                    rrule = call.argument<String>("rrule"),
                                    explicitCalendarId = (call.argument<Number>("calendarId"))?.toLong(),
                                )
                            }
                            EnoWidgetUpdater.refreshAllWidgets(activity)
                            safeSuccess(result, res)
                        }
                    }
                    "updateCalendarEvent" -> {
                        scope.launch {
                            val res = withContext(Dispatchers.IO) {
                                calendarManager.updateEvent(
                                    operationId = call.argument<String>("operationId"),
                                    eventId = (call.argument<Number>("eventId"))?.toLong() ?: -1L,
                                    title = call.argument<String>("title"),
                                    startMillis = (call.argument<Number>("startMillis"))?.toLong(),
                                    endMillis = (call.argument<Number>("endMillis"))?.toLong(),
                                    location = call.argument<String>("location"),
                                    reminderMinutes = call.argument<Int>("reminderMinutes"),
                                )
                            }
                            EnoWidgetUpdater.refreshAllWidgets(activity)
                            safeSuccess(result, res)
                        }
                    }
                    "deleteCalendarEvent" -> {
                        scope.launch {
                            val res = withContext(Dispatchers.IO) {
                                calendarManager.deleteEvent(
                                    operationId = call.argument<String>("operationId"),
                                    eventId = (call.argument<Number>("eventId"))?.toLong() ?: -1L,
                                )
                            }
                            EnoWidgetUpdater.refreshAllWidgets(activity)
                            safeSuccess(result, res)
                        }
                    }
                    "openNativeCalendarEvent" -> {
                        val eid = (call.argument<Number>("eventId"))?.toLong()
                        val start = (call.argument<Number>("startMillis"))?.toLong()
                        safeSuccess(result, calendarManager.openEventInNativeApp(eid, start))
                    }
                    "getWidgetPreferences" -> {
                        scope.launch {
                            val prefs = withContext(Dispatchers.IO) { EnoWidgetState.getPreferences(activity) }
                            safeSuccess(result, prefs)
                        }
                    }
                    "saveWidgetPreferences" -> {
                        @Suppress("UNCHECKED_CAST")
                        val map = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                        scope.launch {
                            withContext(Dispatchers.IO) { EnoWidgetState.savePreferences(activity, map) }
                            EnoWidgetUpdater.schedulePeriodicRefresh(activity)
                            EnoWidgetUpdater.refreshAllWidgets(activity, force = true)
                            safeSuccess(result, true)
                        }
                    }
                    "refreshWidgets" -> {
                        EnoWidgetUpdater.refreshAllWidgets(activity, force = true)
                        safeSuccess(result, true)
                    }
                    "clearHealthCache" -> {
                        scope.launch {
                            withContext(Dispatchers.IO) { EnoWidgetState.clearHealthSnapshot(activity) }
                            EnoWidgetUpdater.refreshAllWidgets(activity, force = true)
                            safeSuccess(result, true)
                        }
                    }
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
            } catch (_: Throwable) {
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

        if (code == calendarSheetPermCode) return true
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
        val dayFmt = SimpleDateFormat("EEE, MMM d · 'All day'", Locale.getDefault())
        val events = mutableListOf<Map<String, Any?>>()

        var primaryError: String? = null
        try {
            val projection = arrayOf(
                CalendarContract.Instances.TITLE,
                CalendarContract.Instances.BEGIN,
                CalendarContract.Instances.END,
                CalendarContract.Instances.EVENT_LOCATION,
                CalendarContract.Instances.ALL_DAY,
            )
            CalendarContract.Instances.query(
                activity.contentResolver,
                projection,
                now,
                endLimit,
            )?.use { cursor ->
                while (cursor.moveToNext()) {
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
                    "${CalendarContract.Events.DTSTART} >= ? AND ${CalendarContract.Events.DTSTART} <= ?"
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

        if (events.isNotEmpty()) {
            val sorted = events
                .sortedBy { (it["startMillis"] as? Long) ?: 0L }
                .take(maxItems)
            return Pair(sorted, "")
        }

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
                    val (events, msg) = calendarManager.fetchEvents(daysAhead = 45L, maxItems = 100)
                    val cals = calendarManager.listCalendars().map { it.toMap() }
                    val selectedId = calendarManager.getSelectedCalendarId()
                    val ops = calendarManager.getOperationsList()
                    mapOf(
                        "granted" to true,
                        "events" to events,
                        "calendars" to cals,
                        "selectedCalendarId" to selectedId,
                        "operations" to ops,
                        "lastSyncedAt" to System.currentTimeMillis(),
                        "message" to msg,
                    )
                } catch (t: Throwable) {
                    mapOf(
                        "granted" to true,
                        "events" to emptyList<Map<String, Any?>>(),
                        "calendars" to emptyList<Map<String, Any?>>(),
                        "operations" to emptyList<Map<String, Any?>>(),
                        "message" to "Could not read calendar (${t.javaClass.simpleName}).",
                    )
                }
            }
            EnoWidgetUpdater.refreshAllWidgets(activity)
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

    private suspend fun collectFullHealthData(
        client: HealthConnectClient,
        granted: Set<String>,
    ): Map<String, Any?> {
        val zone = ZoneId.systemDefault()
        val now = Instant.now()
        val startOfDay = LocalDate.now(zone).atStartOfDay(zone).toInstant()
        val last24h = now.minus(24, ChronoUnit.HOURS)
        val last7d = now.minus(7, ChronoUnit.DAYS)
        val last30d = now.minus(30, ChronoUnit.DAYS)

        // 1. Activity (today)
        var steps = 0
        var calories = 0
        var activeCalories = 0
        var distanceKm = 0.0
        var floors = 0.0
        try {
            val metrics = mutableSetOf<AggregateMetric<*>>()
            if (granted.contains(HealthPermission.getReadPermission(StepsRecord::class))) {
                metrics.add(StepsRecord.COUNT_TOTAL)
            }
            if (granted.contains(HealthPermission.getReadPermission(TotalCaloriesBurnedRecord::class))) {
                metrics.add(TotalCaloriesBurnedRecord.ENERGY_TOTAL)
            }
            if (granted.contains(HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class))) {
                metrics.add(ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL)
            }
            if (granted.contains(HealthPermission.getReadPermission(DistanceRecord::class))) {
                metrics.add(DistanceRecord.DISTANCE_TOTAL)
            }
            if (granted.contains(HealthPermission.getReadPermission(FloorsClimbedRecord::class))) {
                metrics.add(FloorsClimbedRecord.FLOORS_CLIMBED_TOTAL)
            }
            if (metrics.isNotEmpty()) {
                val agg = client.aggregate(
                    AggregateRequest(
                        metrics = metrics,
                        timeRangeFilter = TimeRangeFilter.between(startOfDay, now),
                    )
                )
                steps = (agg[StepsRecord.COUNT_TOTAL] ?: 0L).toInt()
                calories = agg[TotalCaloriesBurnedRecord.ENERGY_TOTAL]?.inKilocalories?.roundToInt() ?: 0
                activeCalories = agg[ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL]?.inKilocalories?.roundToInt() ?: 0
                distanceKm = ((agg[DistanceRecord.DISTANCE_TOTAL]?.inKilometers ?: 0.0) * 100.0).roundToInt() / 100.0
                floors = ((agg[FloorsClimbedRecord.FLOORS_CLIMBED_TOTAL] ?: 0.0) * 10.0).roundToInt() / 10.0
            }
        } catch (_: Throwable) {}

        val fmt = SimpleDateFormat("h:mm a", Locale.getDefault())
        val workouts = mutableListOf<Map<String, Any?>>()
        if (granted.contains(HealthPermission.getReadPermission(ExerciseSessionRecord::class))) {
            try {
                val sessions = client.readRecords(
                    ReadRecordsRequest(
                        recordType = ExerciseSessionRecord::class,
                        timeRangeFilter = TimeRangeFilter.between(startOfDay, now),
                    )
                ).records
                for (rec in sessions) {
                    val mins = Duration.between(rec.startTime, rec.endTime).toMinutes().coerceAtLeast(1).toInt()
                    workouts.add(
                        mapOf(
                            "title" to (rec.title?.takeIf { it.isNotBlank() } ?: "Workout"),
                            "when" to fmt.format(Date.from(rec.startTime)),
                            "durationMin" to mins,
                        )
                    )
                }
            } catch (_: Throwable) {}
        }

        // 2. Sleep (last 24h)
        var sleepMinutes = 0
        if (granted.contains(HealthPermission.getReadPermission(SleepSessionRecord::class))) {
            try {
                val sleeps = client.readRecords(
                    ReadRecordsRequest(
                        recordType = SleepSessionRecord::class,
                        timeRangeFilter = TimeRangeFilter.between(last24h, now),
                    )
                ).records
                sleepMinutes = sleeps.sumOf { Duration.between(it.startTime, it.endTime).toMinutes().coerceAtLeast(0L) }.toInt()
            } catch (_: Throwable) {}
        }

        // 3. Vitals (latest 7d)
        var heartRateBpm: Int? = null
        var restingHrBpm: Int? = null
        var hrvMs: Int? = null
        var spo2Pct: Int? = null
        var bloodPressure: String? = null
        var bloodGlucoseMmol: Double? = null
        var respiratoryRate: Double? = null
        var bodyTempC: Double? = null

        if (granted.contains(HealthPermission.getReadPermission(HeartRateRecord::class))) {
            try {
                val recs = client.readRecords(ReadRecordsRequest(HeartRateRecord::class, TimeRangeFilter.between(last7d, now))).records
                val lastSample = recs.lastOrNull()?.samples?.lastOrNull()
                if (lastSample != null) heartRateBpm = lastSample.beatsPerMinute.toInt()
            } catch (_: Throwable) {}
        }
        if (granted.contains(HealthPermission.getReadPermission(RestingHeartRateRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(RestingHeartRateRecord::class, TimeRangeFilter.between(last7d, now))).records.lastOrNull()
                if (rec != null) restingHrBpm = rec.beatsPerMinute.toInt()
            } catch (_: Throwable) {}
        }
        if (granted.contains(HealthPermission.getReadPermission(HeartRateVariabilityRmssdRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(HeartRateVariabilityRmssdRecord::class, TimeRangeFilter.between(last7d, now))).records.lastOrNull()
                if (rec != null) hrvMs = rec.heartRateVariabilityMillis.roundToInt()
            } catch (_: Throwable) {}
        }
        if (granted.contains(HealthPermission.getReadPermission(OxygenSaturationRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(OxygenSaturationRecord::class, TimeRangeFilter.between(last7d, now))).records.lastOrNull()
                if (rec != null) spo2Pct = rec.percentage.value.roundToInt()
            } catch (_: Throwable) {}
        }
        if (granted.contains(HealthPermission.getReadPermission(BloodPressureRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(BloodPressureRecord::class, TimeRangeFilter.between(last7d, now))).records.lastOrNull()
                if (rec != null) {
                    bloodPressure = "${rec.systolic.inMillimetersOfMercury.roundToInt()}/${rec.diastolic.inMillimetersOfMercury.roundToInt()} mmHg"
                }
            } catch (_: Throwable) {}
        }
        if (granted.contains(HealthPermission.getReadPermission(BloodGlucoseRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(BloodGlucoseRecord::class, TimeRangeFilter.between(last7d, now))).records.lastOrNull()
                if (rec != null) bloodGlucoseMmol = (rec.level.inMillimolesPerLiter * 10.0).roundToInt() / 10.0
            } catch (_: Throwable) {}
        }
        if (granted.contains(HealthPermission.getReadPermission(RespiratoryRateRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(RespiratoryRateRecord::class, TimeRangeFilter.between(last7d, now))).records.lastOrNull()
                if (rec != null) respiratoryRate = (rec.rate * 10.0).roundToInt() / 10.0
            } catch (_: Throwable) {}
        }
        if (granted.contains(HealthPermission.getReadPermission(BodyTemperatureRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(BodyTemperatureRecord::class, TimeRangeFilter.between(last7d, now))).records.lastOrNull()
                if (rec != null) bodyTempC = (rec.temperature.inCelsius * 10.0).roundToInt() / 10.0
            } catch (_: Throwable) {}
        }

        // 4. Nutrition & Hydration (today)
        var waterMl = 0
        var intakeKcal = 0
        var proteinG = 0
        var carbsG = 0
        var fatG = 0
        if (granted.contains(HealthPermission.getReadPermission(HydrationRecord::class))) {
            try {
                val recs = client.readRecords(ReadRecordsRequest(HydrationRecord::class, TimeRangeFilter.between(startOfDay, now))).records
                waterMl = recs.sumOf { it.volume.inMilliliters }.roundToInt()
            } catch (_: Throwable) {}
        }
        if (granted.contains(HealthPermission.getReadPermission(NutritionRecord::class))) {
            try {
                val recs = client.readRecords(ReadRecordsRequest(NutritionRecord::class, TimeRangeFilter.between(startOfDay, now))).records
                intakeKcal = recs.sumOf { it.energy?.inKilocalories ?: 0.0 }.roundToInt()
                proteinG = recs.sumOf { it.protein?.inGrams ?: 0.0 }.roundToInt()
                carbsG = recs.sumOf { it.totalCarbohydrate?.inGrams ?: 0.0 }.roundToInt()
                fatG = recs.sumOf { it.totalFat?.inGrams ?: 0.0 }.roundToInt()
            } catch (_: Throwable) {}
        }

        // 5. Body Measurements (latest 30d)
        var weightKg: Double? = null
        var heightCm: Int? = null
        var bodyFatPct: Double? = null
        if (granted.contains(HealthPermission.getReadPermission(WeightRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(WeightRecord::class, TimeRangeFilter.between(last30d, now))).records.lastOrNull()
                if (rec != null) weightKg = (rec.weight.inKilograms * 10.0).roundToInt() / 10.0
            } catch (_: Throwable) {}
        }
        if (granted.contains(HealthPermission.getReadPermission(HeightRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(HeightRecord::class, TimeRangeFilter.between(last30d, now))).records.lastOrNull()
                if (rec != null) heightCm = (rec.height.inMeters * 100.0).roundToInt()
            } catch (_: Throwable) {}
        }
        if (granted.contains(HealthPermission.getReadPermission(BodyFatRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(BodyFatRecord::class, TimeRangeFilter.between(last30d, now))).records.lastOrNull()
                if (rec != null) bodyFatPct = (rec.percentage.value * 10.0).roundToInt() / 10.0
            } catch (_: Throwable) {}
        }

        // 6. Cycle Tracking (latest 30d)
        var cycleNote: String? = null
        if (granted.contains(HealthPermission.getReadPermission(MenstruationPeriodRecord::class))) {
            try {
                val rec = client.readRecords(ReadRecordsRequest(MenstruationPeriodRecord::class, TimeRangeFilter.between(last30d, now))).records.lastOrNull()
                if (rec != null) {
                    val dFmt = SimpleDateFormat("MMM d", Locale.getDefault())
                    cycleNote = "Last logged period: ${dFmt.format(Date.from(rec.startTime))} – ${dFmt.format(Date.from(rec.endTime))}"
                }
            } catch (_: Throwable) {}
        }

        // Build concise LLM-friendly summary covering every populated category
        val parts = mutableListOf<String>()
        val actParts = mutableListOf("$steps steps")
        if (distanceKm > 0) actParts.add("$distanceKm km")
        if (calories > 0) actParts.add("$calories kcal burned")
        else if (activeCalories > 0) actParts.add("$activeCalories active kcal")
        if (floors > 0) actParts.add("$floors floors")
        actParts.add("${workouts.size} workout(s)")
        parts.add("Activity (today): ${actParts.joinToString(", ")}")

        if (sleepMinutes > 0) {
            parts.add("Sleep (last 24h): ${sleepMinutes / 60}h ${sleepMinutes % 60}m")
        }

        val vitalParts = mutableListOf<String>()
        if (heartRateBpm != null) vitalParts.add("HR $heartRateBpm bpm")
        if (restingHrBpm != null) vitalParts.add("Resting HR $restingHrBpm bpm")
        if (hrvMs != null) vitalParts.add("HRV $hrvMs ms")
        if (spo2Pct != null) vitalParts.add("SpO2 $spo2Pct%")
        if (bloodPressure != null) vitalParts.add("BP $bloodPressure")
        if (bloodGlucoseMmol != null) vitalParts.add("Glucose $bloodGlucoseMmol mmol/L")
        if (respiratoryRate != null) vitalParts.add("Resp $respiratoryRate/min")
        if (bodyTempC != null) vitalParts.add("Temp $bodyTempC°C")
        if (vitalParts.isNotEmpty()) parts.add("Vitals: ${vitalParts.joinToString(", ")}")

        val nutParts = mutableListOf<String>()
        if (waterMl > 0) nutParts.add("Water $waterMl mL")
        if (intakeKcal > 0) nutParts.add("$intakeKcal kcal intake (${proteinG}g P / ${carbsG}g C / ${fatG}g F)")
        if (nutParts.isNotEmpty()) parts.add("Nutrition (today): ${nutParts.joinToString(", ")}")

        val bodyParts = mutableListOf<String>()
        if (weightKg != null) bodyParts.add("Weight $weightKg kg")
        if (heightCm != null) bodyParts.add("Height $heightCm cm")
        if (bodyFatPct != null) bodyParts.add("Body fat $bodyFatPct%")
        if (bodyParts.isNotEmpty()) parts.add("Body: ${bodyParts.joinToString(", ")}")

        if (cycleNote != null) parts.add("Cycle: $cycleNote")

        return mapOf(
            "sdkAvailable" to true,
            "granted" to true,
            "grantedCount" to granted.size,
            "steps" to steps,
            "calories" to if (calories > 0) calories else activeCalories,
            "distanceKm" to distanceKm,
            "floors" to floors,
            "sleepMinutes" to sleepMinutes,
            "heartRateBpm" to heartRateBpm,
            "restingHrBpm" to restingHrBpm,
            "hrvMs" to hrvMs,
            "spo2Pct" to spo2Pct,
            "bloodPressure" to bloodPressure,
            "bloodGlucoseMmol" to bloodGlucoseMmol,
            "respiratoryRate" to respiratoryRate,
            "bodyTempC" to bodyTempC,
            "waterMl" to waterMl,
            "intakeKcal" to intakeKcal,
            "proteinG" to proteinG,
            "carbsG" to carbsG,
            "fatG" to fatG,
            "weightKg" to weightKg,
            "heightCm" to heightCm,
            "bodyFatPct" to bodyFatPct,
            "cycleNote" to cycleNote,
            "workouts" to workouts,
            "summaryText" to "Google Health Connect:\n- " + parts.joinToString("\n- "),
            "message" to "",
        )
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
                if (granted.isEmpty()) {
                    safeSuccess(
                        result,
                        mapOf(
                            "sdkAvailable" to true,
                            "granted" to false,
                            "steps" to 0,
                            "calories" to 0,
                            "workouts" to emptyList<Map<String, Any?>>(),
                            "message" to "Tap Connect Google Health (or Open Health Settings) to allow Activity, Sleep, Vitals, Nutrition, Body, and Cycle data for ENO AI, then tap Refresh.",
                        )
                    )
                    return@launch
                }
                val payload = withContext(Dispatchers.IO) {
                    collectFullHealthData(client, granted)
                }
                EnoWidgetState.saveHealthSnapshot(activity, payload)
                EnoWidgetUpdater.refreshAllWidgets(activity)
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
                        "Google Health Connect is not installed or unavailable on this phone. Install Health Connect from the Play Store to share health data with ENO."
                    )
                    return@launch
                }
                val client = HealthConnectClient.getOrCreate(activity)
                val granted = withContext(Dispatchers.IO) {
                    client.permissionController.getGrantedPermissions()
                }
                if (granted.isEmpty()) {
                    openHealthSettingsIntent()
                    safeSuccess(
                        result,
                        "Opened Google Health Connect permissions. Allow the health categories you want to share with ENO AI, then ask again."
                    )
                    return@launch
                }
                val data = withContext(Dispatchers.IO) {
                    collectFullHealthData(client, granted)
                }
                safeSuccess(result, data["summaryText"] as? String ?: "Google Health Connect data unavailable.")
            } catch (t: Throwable) {
                safeSuccess(result, "Could not read Google Health Connect right now (${t.javaClass.simpleName}).")
            }
        }
    }
}
