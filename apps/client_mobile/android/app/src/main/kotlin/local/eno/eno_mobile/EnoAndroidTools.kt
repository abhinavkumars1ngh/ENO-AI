package local.eno.eno_mobile

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.Context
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
import androidx.health.connect.client.records.metadata.DataOrigin
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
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
    private val bleManager = EnoBleFitnessManager.getInstance(activity)
    private val xiaomiClient = EnoXiaomiCloudClient.getInstance(activity)
    private val calendarReadCode = 8401
    private val calendarWriteCode = 8402
    private val healthPermCode = 8403
    private val calendarSheetPermCode = 8404
    private val blePermCode = 8405
    private val xiaomiVerifyCode = 8406

    private var pendingCalendarRead: MethodChannel.Result? = null
    private var pendingCalendarWrite: Pair<MethodCall, MethodChannel.Result>? = null
    private var pendingBlePermResult: MethodChannel.Result? = null
    private var pendingXiaomiVerify: PendingXiaomiVerify? = null

    private data class PendingXiaomiVerify(
        val username: String,
        val password: String,
        val region: String,
        val result: MethodChannel.Result,
    )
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
                    "getHealthHistory" -> {
                        val days = (call.argument<Number>("days"))?.toInt() ?: 7
                        handleGetHealthHistory(days.coerceIn(1, 180), result)
                    }
                    "setHealthSource" -> {
                        val pkg = (call.argument<String>("packageName") ?: "").trim()
                        scope.launch {
                            withContext(Dispatchers.IO) {
                                activity.getSharedPreferences("eno_health_prefs", Context.MODE_PRIVATE)
                                    .edit()
                                    .putString("selected_source_pkg", pkg)
                                    .apply()
                            }
                            safeSuccess(result, true)
                        }
                    }
                    "requestHealthPermissions" -> handleRequestHealthPermissions(result)
                    "openHealthSettings" -> safeSuccess(result, openHealthSettingsIntent())
                    "openAppSettings" -> {
                        openAppSettingsIntent()
                        safeSuccess(result, true)
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url")?.trim().orEmpty()
                        val ok = if (url.startsWith("http://") || url.startsWith("https://")) {
                            try {
                                activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                                true
                            } catch (_: Throwable) {
                                false
                            }
                        } else false
                        safeSuccess(result, ok)
                    }
                    // Direct BLE Fitness Band methods
                    "bleGetStatus" -> safeSuccess(result, bleManager.getSnapshot())
                    "bleGetDetailedHistory" -> safeSuccess(result, bleManager.getStoredHistoryDays())
                    "bleRequestPermissions" -> {
                        if (bleManager.hasPermissions()) {
                            safeSuccess(result, true)
                        } else {
                            pendingBlePermResult?.let { safeSuccess(it, false) }
                            pendingBlePermResult = result
                            try {
                                activity.requestPermissions(bleManager.requiredPermissions(), blePermCode)
                            } catch (_: Throwable) {
                                pendingBlePermResult = null
                                safeSuccess(result, false)
                            }
                        }
                    }
                    "bleScanDevices" -> {
                        val ms = (call.argument<Number>("durationMs"))?.toLong() ?: 5000L
                        bleManager.scanDevices(durationMs = ms.coerceIn(2000L, 10000L)) { res ->
                            safeSuccess(result, res)
                        }
                    }
                    "bleConnect" -> {
                        val addr = call.argument<String>("address") ?: ""
                        val name = call.argument<String>("name")
                        val key = call.argument<String>("authKey")
                        val prefs = activity.getSharedPreferences("eno_health_prefs", Context.MODE_PRIVATE)
                        if (prefs.getString("selected_source_pkg", "") == "eno:xiaomi_cloud" && !xiaomiClient.isConnected()) {
                            prefs.edit().putString("selected_source_pkg", "").apply()
                        }
                        safeSuccess(result, bleManager.connect(addr, name, key))
                    }
                    "bleSaveAuthKey" -> {
                        val key = call.argument<String>("authKey") ?: ""
                        safeSuccess(result, bleManager.saveAuthKey(key))
                    }
                    "blePairNewKey" -> {
                        safeSuccess(result, bleManager.pairNewAuthKey())
                    }
                    "xiaomiFetchAuthKey" -> {
                        scope.launch {
                            val res = withContext(Dispatchers.IO) {
                                xiaomiClient.fetchBandAuthKeys()
                            }
                            val extracted = (res["authKey"] as? String)?.trim().orEmpty()
                            if (extracted.length == 32) {
                                bleManager.saveAuthKey(extracted)
                            }
                            safeSuccess(result, res)
                        }
                    }
                    "getIslandPosition" -> {
                        safeSuccess(result, EnoFloatingOverlayService.getSavedPosition(activity))
                    }
                    "setIslandPosition" -> {
                        val useCustom = call.argument<Boolean>("useCustom") ?: true
                        val xDp = (call.argument<Number>("offsetXDp") ?: 0.0).toFloat()
                        val yDp = (call.argument<Number>("offsetYDp") ?: 10.0).toFloat()
                        EnoFloatingOverlayService.savePosition(activity, useCustom, xDp, yDp)
                        safeSuccess(result, EnoFloatingOverlayService.getSavedPosition(activity))
                    }
                    "getLiveAlertStatus" -> {
                        safeSuccess(result, EnoLiveAlertManager.getStatus(activity))
                    }
                    "setIslandMode" -> {
                        val mode = call.argument<String>("mode") ?: EnoLiveAlertManager.MODE_CUSTOM_OVERLAY
                        EnoLiveAlertManager.setPreferredMode(activity, mode)
                        if (mode == EnoLiveAlertManager.MODE_CUSTOM_OVERLAY) {
                            EnoLiveAlertManager.dismissCapsuleOnly(activity)
                        }
                        safeSuccess(result, EnoLiveAlertManager.getStatus(activity))
                    }
                    "startLiveAlert" -> {
                        val status = call.argument<String>("status")
                        val body = call.argument<String>("body")
                        safeSuccess(
                            result,
                            EnoLiveAlertManager.startOrUpdate(
                                activity,
                                status = status,
                                body = body,
                            ),
                        )
                    }
                    "stopLiveAlert" -> {
                        EnoLiveAlertManager.dismissCapsuleOnly(activity)
                        safeSuccess(result, EnoLiveAlertManager.getStatus(activity))
                    }
                    "openLiveAlertSettings" -> {
                        EnoLiveAlertManager.openPromotionSettings(activity)
                        safeSuccess(result, true)
                    }
                    "syncNativeAssistantConfig" -> {
                        EnoLiveAlertManager.saveAssistantConfig(
                            context = activity,
                            engineMode = call.argument<String>("engineMode") ?: "cloud",
                            cloudProvider = call.argument<String>("cloudProvider") ?: "modeluxai",
                            cloudKey = call.argument<String>("cloudKey") ?: "",
                            cloudModel = call.argument<String>("cloudModel") ?: "",
                            persona = call.argument<String>("persona") ?: "Lewis",
                            responseMode = call.argument<String>("responseMode") ?: "Normal",
                        )
                        safeSuccess(result, true)
                    }
                    "bleRefresh" -> safeSuccess(result, bleManager.refreshNow())
                    "bleTriggerHr" -> safeSuccess(result, bleManager.triggerHeartRateNow())
                    "bleSyncHistory" -> {
                        val days = (call.argument<Number>("days"))?.toInt() ?: 14
                        safeSuccess(result, bleManager.syncBandHistory(days))
                    }
                    "bleDisconnect" -> {
                        val forget = call.argument<Boolean>("forget") ?: false
                        bleManager.disconnect(forget)
                        val prefs = activity.getSharedPreferences("eno_health_prefs", Context.MODE_PRIVATE)
                        if (prefs.getString("selected_source_pkg", "") == "eno:ble") {
                            prefs.edit().putString("selected_source_pkg", "").apply()
                        }
                        safeSuccess(result, true)
                    }
                    // Xiaomi Cloud (Mi Fitness) methods
                    "xiaomiGetStatus" -> safeSuccess(result, xiaomiClient.getStatus())
                    "xiaomiLogin" -> {
                        val user = call.argument<String>("username") ?: ""
                        val pass = call.argument<String>("password") ?: ""
                        val region = call.argument<String>("region") ?: "sg"
                        scope.launch {
                            val res = withContext(Dispatchers.IO) {
                                xiaomiClient.login(user, pass, region)
                            }
                            safeSuccess(result, res)
                        }
                    }
                    "xiaomiVerifyInApp" -> {
                        val url = call.argument<String>("url") ?: ""
                        val user = call.argument<String>("username") ?: ""
                        val pass = call.argument<String>("password") ?: ""
                        val region = call.argument<String>("region") ?: "sg"
                        pendingXiaomiVerify?.let {
                            safeSuccess(it.result, mapOf("ok" to false, "message" to "Verification superseded."))
                        }
                        pendingXiaomiVerify = PendingXiaomiVerify(user, pass, region, result)
                        try {
                            val intent = Intent(activity, EnoXiaomiVerifyActivity::class.java).apply {
                                putExtra(EnoXiaomiVerifyActivity.EXTRA_URL, url)
                                putExtra(EnoXiaomiVerifyActivity.EXTRA_DEVICE_ID, xiaomiClient.getOrCreateDeviceId())
                                putExtra(EnoXiaomiVerifyActivity.EXTRA_COOKIES, xiaomiClient.getLastAuthCookieHeader())
                            }
                            @Suppress("DEPRECATION")
                            activity.startActivityForResult(intent, xiaomiVerifyCode)
                        } catch (t: Throwable) {
                            pendingXiaomiVerify = null
                            safeSuccess(result, mapOf("ok" to false, "message" to "Could not open 2FA screen: ${t.message}"))
                        }
                    }
                    "xiaomiConnectToken" -> {
                        val uid = call.argument<String>("userId") ?: ""
                        val tok = call.argument<String>("serviceToken") ?: ""
                        val sec = call.argument<String>("ssecurity") ?: ""
                        val region = call.argument<String>("region") ?: "sg"
                        scope.launch {
                            val res = withContext(Dispatchers.IO) {
                                xiaomiClient.connectWithToken(uid, tok, sec, region)
                            }
                            safeSuccess(result, res)
                        }
                    }
                    "xiaomiSync" -> {
                        scope.launch {
                            val res = withContext(Dispatchers.IO) { xiaomiClient.syncToday() }
                            safeSuccess(result, res)
                        }
                    }
                    "xiaomiDisconnect" -> {
                        xiaomiClient.disconnect()
                        val prefs = activity.getSharedPreferences("eno_health_prefs", Context.MODE_PRIVATE)
                        if (prefs.getString("selected_source_pkg", "") == "eno:xiaomi_cloud") {
                            prefs.edit().putString("selected_source_pkg", "").apply()
                        }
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
        if (code == blePermCode) {
            val res = pendingBlePermResult
            pendingBlePermResult = null
            if (res != null) safeSuccess(res, bleManager.hasPermissions())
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

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != xiaomiVerifyCode) return false
        val pending = pendingXiaomiVerify ?: return true
        pendingXiaomiVerify = null
        val cookies = data?.getStringExtra(EnoXiaomiVerifyActivity.RESULT_COOKIES).orEmpty()
        val stsCookies = data?.getStringExtra(EnoXiaomiVerifyActivity.RESULT_STS_COOKIES).orEmpty()
        if (resultCode != Activity.RESULT_OK && cookies.isBlank() && stsCookies.isBlank()) {
            safeSuccess(pending.result, mapOf("ok" to false, "message" to "2FA verification cancelled."))
            return true
        }
        scope.launch {
            val res = withContext(Dispatchers.IO) {
                xiaomiClient.completeLoginWithWebCookies(
                    cookieHeader = cookies,
                    stsCookieHeader = stsCookies,
                    username = pending.username,
                    password = pending.password,
                    region = pending.region,
                )
            }
            safeSuccess(pending.result, res)
        }
        return true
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

    private fun friendlyHealthSource(pkg: String): String = when {
        pkg.contains("mi.health", ignoreCase = true) ||
            pkg.contains("xiaomi.wearable", ignoreCase = true) ||
            pkg.contains("xiaomi.hm.health", ignoreCase = true) -> "Mi Fitness"
        pkg.contains("shealth", ignoreCase = true) -> "Samsung Health"
        pkg.contains("apps.fitness", ignoreCase = true) -> "Google Fit"
        pkg.contains("healthsync", ignoreCase = true) -> "Health Sync"
        pkg.contains("fitbit", ignoreCase = true) -> "Fitbit"
        pkg.contains("garmin", ignoreCase = true) -> "Garmin Connect"
        pkg.contains("zepp", ignoreCase = true) || pkg.contains("huami", ignoreCase = true) -> "Zepp"
        else -> pkg.substringAfterLast('.').replaceFirstChar { it.uppercase() }
    }

    private fun getSelectedHealthSourcePackage(): String {
        return activity.getSharedPreferences("eno_health_prefs", Context.MODE_PRIVATE)
            .getString("selected_source_pkg", "")
            ?.trim()
            ?: ""
    }

    private fun buildAvailableHealthSources(seenPackages: Set<String>): List<Map<String, String>> {
        val known = listOf(
            "com.xiaomi.wearable" to "Mi Fitness",
            "com.mi.health" to "Mi Fitness",
            "com.sec.android.app.shealth" to "Samsung Health",
            "com.google.android.apps.fitness" to "Google Fit",
            "nl.appyhapps.healthsync" to "Health Sync",
            "com.fitbit.FitbitMobile" to "Fitbit",
            "com.garmin.android.apps.connectmobile" to "Garmin Connect",
            "com.huami.watch.hmwatchmanager" to "Zepp",
        )
        val pm = activity.packageManager
        val out = mutableListOf<Map<String, String>>(
            mapOf("packageName" to "", "label" to "All (Auto)")
        )
        val addedPkgs = mutableSetOf<String>("")
        val addedLabels = mutableSetOf<String>("All (Auto)")

        fun isInstalled(pkg: String): Boolean = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(pkg, 0)
            }
            true
        } catch (_: Throwable) {
            false
        }

        for ((pkg, label) in known) {
            if ((seenPackages.contains(pkg) || isInstalled(pkg)) && addedPkgs.add(pkg)) {
                val display = if (addedLabels.add(label)) label else "$label ($pkg)"
                out.add(mapOf("packageName" to pkg, "label" to display))
            }
        }
        for (pkg in seenPackages) {
            if (addedPkgs.add(pkg)) {
                out.add(mapOf("packageName" to pkg, "label" to friendlyHealthSource(pkg)))
            }
        }
        val selected = getSelectedHealthSourcePackage()
        if (selected.isNotEmpty() && addedPkgs.add(selected)) {
            out.add(mapOf("packageName" to selected, "label" to friendlyHealthSource(selected)))
        }
        return out
    }

    private suspend fun collectFullHealthData(
        client: HealthConnectClient,
        granted: Set<String>,
    ): Map<String, Any?> {
        val zone = ZoneId.systemDefault()
        val now = Instant.now()
        val startOfDay = LocalDate.now(zone).atStartOfDay(zone).toInstant()
        val last36h = now.minus(36, ChronoUnit.HOURS)
        val last7d = now.minus(7, ChronoUnit.DAYS)
        val last30d = now.minus(30, ChronoUnit.DAYS)
        val selectedPkg = getSelectedHealthSourcePackage()
        val originFilter: Set<DataOrigin> = if (selectedPkg.isNotEmpty()) {
            setOf(DataOrigin(selectedPkg))
        } else {
            emptySet()
        }
        val t0 = System.currentTimeMillis()
        val sources = java.util.Collections.synchronizedSet(linkedSetOf<String>())
        val seenPackages = java.util.Collections.synchronizedSet(linkedSetOf<String>())
        val fmt = SimpleDateFormat("h:mm a", Locale.getDefault())

        fun recordOrigin(pkg: String) {
            if (pkg.isNotBlank()) {
                seenPackages.add(pkg)
                sources.add(friendlyHealthSource(pkg))
            }
        }

        // Run all independent Health Connect IPC queries in parallel (cuts load time ~5-8x).
        var steps = 0
        var calories = 0
        var activeCalories = 0
        var distanceKm = 0.0
        var floors = 0.0
        val workouts = mutableListOf<Map<String, Any?>>()
        var sleepMinutes = 0
        var sleepDetail: String? = null
        var heartRateBpm: Int? = null
        var heartRateAt: String? = null
        var heartRateMin: Int? = null
        var heartRateMax: Int? = null
        var heartRateAvg: Int? = null
        var restingHrBpm: Int? = null
        var hrvMs: Int? = null
        var spo2Pct: Int? = null
        var bloodPressure: String? = null
        var bloodGlucoseMmol: Double? = null
        var respiratoryRate: Double? = null
        var bodyTempC: Double? = null
        var waterMl = 0
        var intakeKcal = 0
        var proteinG = 0
        var carbsG = 0
        var fatG = 0
        var weightKg: Double? = null
        var heightCm: Int? = null
        var bodyFatPct: Double? = null
        var cycleNote: String? = null

        coroutineScope {
            val activityJob = async {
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
                                dataOriginFilter = originFilter,
                            )
                        )
                        steps = (agg[StepsRecord.COUNT_TOTAL] ?: 0L).toInt()
                        calories = agg[TotalCaloriesBurnedRecord.ENERGY_TOTAL]?.inKilocalories?.roundToInt() ?: 0
                        activeCalories = agg[ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL]?.inKilocalories?.roundToInt() ?: 0
                        distanceKm = ((agg[DistanceRecord.DISTANCE_TOTAL]?.inKilometers ?: 0.0) * 100.0).roundToInt() / 100.0
                        floors = ((agg[FloorsClimbedRecord.FLOORS_CLIMBED_TOTAL] ?: 0.0) * 10.0).roundToInt() / 10.0
                        agg.dataOrigins.forEach { recordOrigin(it.packageName) }
                    }
                } catch (t: Throwable) {
                    android.util.Log.w("ENO_HEALTH", "Activity aggregate failed: ${t.message}")
                }
            }

            val workoutsJob = async {
                if (granted.contains(HealthPermission.getReadPermission(ExerciseSessionRecord::class))) {
                    try {
                        val sessions = client.readRecords(
                            ReadRecordsRequest(
                                recordType = ExerciseSessionRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(startOfDay, now),
                                dataOriginFilter = originFilter,
                                ascendingOrder = false,
                                pageSize = 30,
                            )
                        ).records
                        val localFmt = SimpleDateFormat("h:mm a", Locale.getDefault())
                        for (rec in sessions) {
                            recordOrigin(rec.metadata.dataOrigin.packageName)
                            val mins = Duration.between(rec.startTime, rec.endTime).toMinutes().coerceAtLeast(1).toInt()
                            synchronized(workouts) {
                                workouts.add(
                                    mapOf(
                                        "title" to (rec.title?.takeIf { it.isNotBlank() } ?: "Workout"),
                                        "when" to localFmt.format(Date.from(rec.startTime)),
                                        "durationMin" to mins,
                                    )
                                )
                            }
                        }
                    } catch (t: Throwable) {
                        android.util.Log.w("ENO_HEALTH", "Workouts read failed: ${t.message}")
                    }
                }
            }

            val sleepJob = async {
                if (granted.contains(HealthPermission.getReadPermission(SleepSessionRecord::class))) {
                    try {
                        val todayDate = LocalDate.now(zone)
                        val sleeps = client.readRecords(
                            ReadRecordsRequest(
                                recordType = SleepSessionRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(last36h, now),
                                dataOriginFilter = originFilter,
                                ascendingOrder = false,
                                pageSize = 10,
                            )
                        ).records.filter { it.endTime.atZone(zone).toLocalDate() == todayDate }
                        for (s in sleeps) recordOrigin(s.metadata.dataOrigin.packageName)
                        val latestSleep = sleeps.firstOrNull()
                        if (latestSleep != null) {
                            sleepMinutes = Duration.between(latestSleep.startTime, latestSleep.endTime)
                                .toMinutes().coerceAtLeast(0L).toInt()
                        } else {
                            sleepMinutes = 0
                        }
                        if (latestSleep != null && latestSleep.stages.isNotEmpty()) {
                            var deepMin = 0L
                            var remMin = 0L
                            var lightMin = 0L
                            for (st in latestSleep.stages) {
                                val m = Duration.between(st.startTime, st.endTime).toMinutes().coerceAtLeast(0L)
                                when (st.stage) {
                                    SleepSessionRecord.STAGE_TYPE_DEEP -> deepMin += m
                                    SleepSessionRecord.STAGE_TYPE_REM -> remMin += m
                                    SleepSessionRecord.STAGE_TYPE_LIGHT -> lightMin += m
                                }
                            }
                            val stageBits = mutableListOf<String>()
                            if (deepMin > 0) stageBits.add("Deep ${deepMin}m")
                            if (remMin > 0) stageBits.add("REM ${remMin}m")
                            if (lightMin > 0) stageBits.add("Light ${lightMin}m")
                            if (stageBits.isNotEmpty()) sleepDetail = stageBits.joinToString(" · ")
                        }
                    } catch (t: Throwable) {
                        android.util.Log.w("ENO_HEALTH", "Sleep read failed: ${t.message}")
                    }
                }
            }

            val hrJob = async {
                if (granted.contains(HealthPermission.getReadPermission(HeartRateRecord::class))) {
                    try {
                        val hrAgg = client.aggregate(
                            AggregateRequest(
                                metrics = setOf(
                                    HeartRateRecord.BPM_MIN,
                                    HeartRateRecord.BPM_MAX,
                                    HeartRateRecord.BPM_AVG,
                                ),
                                timeRangeFilter = TimeRangeFilter.between(startOfDay, now),
                                dataOriginFilter = originFilter,
                            )
                        )
                        heartRateMin = hrAgg[HeartRateRecord.BPM_MIN]?.toInt()
                        heartRateMax = hrAgg[HeartRateRecord.BPM_MAX]?.toInt()
                        heartRateAvg = hrAgg[HeartRateRecord.BPM_AVG]?.toInt()
                        hrAgg.dataOrigins.forEach { recordOrigin(it.packageName) }

                        val recs = client.readRecords(
                            ReadRecordsRequest(
                                recordType = HeartRateRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(last7d, now),
                                dataOriginFilter = originFilter,
                                ascendingOrder = false,
                                pageSize = 50,
                            )
                        ).records
                        var newestSample: HeartRateRecord.Sample? = null
                        for (r in recs) {
                            recordOrigin(r.metadata.dataOrigin.packageName)
                            val candidate = r.samples.maxByOrNull { it.time }
                            if (candidate != null && (newestSample == null || candidate.time.isAfter(newestSample.time))) {
                                newestSample = candidate
                            }
                        }
                        if (newestSample != null) {
                            heartRateBpm = newestSample.beatsPerMinute.toInt()
                            heartRateAt = SimpleDateFormat("h:mm a", Locale.getDefault()).format(Date.from(newestSample.time))
                        } else if (heartRateAvg != null) {
                            heartRateBpm = heartRateAvg
                        }
                    } catch (t: Throwable) {
                        android.util.Log.w("ENO_HEALTH", "HeartRate read failed: ${t.message}")
                    }
                }
            }

            val vitalsJob = async {
                if (granted.contains(HealthPermission.getReadPermission(RestingHeartRateRecord::class))) {
                    try {
                        val rec = client.readRecords(
                            ReadRecordsRequest(RestingHeartRateRecord::class, TimeRangeFilter.between(last7d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)
                        ).records.firstOrNull()
                        if (rec != null) {
                            recordOrigin(rec.metadata.dataOrigin.packageName)
                            restingHrBpm = rec.beatsPerMinute.toInt()
                        }
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(HeartRateVariabilityRmssdRecord::class))) {
                    try {
                        val rec = client.readRecords(
                            ReadRecordsRequest(HeartRateVariabilityRmssdRecord::class, TimeRangeFilter.between(last7d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)
                        ).records.firstOrNull()
                        if (rec != null) {
                            recordOrigin(rec.metadata.dataOrigin.packageName)
                            hrvMs = rec.heartRateVariabilityMillis.roundToInt()
                        }
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(OxygenSaturationRecord::class))) {
                    try {
                        val rec = client.readRecords(
                            ReadRecordsRequest(OxygenSaturationRecord::class, TimeRangeFilter.between(last7d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)
                        ).records.firstOrNull()
                        if (rec != null) {
                            recordOrigin(rec.metadata.dataOrigin.packageName)
                            spo2Pct = rec.percentage.value.roundToInt()
                        }
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(BloodPressureRecord::class))) {
                    try {
                        val rec = client.readRecords(
                            ReadRecordsRequest(BloodPressureRecord::class, TimeRangeFilter.between(last7d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)
                        ).records.firstOrNull()
                        if (rec != null) {
                            recordOrigin(rec.metadata.dataOrigin.packageName)
                            bloodPressure = "${rec.systolic.inMillimetersOfMercury.roundToInt()}/${rec.diastolic.inMillimetersOfMercury.roundToInt()} mmHg"
                        }
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(BloodGlucoseRecord::class))) {
                    try {
                        val rec = client.readRecords(
                            ReadRecordsRequest(BloodGlucoseRecord::class, TimeRangeFilter.between(last7d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)
                        ).records.firstOrNull()
                        if (rec != null) {
                            recordOrigin(rec.metadata.dataOrigin.packageName)
                            bloodGlucoseMmol = (rec.level.inMillimolesPerLiter * 10.0).roundToInt() / 10.0
                        }
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(RespiratoryRateRecord::class))) {
                    try {
                        val rec = client.readRecords(
                            ReadRecordsRequest(RespiratoryRateRecord::class, TimeRangeFilter.between(last7d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)
                        ).records.firstOrNull()
                        if (rec != null) {
                            recordOrigin(rec.metadata.dataOrigin.packageName)
                            respiratoryRate = (rec.rate * 10.0).roundToInt() / 10.0
                        }
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(BodyTemperatureRecord::class))) {
                    try {
                        val rec = client.readRecords(
                            ReadRecordsRequest(BodyTemperatureRecord::class, TimeRangeFilter.between(last7d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)
                        ).records.firstOrNull()
                        if (rec != null) {
                            recordOrigin(rec.metadata.dataOrigin.packageName)
                            bodyTempC = (rec.temperature.inCelsius * 10.0).roundToInt() / 10.0
                        }
                    } catch (_: Throwable) {}
                }
            }

            val bodyAndNutritionJob = async {
                if (granted.contains(HealthPermission.getReadPermission(HydrationRecord::class))) {
                    try {
                        val recs = client.readRecords(ReadRecordsRequest(HydrationRecord::class, TimeRangeFilter.between(startOfDay, now), dataOriginFilter = originFilter)).records
                        waterMl = recs.sumOf { it.volume.inMilliliters }.roundToInt()
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(NutritionRecord::class))) {
                    try {
                        val recs = client.readRecords(ReadRecordsRequest(NutritionRecord::class, TimeRangeFilter.between(startOfDay, now), dataOriginFilter = originFilter)).records
                        intakeKcal = recs.sumOf { it.energy?.inKilocalories ?: 0.0 }.roundToInt()
                        proteinG = recs.sumOf { it.protein?.inGrams ?: 0.0 }.roundToInt()
                        carbsG = recs.sumOf { it.totalCarbohydrate?.inGrams ?: 0.0 }.roundToInt()
                        fatG = recs.sumOf { it.totalFat?.inGrams ?: 0.0 }.roundToInt()
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(WeightRecord::class))) {
                    try {
                        val rec = client.readRecords(ReadRecordsRequest(WeightRecord::class, TimeRangeFilter.between(last30d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)).records.firstOrNull()
                        if (rec != null) weightKg = (rec.weight.inKilograms * 10.0).roundToInt() / 10.0
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(HeightRecord::class))) {
                    try {
                        val rec = client.readRecords(ReadRecordsRequest(HeightRecord::class, TimeRangeFilter.between(last30d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)).records.firstOrNull()
                        if (rec != null) heightCm = (rec.height.inMeters * 100.0).roundToInt()
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(BodyFatRecord::class))) {
                    try {
                        val rec = client.readRecords(ReadRecordsRequest(BodyFatRecord::class, TimeRangeFilter.between(last30d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)).records.firstOrNull()
                        if (rec != null) bodyFatPct = (rec.percentage.value * 10.0).roundToInt() / 10.0
                    } catch (_: Throwable) {}
                }
                if (granted.contains(HealthPermission.getReadPermission(MenstruationPeriodRecord::class))) {
                    try {
                        val rec = client.readRecords(ReadRecordsRequest(MenstruationPeriodRecord::class, TimeRangeFilter.between(last30d, now), dataOriginFilter = originFilter, ascendingOrder = false, pageSize = 5)).records.firstOrNull()
                        if (rec != null) {
                            val dFmt = SimpleDateFormat("MMM d", Locale.getDefault())
                            cycleNote = "Last logged period: ${dFmt.format(Date.from(rec.startTime))} – ${dFmt.format(Date.from(rec.endTime))}"
                        }
                    } catch (_: Throwable) {}
                }
            }

            activityJob.await()
            workoutsJob.await()
            sleepJob.await()
            hrJob.await()
            vitalsJob.await()
            bodyAndNutritionJob.await()
        }
        android.util.Log.d("ENO_HEALTH", "Health Connect parallel read completed in ${System.currentTimeMillis() - t0}ms (source='$selectedPkg', steps=$steps, hr=$heartRateBpm, sleep=${sleepMinutes}m, origins=$seenPackages)")

        // Build concise LLM-friendly summary covering every populated category
        val parts = mutableListOf<String>()
        val actParts = mutableListOf("$steps steps")
        if (distanceKm > 0) actParts.add("$distanceKm km")
        if (activeCalories > 0) actParts.add("$activeCalories active kcal")
        if (calories > 0) actParts.add("$calories total kcal (incl. BMR)")
        if (floors > 0) actParts.add("$floors floors")
        actParts.add("${workouts.size} workout(s)")
        parts.add("Activity (today): ${actParts.joinToString(", ")}")

        if (sleepMinutes > 0) {
            val st = if (sleepDetail != null) " ($sleepDetail)" else ""
            parts.add("Sleep (last night): ${sleepMinutes / 60}h ${sleepMinutes % 60}m$st")
        }

        val vitalParts = mutableListOf<String>()
        if (heartRateBpm != null) {
            val at = if (heartRateAt != null) " at $heartRateAt" else ""
            val range = if (heartRateMin != null && heartRateMax != null) " (today $heartRateMin–$heartRateMax bpm, avg ${heartRateAvg ?: heartRateBpm})" else ""
            vitalParts.add("HR $heartRateBpm bpm$at$range")
        }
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
        if (sources.isNotEmpty()) parts.add("Sources: ${sources.joinToString(", ")}")

        return mapOf(
            "sdkAvailable" to true,
            "granted" to true,
            "grantedCount" to granted.size,
            "steps" to steps,
            "calories" to activeCalories,
            "activeCalories" to activeCalories,
            "totalCalories" to calories,
            "distanceKm" to distanceKm,
            "floors" to floors,
            "sleepMinutes" to sleepMinutes,
            "sleepDetail" to sleepDetail,
            "heartRateBpm" to heartRateBpm,
            "heartRateAt" to heartRateAt,
            "heartRateMin" to heartRateMin,
            "heartRateMax" to heartRateMax,
            "heartRateAvg" to heartRateAvg,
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
            "dataSources" to sources.toList(),
            "selectedHealthSource" to selectedPkg,
            "availableHealthSources" to buildAvailableHealthSources(seenPackages),
            "summaryText" to "Google Health Connect:\n- " + parts.joinToString("\n- "),
            "message" to "",
        )
    }

    private fun mergeExternalSources(base: Map<String, Any?>): Map<String, Any?> {
        val merged = base.toMutableMap()
        val bleSnap = bleManager.getSnapshot()
        val xiaomiSnap = xiaomiClient.getStatus()
        merged["ble"] = bleSnap
        merged["xiaomi"] = xiaomiSnap

        var selected = (merged["selectedHealthSource"] as? String) ?: ""
        val sources = ((merged["dataSources"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList()).toMutableList()
        val avail = ((merged["availableHealthSources"] as? List<*>)?.mapNotNull {
            @Suppress("UNCHECKED_CAST")
            it as? Map<String, Any?>
        } ?: emptyList()).toMutableList()

        val bleConnected = bleSnap["connected"] == true
        val xiaomiConnected = xiaomiSnap["connected"] == true

        // Never stay stuck on a disconnected external source filter!
        if ((selected == "eno:xiaomi_cloud" && !xiaomiConnected) ||
            (selected == "eno:ble" && !bleConnected)
        ) {
            selected = ""
            merged["selectedHealthSource"] = ""
            activity.getSharedPreferences("eno_health_prefs", Context.MODE_PRIVATE)
                .edit()
                .putString("selected_source_pkg", "")
                .apply()
        }

        if (bleConnected) {
            val bleName = (bleSnap["deviceName"] as? String)?.takeIf { it.isNotBlank() } ?: "BLE Band"
            avail.add(mapOf("packageName" to "eno:ble", "label" to "BLE · $bleName"))
        }
        if (xiaomiConnected) {
            avail.add(mapOf("packageName" to "eno:xiaomi_cloud", "label" to "Xiaomi Cloud"))
        }

        val allowBle = selected.isEmpty() || selected == "eno:ble"
        val allowXiaomi = selected.isEmpty() || selected == "eno:xiaomi_cloud"

        var steps = (merged["steps"] as? Int) ?: 0
        var activeCal = (merged["activeCalories"] as? Int) ?: (merged["calories"] as? Int) ?: 0
        var distanceKm = (merged["distanceKm"] as? Number)?.toDouble() ?: 0.0
        var sleepMin = (merged["sleepMinutes"] as? Int) ?: 0
        var hrBpm = merged["heartRateBpm"] as? Int
        var hrAt = merged["heartRateAt"] as? String
        var hrMin = merged["heartRateMin"] as? Int
        var hrMax = merged["heartRateMax"] as? Int
        var hrAvg = merged["heartRateAvg"] as? Int

        if (selected == "eno:ble" || selected == "eno:xiaomi_cloud") {
            steps = 0
            activeCal = 0
            distanceKm = 0.0
            sleepMin = 0
            hrBpm = null
            hrAt = null
            hrMin = null
            hrMax = null
            hrAvg = null
            sources.clear()
        }

        if (allowXiaomi && xiaomiConnected) {
            val xSteps = (xiaomiSnap["steps"] as? Int) ?: 0
            val xCal = (xiaomiSnap["activeCalories"] as? Int) ?: 0
            val xDist = (xiaomiSnap["distanceKm"] as? Number)?.toDouble() ?: 0.0
            val xSleep = (xiaomiSnap["sleepMinutes"] as? Int) ?: 0
            val xHr = xiaomiSnap["heartRateBpm"] as? Int
            val xMin = xiaomiSnap["heartRateMin"] as? Int
            val xMax = xiaomiSnap["heartRateMax"] as? Int
            val xAvg = xiaomiSnap["heartRateAvg"] as? Int
            if (xSteps > steps) steps = xSteps
            if (xCal > activeCal) activeCal = xCal
            if (xDist > distanceKm) distanceKm = xDist
            if (xSleep > sleepMin) sleepMin = xSleep
            if (hrBpm == null && xHr != null) {
                hrBpm = xHr
                hrAt = xiaomiSnap["lastSyncAt"] as? String
            }
            if (hrMin == null && xMin != null) hrMin = xMin
            if (hrMax == null && xMax != null) hrMax = xMax
            if (hrAvg == null && xAvg != null) hrAvg = xAvg
            if (xSteps > 0 || xSleep > 0 || xHr != null) {
                sources.add("Xiaomi Cloud")
            }
        }

        if (allowBle && bleConnected) {
            val bHr = bleSnap["heartRateBpm"] as? Int
            val bHrMin = bleSnap["heartRateMin"] as? Int
            val bHrMax = bleSnap["heartRateMax"] as? Int
            val bHrAvg = bleSnap["heartRateAvg"] as? Int
            val bSteps = (bleSnap["steps"] as? Int) ?: 0
            val bCal = (bleSnap["calories"] as? Int) ?: 0
            val bDist = (bleSnap["distanceKm"] as? Number)?.toDouble() ?: 0.0
            val bSleep = (bleSnap["sleepMinutes"] as? Int) ?: 0
            val bSleepDetail = bleSnap["sleepDetail"] as? String
            if (bHr != null) {
                hrBpm = bHr
                hrAt = "BLE Live · ${(bleSnap["heartRateAt"] as? String) ?: "now"}"
            }
            if (bHrMin != null) hrMin = bHrMin
            if (bHrMax != null) hrMax = bHrMax
            if (bHrAvg != null) hrAvg = bHrAvg
            // Band's live realtime counters are authoritative when connected
            if (bSteps > 0) steps = bSteps
            if (bCal > 0) activeCal = bCal
            if (bDist > 0.0) distanceKm = bDist
            if (bSleep > 0) {
                sleepMin = bSleep
                if (!bSleepDetail.isNullOrBlank()) merged["sleepDetail"] = bSleepDetail
            }
            if (bHr != null || bSteps > 0 || bSleep > 0) {
                val bleName = (bleSnap["deviceName"] as? String)?.takeIf { it.isNotBlank() } ?: "BLE Band"
                sources.add("BLE ($bleName)")
            }
        }

        merged["steps"] = steps
        merged["activeCalories"] = activeCal
        merged["calories"] = activeCal
        merged["distanceKm"] = distanceKm
        merged["sleepMinutes"] = sleepMin
        merged["heartRateBpm"] = hrBpm
        merged["heartRateAt"] = hrAt
        merged["heartRateMin"] = hrMin
        merged["heartRateMax"] = hrMax
        merged["heartRateAvg"] = hrAvg
        merged["dataSources"] = sources.distinct()
        merged["availableHealthSources"] = avail

        if (bleConnected || xiaomiConnected) {
            merged["granted"] = true
        }

        val summaryLines = mutableListOf<String>()
        summaryLines.add("Steps today: $steps")
        if (activeCal > 0) summaryLines.add("Active calories today: $activeCal kcal")
        if (distanceKm > 0.0) summaryLines.add("Distance today: $distanceKm km")
        if (sleepMin > 0) summaryLines.add("Sleep: ${sleepMin / 60}h ${sleepMin % 60}m")
        if (hrBpm != null) summaryLines.add("Heart rate: $hrBpm bpm${if (!hrAt.isNullOrBlank()) " ($hrAt)" else ""}")
        if (sources.isNotEmpty()) summaryLines.add("Sources: ${sources.distinct().joinToString(", ")}")
        val origSummary = merged["summaryText"] as? String
        if (bleConnected || xiaomiConnected || origSummary.isNullOrBlank()) {
            merged["summaryText"] = "ENO Fitness Summary:\n- " + summaryLines.joinToString("\n- ")
        }
        return merged
    }

    private fun handleGetHealthHistory(days: Int, result: MethodChannel.Result) {
        scope.launch {
            try {
                val payload = withContext(Dispatchers.IO) {
                    collectHealthHistory(days)
                }
                safeSuccess(result, payload)
            } catch (t: Throwable) {
                safeSuccess(
                    result,
                    mapOf(
                        "ok" to false,
                        "daysCount" to days,
                        "days" to emptyList<Map<String, Any?>>(),
                        "workouts" to emptyList<Map<String, Any?>>(),
                        "totals" to emptyMap<String, Any?>(),
                        "message" to "Could not load $days-day history (${t.javaClass.simpleName}).",
                    )
                )
            }
        }
    }

    private suspend fun collectHealthHistory(days: Int): Map<String, Any?> {
        val zone = ZoneId.systemDefault()
        val today = LocalDate.now(zone)
        val startDate = today.minusDays((days - 1).toLong())
        val startInstant = startDate.atStartOfDay(zone).toInstant()
        val endInstant = Instant.now()
        val range = TimeRangeFilter.between(startInstant, endInstant)

        val selectedPkg = activity.getSharedPreferences("eno_health_prefs", Context.MODE_PRIVATE)
            .getString("selected_source_pkg", "")?.trim().orEmpty()
        val hcFilter = if (selectedPkg.isNotEmpty() && !selectedPkg.startsWith("eno:")) {
            setOf(DataOrigin(selectedPkg))
        } else {
            emptySet()
        }

        data class DayBucket(
            val date: LocalDate,
            var steps: Long = 0L,
            var activeKcal: Double = 0.0,
            var totalKcal: Double = 0.0,
            var distanceMeters: Double = 0.0,
            var sleepMinutes: Long = 0L,
            val hrSamples: MutableList<Long> = mutableListOf(),
            var workoutsCount: Int = 0,
        )

        val buckets = linkedMapOf<LocalDate, DayBucket>()
        for (i in 0 until days) {
            val d = startDate.plusDays(i.toLong())
            buckets[d] = DayBucket(d)
        }
        val workoutsOut = mutableListOf<Map<String, Any?>>()
        val dateFmt = SimpleDateFormat("EEE, MMM d", Locale.getDefault())
        val shortDayFmt = SimpleDateFormat("d MMM", Locale.getDefault())
        val timeFmt = SimpleDateFormat("MMM d · h:mm a", Locale.getDefault())

        // 1. Read Google Health Connect multi-day records in parallel (unless user filtered exclusively to BLE/Xiaomi)
        val allowHc = selectedPkg.isEmpty() || !selectedPkg.startsWith("eno:")
        if (allowHc && HealthConnectClient.getSdkStatus(activity) == HealthConnectClient.SDK_AVAILABLE) {
            val client = HealthConnectClient.getOrCreate(activity)
            val granted = runCatching { client.permissionController.getGrantedPermissions() }.getOrElse { emptySet() }

            if (granted.isNotEmpty()) {
                coroutineScope {
                    val stepsDef = async {
                        if (HealthPermission.getReadPermission(StepsRecord::class) in granted) {
                            runCatching {
                                client.readRecords(
                                    ReadRecordsRequest(
                                        StepsRecord::class,
                                        timeRangeFilter = range,
                                        dataOriginFilter = hcFilter,
                                        ascendingOrder = false,
                                        pageSize = 2000,
                                    )
                                ).records
                            }.getOrElse { emptyList() }
                        } else emptyList()
                    }
                    val activeCalDef = async {
                        if (HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class) in granted) {
                            runCatching {
                                client.readRecords(
                                    ReadRecordsRequest(
                                        ActiveCaloriesBurnedRecord::class,
                                        timeRangeFilter = range,
                                        dataOriginFilter = hcFilter,
                                        ascendingOrder = false,
                                        pageSize = 2000,
                                    )
                                ).records
                            }.getOrElse { emptyList() }
                        } else emptyList()
                    }
                    val totalCalDef = async {
                        if (HealthPermission.getReadPermission(TotalCaloriesBurnedRecord::class) in granted) {
                            runCatching {
                                client.readRecords(
                                    ReadRecordsRequest(
                                        TotalCaloriesBurnedRecord::class,
                                        timeRangeFilter = range,
                                        dataOriginFilter = hcFilter,
                                        ascendingOrder = false,
                                        pageSize = 2000,
                                    )
                                ).records
                            }.getOrElse { emptyList() }
                        } else emptyList()
                    }
                    val distDef = async {
                        if (HealthPermission.getReadPermission(DistanceRecord::class) in granted) {
                            runCatching {
                                client.readRecords(
                                    ReadRecordsRequest(
                                        DistanceRecord::class,
                                        timeRangeFilter = range,
                                        dataOriginFilter = hcFilter,
                                        ascendingOrder = false,
                                        pageSize = 2000,
                                    )
                                ).records
                            }.getOrElse { emptyList() }
                        } else emptyList()
                    }
                    val sleepDef = async {
                        if (HealthPermission.getReadPermission(SleepSessionRecord::class) in granted) {
                            runCatching {
                                client.readRecords(
                                    ReadRecordsRequest(
                                        SleepSessionRecord::class,
                                        timeRangeFilter = range,
                                        dataOriginFilter = hcFilter,
                                        ascendingOrder = false,
                                        pageSize = 500,
                                    )
                                ).records
                            }.getOrElse { emptyList() }
                        } else emptyList()
                    }
                    val hrDef = async {
                        if (HealthPermission.getReadPermission(HeartRateRecord::class) in granted) {
                            runCatching {
                                client.readRecords(
                                    ReadRecordsRequest(
                                        HeartRateRecord::class,
                                        timeRangeFilter = range,
                                        dataOriginFilter = hcFilter,
                                        ascendingOrder = false,
                                        pageSize = 2000,
                                    )
                                ).records
                            }.getOrElse { emptyList() }
                        } else emptyList()
                    }
                    val workoutsDef = async {
                        if (HealthPermission.getReadPermission(ExerciseSessionRecord::class) in granted) {
                            runCatching {
                                client.readRecords(
                                    ReadRecordsRequest(
                                        ExerciseSessionRecord::class,
                                        timeRangeFilter = range,
                                        dataOriginFilter = hcFilter,
                                        ascendingOrder = false,
                                        pageSize = 200,
                                    )
                                ).records
                            }.getOrElse { emptyList() }
                        } else emptyList()
                    }

                    for (r in stepsDef.await()) {
                        val d = r.startTime.atZone(zone).toLocalDate()
                        buckets[d]?.let { it.steps += r.count }
                    }
                    for (r in activeCalDef.await()) {
                        val d = r.startTime.atZone(zone).toLocalDate()
                        buckets[d]?.let { it.activeKcal += r.energy.inKilocalories }
                    }
                    for (r in totalCalDef.await()) {
                        val d = r.startTime.atZone(zone).toLocalDate()
                        buckets[d]?.let { it.totalKcal += r.energy.inKilocalories }
                    }
                    for (r in distDef.await()) {
                        val d = r.startTime.atZone(zone).toLocalDate()
                        buckets[d]?.let { it.distanceMeters += r.distance.inMeters }
                    }
                    for (r in sleepDef.await()) {
                        // Attribute sleep session to wake-up date
                        val d = r.endTime.atZone(zone).toLocalDate()
                        val mins = Duration.between(r.startTime, r.endTime).toMinutes().coerceAtLeast(0L)
                        buckets[d]?.let { it.sleepMinutes += mins }
                    }
                    for (r in hrDef.await()) {
                        for (s in r.samples) {
                            val d = s.time.atZone(zone).toLocalDate()
                            if (s.beatsPerMinute in 25L..240L) {
                                buckets[d]?.hrSamples?.add(s.beatsPerMinute)
                            }
                        }
                    }
                    for (w in workoutsDef.await()) {
                        val d = w.startTime.atZone(zone).toLocalDate()
                        buckets[d]?.let { it.workoutsCount += 1 }
                        val mins = Duration.between(w.startTime, w.endTime).toMinutes().coerceAtLeast(1L)
                        workoutsOut.add(
                            mapOf(
                                "title" to (w.title?.takeIf { it.isNotBlank() } ?: "Workout"),
                                "when" to timeFmt.format(Date.from(w.startTime)),
                                "durationMin" to mins.toInt(),
                                "date" to d.toString(),
                            )
                        )
                    }
                }
            }
        }

        // 2b. Merge Direct BLE Band stored multi-day history (steps, sleep, HR).
        // When BLE Band has recorded data for a day, prefer the band's exact counts over
        // overlapping Health Connect raw StepsRecord chunks so past days match the band!
        val allowBleHist = selectedPkg.isEmpty() || selectedPkg == "eno:ble"
        if (allowBleHist) {
            val bleDays = runCatching { bleManager.getStoredHistoryDays() }.getOrElse { emptyMap() }
            for ((dateStr, bm) in bleDays) {
                val d = runCatching { LocalDate.parse(dateStr) }.getOrNull() ?: continue
                val b = buckets[d] ?: continue
                val bSteps = (bm["steps"] as? Number)?.toLong() ?: 0L
                val bSleep = (bm["sleepMinutes"] as? Number)?.toLong() ?: 0L
                val bHrAvg = (bm["heartRateAvg"] as? Number)?.toLong()
                val bHrMin = (bm["heartRateMin"] as? Number)?.toLong()
                val bHrMax = (bm["heartRateMax"] as? Number)?.toLong()
                if (bSteps > 0L) b.steps = bSteps
                if (bSleep > 0L) b.sleepMinutes = bSleep
                if (bHrAvg != null && bHrAvg in 25L..240L) {
                    b.hrSamples.clear()
                    if (bHrMin != null && bHrMin in 25L..240L) b.hrSamples.add(bHrMin)
                    b.hrSamples.add(bHrAvg)
                    if (bHrMax != null && bHrMax in 25L..240L) b.hrSamples.add(bHrMax)
                }
            }
        }

        // 2. Merge Xiaomi Cloud multi-day history when connected
        val allowXiaomi = selectedPkg.isEmpty() || selectedPkg == "eno:xiaomi_cloud"
        if (allowXiaomi && xiaomiClient.isConnected()) {
            val xmDays = runCatching { xiaomiClient.fetchHistoryDays(days) }.getOrElse { emptyMap() }
            for ((dateStr, xm) in xmDays) {
                val d = runCatching { LocalDate.parse(dateStr) }.getOrNull() ?: continue
                val b = buckets[d] ?: continue
                val xSteps = (xm["steps"] as? Number)?.toLong() ?: 0L
                val xCal = (xm["activeCalories"] as? Number)?.toDouble() ?: 0.0
                val xDistM = (xm["distanceMeters"] as? Number)?.toDouble() ?: 0.0
                val xSleep = (xm["sleepMinutes"] as? Number)?.toLong() ?: 0L
                val xHr = (xm["heartRateAvg"] as? Number)?.toLong()
                if (xSteps > b.steps) b.steps = xSteps
                if (xCal > b.activeKcal) b.activeKcal = xCal
                if (xDistM > b.distanceMeters) b.distanceMeters = xDistM
                if (xSleep > b.sleepMinutes) b.sleepMinutes = xSleep
                if (xHr != null && xHr in 25L..240L && b.hrSamples.isEmpty()) {
                    b.hrSamples.add(xHr)
                }
            }
        }

        var totalSteps = 0L
        var totalActiveKcal = 0.0
        var totalDistMeters = 0.0
        var totalSleepMin = 0L
        var sleepDays = 0
        var activeDays = 0
        val allHrAvgs = mutableListOf<Int>()

        val dayList = buckets.values.map { b ->
            val hrMin = b.hrSamples.minOrNull()?.toInt()
            val hrMax = b.hrSamples.maxOrNull()?.toInt()
            val hrAvg = if (b.hrSamples.isNotEmpty()) b.hrSamples.average().roundToInt() else null
            val distKm = ((b.distanceMeters / 100.0).roundToInt() / 10.0)
            val activeCalInt = b.activeKcal.roundToInt()
            val totalCalInt = b.totalKcal.roundToInt()

            totalSteps += b.steps
            totalActiveKcal += b.activeKcal
            totalDistMeters += b.distanceMeters
            if (b.steps > 0L || activeCalInt > 0 || b.workoutsCount > 0) activeDays++
            if (b.sleepMinutes > 0L) {
                totalSleepMin += b.sleepMinutes
                sleepDays++
            }
            if (hrAvg != null) allHrAvgs.add(hrAvg)

            val dateObj = Date.from(b.date.atStartOfDay(zone).toInstant())
            mapOf(
                "date" to b.date.toString(),
                "label" to dateFmt.format(dateObj),
                "shortLabel" to shortDayFmt.format(dateObj),
                "steps" to b.steps.toInt(),
                "activeCalories" to activeCalInt,
                "totalCalories" to totalCalInt,
                "distanceKm" to distKm,
                "sleepMinutes" to b.sleepMinutes.toInt(),
                "heartRateMin" to hrMin,
                "heartRateMax" to hrMax,
                "heartRateAvg" to hrAvg,
                "workoutsCount" to b.workoutsCount,
            )
        }

        val totals = mapOf(
            "totalSteps" to totalSteps.toInt(),
            "avgSteps" to if (days > 0) (totalSteps / days).toInt() else 0,
            "totalActiveCalories" to totalActiveKcal.roundToInt(),
            "totalDistanceKm" to ((totalDistMeters / 100.0).roundToInt() / 10.0),
            "avgSleepMinutes" to if (sleepDays > 0) (totalSleepMin / sleepDays).toInt() else 0,
            "avgHeartRate" to if (allHrAvgs.isNotEmpty()) allHrAvgs.average().roundToInt() else null,
            "activeDays" to activeDays,
            "sleepDays" to sleepDays,
            "workoutsCount" to workoutsOut.size,
        )

        return mapOf(
            "ok" to true,
            "daysCount" to days,
            "days" to dayList,
            "workouts" to workoutsOut,
            "totals" to totals,
            "message" to "",
        )
    }

    private fun handleGetHealthSummary(result: MethodChannel.Result) {
        scope.launch {
            try {
                val status = HealthConnectClient.getSdkStatus(activity)
                if (status != HealthConnectClient.SDK_AVAILABLE) {
                    val fallback = mergeExternalSources(
                        mapOf(
                            "sdkAvailable" to false,
                            "granted" to false,
                            "steps" to 0,
                            "calories" to 0,
                            "workouts" to emptyList<Map<String, Any?>>(),
                            "message" to "Google Health Connect is not installed or needs an update.",
                        )
                    )
                    safeSuccess(result, fallback)
                    return@launch
                }
                val client = HealthConnectClient.getOrCreate(activity)
                val granted = withContext(Dispatchers.IO) {
                    client.permissionController.getGrantedPermissions()
                }
                if (granted.isEmpty()) {
                    val fallback = mergeExternalSources(
                        mapOf(
                            "sdkAvailable" to true,
                            "granted" to false,
                            "steps" to 0,
                            "calories" to 0,
                            "workouts" to emptyList<Map<String, Any?>>(),
                            "message" to "Connect Google Health Connect, a Bluetooth band, or Xiaomi Cloud to view your fitness data.",
                        )
                    )
                    safeSuccess(result, fallback)
                    return@launch
                }
                val payload = withContext(Dispatchers.IO) {
                    mergeExternalSources(collectFullHealthData(client, granted))
                }
                EnoWidgetState.saveHealthSnapshot(activity, payload)
                EnoWidgetUpdater.refreshAllWidgets(activity)
                safeSuccess(result, payload)
            } catch (t: Throwable) {
                safeSuccess(
                    result,
                    mergeExternalSources(
                        mapOf(
                            "sdkAvailable" to true,
                            "granted" to false,
                            "steps" to 0,
                            "calories" to 0,
                            "workouts" to emptyList<Map<String, Any?>>(),
                            "message" to "Could not read Google Health Connect (${t.javaClass.simpleName}: ${t.message ?: ""}).",
                        )
                    )
                )
            }
        }
    }

    private fun handleReadHealth(result: MethodChannel.Result) {
        scope.launch {
            try {
                val status = HealthConnectClient.getSdkStatus(activity)
                val data = if (status == HealthConnectClient.SDK_AVAILABLE) {
                    val client = HealthConnectClient.getOrCreate(activity)
                    val granted = withContext(Dispatchers.IO) {
                        client.permissionController.getGrantedPermissions()
                    }
                    if (granted.isNotEmpty()) {
                        withContext(Dispatchers.IO) {
                            mergeExternalSources(collectFullHealthData(client, granted))
                        }
                    } else {
                        mergeExternalSources(mapOf("granted" to false, "steps" to 0))
                    }
                } else {
                    mergeExternalSources(mapOf("granted" to false, "steps" to 0))
                }
                if (data["granted"] != true) {
                    openHealthSettingsIntent()
                    safeSuccess(
                        result,
                        "Opened Google Health Connect permissions. You can also connect a BLE fitness band or Xiaomi Cloud in ENO's Fitness Hub."
                    )
                    return@launch
                }
                safeSuccess(result, data["summaryText"] as? String ?: "Fitness data unavailable.")
            } catch (t: Throwable) {
                safeSuccess(result, "Could not read fitness data right now (${t.javaClass.simpleName}).")
            }
        }
    }
}
