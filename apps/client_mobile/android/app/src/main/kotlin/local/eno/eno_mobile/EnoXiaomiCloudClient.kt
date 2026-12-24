package local.eno.eno_mobile

import android.content.Context
import android.util.Base64
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.time.LocalDate
import java.time.ZoneId
import java.util.Date
import java.util.Locale
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Native Kotlin Xiaomi Cloud (Mi Fitness) client for Android.
 *
 * Authenticates against account.xiaomi.com (sid = miothealth) and fetches daily fitness
 * summaries (steps, active calories, distance, sleep, heart rate) from Xiaomi's regional
 * health cloud endpoints. Handles 2FA / verification challenges transparently without
 * bypassing security checks.
 */
class EnoXiaomiCloudClient private constructor(appContext: Context) {

    companion object {
        private const val TAG = "ENO_XIAOMI"
        private const val PREFS = "eno_xiaomi_cloud"
        private const val USER_AGENT =
            "Android-14-10.0.1-Xiaomi-MiFitness-ENO/1.0"

        @Volatile
        private var instance: EnoXiaomiCloudClient? = null

        fun getInstance(context: Context): EnoXiaomiCloudClient {
            return instance ?: synchronized(this) {
                instance ?: EnoXiaomiCloudClient(context.applicationContext).also { instance = it }
            }
        }
    }

    private val prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    @Volatile private var lastAuthCookies: Map<String, String> = emptyMap()

    fun getOrCreateDeviceId(): String {
        val existing = prefs.getString("device_id", null)
        if (!existing.isNullOrBlank()) return existing
        val chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        val rnd = java.security.SecureRandom()
        val id = (1..16).map { chars[rnd.nextInt(chars.length)] }.joinToString("")
        prefs.edit().putString("device_id", id).apply()
        return id
    }

    fun getLastAuthCookieHeader(): String {
        val base = mutableMapOf(
            "deviceId" to getOrCreateDeviceId(),
            "sdkVersion" to "3.9",
        )
        base.putAll(lastAuthCookies)
        return base.entries.joinToString("; ") { "${it.key}=${it.value}" }
    }

    fun isConnected(): Boolean =
        !prefs.getString("service_token", null).isNullOrBlank() &&
            !prefs.getString("user_id", null).isNullOrBlank()

    fun getStatus(): Map<String, Any?> {
        val connected = isConnected()
        val lastSyncMs = prefs.getLong("last_sync_ms", 0L)
        val lastSyncAt = if (lastSyncMs > 0L) {
            SimpleDateFormat("h:mm a", Locale.getDefault()).format(Date(lastSyncMs))
        } else null

        val steps = prefs.getInt("steps", 0)
        val activeCalories = prefs.getInt("active_calories", 0)
        val distanceKm = prefs.getFloat("distance_km", 0f).toDouble()
        val sleepMinutes = prefs.getInt("sleep_minutes", 0)
        val heartRateBpm = prefs.getInt("heart_rate_bpm", -1).takeIf { it > 0 }
        val heartRateMin = prefs.getInt("heart_rate_min", -1).takeIf { it > 0 }
        val heartRateMax = prefs.getInt("heart_rate_max", -1).takeIf { it > 0 }
        val heartRateAvg = prefs.getInt("heart_rate_avg", -1).takeIf { it > 0 }

        return mapOf(
            "connected" to connected,
            "userId" to (prefs.getString("user_id", "") ?: ""),
            "accountLabel" to (prefs.getString("account_label", "") ?: ""),
            "region" to (prefs.getString("region", "sg") ?: "sg"),
            "lastSyncMs" to lastSyncMs,
            "lastSyncAt" to lastSyncAt,
            "lastError" to (prefs.getString("last_error", "") ?: ""),
            "steps" to steps,
            "activeCalories" to activeCalories,
            "distanceKm" to distanceKm,
            "sleepMinutes" to sleepMinutes,
            "heartRateBpm" to heartRateBpm,
            "heartRateMin" to heartRateMin,
            "heartRateMax" to heartRateMax,
            "heartRateAvg" to heartRateAvg,
        )
    }

    fun login(
        username: String,
        password: String,
        region: String,
        extraCookies: Map<String, String> = emptyMap(),
    ): Map<String, Any?> {
        val cleanUser = username.trim()
        val cleanPass = password
        val cleanRegion = normalizeRegion(region)
        if (cleanUser.isEmpty() || (cleanPass.isEmpty() && extraCookies.isEmpty())) {
            return mapOf("ok" to false, "message" to "Enter your Xiaomi account email/phone/ID and password.")
        }

        return try {
            val baseCookies = mutableMapOf(
                "deviceId" to getOrCreateDeviceId(),
                "sdkVersion" to "3.9",
            )
            baseCookies.putAll(extraCookies)

            // Step 1: Fetch _sign, qs, callback (or direct auto-login if passToken is already valid!)
            val step1 = httpGet(
                "https://account.xiaomi.com/pass/serviceLogin?sid=miothealth&_json=true",
                baseCookies,
            )
            val json1 = parseXiaomiJson(step1.body)
            val code1 = json1.optInt("code", -1)
            Log.d(TAG, "Xiaomi step1 code=$code1 hasLoc=${json1.optString("location", "").isNotBlank()} hasSsec=${json1.optString("ssecurity", "").isNotBlank()} cookieKeys=${baseCookies.keys}")

            // If passToken from 2FA WebView already logged us in on Step 1, finish immediately!
            if (code1 == 0 && json1.optString("location", "").isNotBlank() && json1.optString("ssecurity", "").isNotBlank()) {
                return finalizeLoginFromAuthJson(json1, step1.cookies, cleanUser, cleanRegion)
            }

            if (cleanPass.isEmpty()) {
                return mapOf("ok" to false, "message" to "Re-enter your Xiaomi password to finish sign-in after verification.")
            }

            val sign = json1.optString("_sign", "")
            val qs = json1.optString("qs", "%3Fsid%3Dmiothealth%26_json%3Dtrue")
            val callback = json1.optString("callback", "https://hlth.io.mi.com/sts")

            // Step 2: Submit credentials with uppercase MD5 password hash + persistent deviceId
            val hash = md5Upper(cleanPass)
            val form = mapOf(
                "user" to cleanUser,
                "hash" to hash,
                "sid" to "miothealth",
                "qs" to qs,
                "callback" to callback,
                "_sign" to sign,
                "_json" to "true",
            )
            val step2 = httpPostForm(
                "https://account.xiaomi.com/pass/serviceLoginAuth2",
                form,
                step1.cookies,
            )
            lastAuthCookies = step2.cookies
            val json2 = parseXiaomiJson(step2.body)
            val code = json2.optInt("code", -1)
            val notificationUrl = json2.optString("notificationUrl", "")
            val captchaUrl = json2.optString("captchaUrl", "")
            Log.d(
                TAG,
                "Xiaomi step2 code=$code hasNotif=${notificationUrl.isNotBlank()} hasCaptcha=${captchaUrl.isNotBlank()} hasLoc=${json2.optString("location", "").isNotBlank()} hasSsec=${json2.optString("ssecurity", "").isNotBlank()}"
            )

            if (notificationUrl.isNotBlank()) {
                return mapOf(
                    "ok" to false,
                    "needsVerification" to true,
                    "verificationUrl" to notificationUrl,
                    "message" to "Xiaomi requires 2-step verification. Tap 'Verify in ENO (2FA)', approve it, and ENO will finish sign-in automatically.",
                )
            }
            if (captchaUrl.isNotBlank()) {
                return mapOf(
                    "ok" to false,
                    "needsCaptcha" to true,
                    "message" to "Xiaomi requested a captcha challenge for this login. You can complete login via token or retry later.",
                )
            }
            if (code != 0) {
                val desc = json2.optString("desc", "Invalid Xiaomi credentials or login rejected (code $code).")
                return mapOf("ok" to false, "message" to desc)
            }

            finalizeLoginFromAuthJson(json2, step2.cookies, cleanUser, cleanRegion)
        } catch (t: Throwable) {
            Log.w(TAG, "Xiaomi login failed: ${t.message}")
            mapOf(
                "ok" to false,
                "message" to "Xiaomi Cloud sign-in error: ${t.message ?: t.javaClass.simpleName}",
            )
        }
    }

    fun completeLoginWithWebCookies(
        cookieHeader: String,
        stsCookieHeader: String,
        username: String,
        password: String,
        region: String,
    ): Map<String, Any?> {
        val accMap = parseCookieHeader(cookieHeader)
        val stsMap = parseCookieHeader(stsCookieHeader)
        val cleanRegion = normalizeRegion(region)

        val passToken = accMap["passToken"].orEmpty()
        val userId = accMap["userId"]?.takeIf { it.isNotBlank() }
            ?: stsMap["userId"]?.takeIf { it.isNotBlank() }
            ?: ""
        val cUserId = accMap["cUserId"].orEmpty()
        val stsServiceToken = stsMap["serviceToken"].orEmpty()

        Log.d(
            TAG,
            "completeLoginWithWebCookies hasPassToken=${passToken.isNotBlank()} hasUserId=${userId.isNotBlank()} hasStsToken=${stsServiceToken.isNotBlank()}"
        )

        // 1. Exchange clean passToken + userId for miothealth ssecurity + location (no noisy WebView cookies!)
        if (passToken.isNotBlank() && (userId.isNotBlank() || cUserId.isNotBlank())) {
            val ssoCookies = mutableMapOf(
                "passToken" to passToken,
                "deviceId" to getOrCreateDeviceId(),
                "sdkVersion" to "3.9",
            )
            if (userId.isNotBlank()) ssoCookies["userId"] = userId
            if (cUserId.isNotBlank()) ssoCookies["cUserId"] = cUserId

            for (sid in listOf("miothealth", "xiaomiio")) {
                try {
                    val resp = httpGet(
                        "https://account.xiaomi.com/pass/serviceLogin?sid=$sid&_json=true",
                        ssoCookies,
                    )
                    val json = parseXiaomiJson(resp.body)
                    val code = json.optInt("code", -1)
                    val ssec = json.optString("ssecurity", "")
                    val loc = json.optString("location", "")
                    val uid = json.optString("userId", userId)
                    Log.d(TAG, "passToken exchange sid=$sid code=$code hasSsec=${ssec.isNotBlank()} hasLoc=${loc.isNotBlank()}")

                    if (code == 0 && ssec.isNotBlank()) {
                        // Prefer STS token from location redirect, fallback to WebView sts-hlth serviceToken
                        val token = if (loc.isNotBlank()) {
                            val stsResp = httpGet(loc, resp.cookies)
                            stsResp.cookies["serviceToken"]?.takeIf { it.isNotBlank() } ?: stsServiceToken
                        } else {
                            stsServiceToken
                        }
                        if (token.isNotBlank() && uid.isNotBlank()) {
                            val edit = prefs.edit()
                                .putString("user_id", uid)
                                .putString("account_label", username.ifBlank { "Mi ID $uid" })
                                .putString("ssecurity", ssec)
                                .putString("service_token", token)
                                .putString("region", cleanRegion)
                                .putString("last_error", "")
                            if (passToken.isNotBlank()) edit.putString("pass_token", passToken)
                            if (cUserId.isNotBlank()) edit.putString("c_user_id", cUserId)
                            if (sid == "xiaomiio") {
                                edit.putString("io_ssecurity", ssec)
                                edit.putString("io_service_token", token)
                            }
                            edit.apply()
                            // Also eagerly fetch xiaomiio session while passToken is hot!
                            if (sid != "xiaomiio" && passToken.isNotBlank()) {
                                runCatching { acquireXiaomiIoSession(uid, passToken, cUserId) }
                            }
                            val syncRes = syncToday()
                            return mapOf(
                                "ok" to true,
                                "userId" to uid,
                                "region" to cleanRegion,
                                "sync" to syncRes,
                                "message" to (syncRes["message"] as? String ?: "Connected to Xiaomi Cloud."),
                            )
                        }
                    }
                } catch (t: Throwable) {
                    Log.w(TAG, "passToken exchange sid=$sid failed: ${t.message}")
                }
            }
        }

        // 2. Fallback: retry standard login with clean deviceId + passToken
        val cleanExtra = mutableMapOf(
            "deviceId" to getOrCreateDeviceId(),
            "sdkVersion" to "3.9",
        )
        if (passToken.isNotBlank()) cleanExtra["passToken"] = passToken
        if (userId.isNotBlank()) cleanExtra["userId"] = userId
        if (cUserId.isNotBlank()) cleanExtra["cUserId"] = cUserId
        lastAuthCookies = cleanExtra
        return login(username, password, cleanRegion, extraCookies = cleanExtra)
    }

    private fun parseCookieHeader(header: String): Map<String, String> {
        val out = mutableMapOf<String, String>()
        for (part in header.split(";")) {
            val eq = part.indexOf('=')
            if (eq > 0) {
                val k = part.substring(0, eq).trim()
                val v = part.substring(eq + 1).trim()
                if (k.isNotEmpty() && v.isNotEmpty()) out[k] = v
            }
        }
        return out
    }

    private fun finalizeLoginFromAuthJson(
        authJson: JSONObject,
        cookies: Map<String, String>,
        accountLabel: String,
        cleanRegion: String,
    ): Map<String, Any?> {
        val userId = authJson.optString("userId", "")
        val ssecurity = authJson.optString("ssecurity", "")
        val location = authJson.optString("location", "")
        if (userId.isBlank() || ssecurity.isBlank() || location.isBlank()) {
            return mapOf("ok" to false, "message" to "Xiaomi login response was incomplete. Check your region and try again.")
        }

        // Step 3: Follow STS redirect to obtain serviceToken cookie
        val step3 = httpGet(location, cookies)
        val serviceToken = step3.cookies["serviceToken"]
            ?: cookies["serviceToken"]
            ?: ""

        if (serviceToken.isBlank()) {
            return mapOf("ok" to false, "message" to "Signed in to Xiaomi, but could not obtain a health service token.")
        }

        val passToken = authJson.optString("passToken", "")
            .ifBlank { cookies["passToken"] ?: "" }
        val cUserId = authJson.optString("cUserId", "")
            .ifBlank { cookies["cUserId"] ?: "" }

        val edit = prefs.edit()
            .putString("user_id", userId)
            .putString("account_label", accountLabel.ifBlank { "Mi ID $userId" })
            .putString("ssecurity", ssecurity)
            .putString("service_token", serviceToken)
            .putString("region", cleanRegion)
            .putString("last_error", "")
        if (passToken.isNotBlank()) edit.putString("pass_token", passToken)
        if (cUserId.isNotBlank()) edit.putString("c_user_id", cUserId)
        edit.apply()

        if (passToken.isNotBlank()) {
            runCatching { acquireXiaomiIoSession(userId, passToken, cUserId) }
        }

        val syncResult = syncToday()
        return mapOf(
            "ok" to true,
            "userId" to userId,
            "region" to cleanRegion,
            "sync" to syncResult,
            "message" to (syncResult["message"] as? String ?: "Connected to Xiaomi Cloud."),
        )
    }

    fun connectWithToken(
        userId: String,
        serviceToken: String,
        ssecurity: String,
        region: String,
    ): Map<String, Any?> {
        val uid = userId.trim()
        val tok = serviceToken.trim()
        val sec = ssecurity.trim()
        val reg = normalizeRegion(region)
        if (uid.isEmpty() || tok.isEmpty() || sec.isEmpty()) {
            return mapOf("ok" to false, "message" to "User ID, Service Token, and Security Key are required.")
        }
        prefs.edit()
            .putString("user_id", uid)
            .putString("account_label", "Mi ID $uid")
            .putString("service_token", tok)
            .putString("ssecurity", sec)
            .putString("region", reg)
            .putString("last_error", "")
            .apply()
        return syncToday()
    }

    fun syncToday(): Map<String, Any?> {
        val userId = prefs.getString("user_id", null)
        val serviceToken = prefs.getString("service_token", null)
        val ssecurity = prefs.getString("ssecurity", null)
        val region = prefs.getString("region", "sg") ?: "sg"

        if (userId.isNullOrBlank() || serviceToken.isNullOrBlank() || ssecurity.isNullOrBlank()) {
            return mapOf("ok" to false, "message" to "Not signed in to Xiaomi Cloud.")
        }

        val zone = ZoneId.systemDefault()
        val startOfDaySec = LocalDate.now(zone).atStartOfDay(zone).toEpochSecond()
        val nowSec = System.currentTimeMillis() / 1000L
        val sleepStartSec = startOfDaySec - 12L * 3600L

        val baseHost = regionHost(region)
        Log.d(TAG, "Xiaomi syncToday host=$baseHost region=$region uid=$userId")
        var steps = prefs.getInt("steps", 0)
        var activeCalories = prefs.getInt("active_calories", 0)
        var distanceMeters = (prefs.getFloat("distance_km", 0f) * 1000f).toInt()
        var sleepMinutes = prefs.getInt("sleep_minutes", 0)
        var latestHr: Int? = null
        var minHr: Int? = null
        var maxHr: Int? = null
        var avgHr: Int? = null

        var syncedAny = false
        var lastError = ""

        // Query daily steps/calories/distance, heart rate, and sleep
        val queries = listOf(
            Triple("steps", startOfDaySec, nowSec),
            Triple("heart_rate", startOfDaySec, nowSec),
            Triple("sleep", sleepStartSec, nowSec),
        )

        for ((key, startSec, endSec) in queries) {
            try {
                val payload = JSONObject().apply {
                    put("start_time", startSec)
                    put("end_time", endSec)
                    put("key", key)
                }.toString()

                val resp = signedHealthPost(
                    host = baseHost,
                    path = "/app/v1/data/get_fitness_data_by_time",
                    dataJson = payload,
                    userId = userId,
                    serviceToken = serviceToken,
                    ssecurity = ssecurity,
                )
                Log.d(TAG, "Xiaomi sync ($key) host=$baseHost resp=${resp.take(260)}")
                val root = JSONObject(resp)
                val code = root.optInt("code", -1)
                if (code != 0) {
                    val msg = root.optString("message", "code $code")
                    if (lastError.isEmpty()) lastError = "Xiaomi Cloud ($key, $region): $msg"
                    continue
                }
                val resultObj = root.optJSONObject("result") ?: continue
                val list = resultObj.optJSONArray("data_list") ?: JSONArray()
                Log.d(TAG, "Xiaomi sync ($key) data_list.length=${list.length()}")
                syncedAny = true

                when (key) {
                    "steps" -> {
                        var sumSteps = 0
                        var sumCal = 0
                        var sumDist = 0
                        for (i in 0 until list.length()) {
                            val item = list.optJSONObject(i) ?: continue
                            val valStr = item.optString("value", "")
                            val v = runCatching { JSONObject(valStr) }.getOrNull() ?: item
                            sumSteps += v.optInt("steps", 0)
                            sumCal += v.optInt("calories", 0)
                            sumDist += v.optInt("distance", 0)
                        }
                        if (list.length() > 0) {
                            steps = sumSteps
                            activeCalories = sumCal
                            distanceMeters = sumDist
                        }
                    }
                    "heart_rate" -> {
                        val readings = mutableListOf<Int>()
                        for (i in 0 until list.length()) {
                            val item = list.optJSONObject(i) ?: continue
                            val valStr = item.optString("value", "")
                            val v = runCatching { JSONObject(valStr) }.getOrNull() ?: item
                            val bpm = v.optInt("bpm", 0)
                            if (bpm in 25..240) readings.add(bpm)
                        }
                        if (readings.isNotEmpty()) {
                            latestHr = readings.last()
                            minHr = readings.min()
                            maxHr = readings.max()
                            avgHr = readings.average().toInt()
                        }
                    }
                    "sleep" -> {
                        var totalSleepMin = 0
                        for (i in 0 until list.length()) {
                            val item = list.optJSONObject(i) ?: continue
                            val valStr = item.optString("value", "")
                            val v = runCatching { JSONObject(valStr) }.getOrNull() ?: item
                            totalSleepMin += v.optInt("duration", v.optInt("total_duration", 0))
                        }
                        if (totalSleepMin > 0) {
                            sleepMinutes = totalSleepMin
                        }
                    }
                }
            } catch (t: Throwable) {
                Log.w(TAG, "Xiaomi sync ($key) failed: ${t.message}")
                if (lastError.isEmpty()) lastError = t.message ?: t.javaClass.simpleName
            }
        }

        val nowMs = System.currentTimeMillis()
        prefs.edit().apply {
            if (syncedAny) {
                putLong("last_sync_ms", nowMs)
                putInt("steps", steps)
                putInt("active_calories", activeCalories)
                putFloat("distance_km", ((distanceMeters / 10.0).toInt() / 100.0).toFloat())
                putInt("sleep_minutes", sleepMinutes)
                if (latestHr != null) putInt("heart_rate_bpm", latestHr)
                if (minHr != null) putInt("heart_rate_min", minHr)
                if (maxHr != null) putInt("heart_rate_max", maxHr)
                if (avgHr != null) putInt("heart_rate_avg", avgHr)
                putString("last_error", "")
            } else {
                putString("last_error", lastError)
            }
            apply()
        }

        return mapOf(
            "ok" to syncedAny,
            "message" to if (syncedAny) "Synced from Xiaomi Cloud ($region)." else (lastError.ifBlank { "Could not fetch Xiaomi Cloud fitness data." }),
            "status" to getStatus(),
        )
    }

    fun fetchHistoryDays(days: Int): Map<String, Map<String, Any?>> {
        val userId = prefs.getString("user_id", null)
        val serviceToken = prefs.getString("service_token", null)
        val ssecurity = prefs.getString("ssecurity", null)
        val region = prefs.getString("region", "sg") ?: "sg"
        if (userId.isNullOrBlank() || serviceToken.isNullOrBlank() || ssecurity.isNullOrBlank()) {
            return emptyMap()
        }

        val zone = ZoneId.systemDefault()
        val today = LocalDate.now(zone)
        val startDate = today.minusDays((days - 1).coerceAtLeast(0).toLong())
        val startSec = startDate.atStartOfDay(zone).toEpochSecond()
        val nowSec = System.currentTimeMillis() / 1000L
        val baseHost = regionHost(region)

        val stepsByDay = mutableMapOf<String, Int>()
        val calByDay = mutableMapOf<String, Int>()
        val distByDay = mutableMapOf<String, Int>()
        val sleepByDay = mutableMapOf<String, Int>()
        val hrByDay = mutableMapOf<String, MutableList<Int>>()

        for (key in listOf("steps", "heart_rate", "sleep")) {
            try {
                val payload = JSONObject().apply {
                    put("start_time", startSec)
                    put("end_time", nowSec)
                    put("key", key)
                }.toString()
                val resp = signedHealthPost(
                    host = baseHost,
                    path = "/app/v1/data/get_fitness_data_by_time",
                    dataJson = payload,
                    userId = userId,
                    serviceToken = serviceToken,
                    ssecurity = ssecurity,
                )
                val root = JSONObject(resp)
                if (root.optInt("code", -1) != 0) continue
                val list = root.optJSONObject("result")?.optJSONArray("data_list") ?: continue

                for (i in 0 until list.length()) {
                    val item = list.optJSONObject(i) ?: continue
                    val ts = item.optLong("time", 0L)
                    if (ts <= 0L) continue
                    val dayKey = java.time.Instant.ofEpochSecond(ts).atZone(zone).toLocalDate().toString()
                    val valStr = item.optString("value", "")
                    val v = runCatching { JSONObject(valStr) }.getOrNull() ?: item

                    when (key) {
                        "steps" -> {
                            stepsByDay[dayKey] = (stepsByDay[dayKey] ?: 0) + v.optInt("steps", 0)
                            calByDay[dayKey] = (calByDay[dayKey] ?: 0) + v.optInt("calories", 0)
                            distByDay[dayKey] = (distByDay[dayKey] ?: 0) + v.optInt("distance", 0)
                        }
                        "sleep" -> {
                            val dur = v.optInt("duration", v.optInt("total_duration", 0))
                            if (dur > 0) sleepByDay[dayKey] = (sleepByDay[dayKey] ?: 0) + dur
                        }
                        "heart_rate" -> {
                            val bpm = v.optInt("bpm", 0)
                            if (bpm in 25..240) {
                                hrByDay.getOrPut(dayKey) { mutableListOf() }.add(bpm)
                            }
                        }
                    }
                }
            } catch (t: Throwable) {
                Log.w(TAG, "Xiaomi history ($key) failed: ${t.message}")
            }
        }

        val allDays = (stepsByDay.keys + sleepByDay.keys + hrByDay.keys)
        return allDays.associateWith { d ->
            val hrs = hrByDay[d]
            mapOf(
                "steps" to (stepsByDay[d] ?: 0),
                "activeCalories" to (calByDay[d] ?: 0),
                "distanceMeters" to (distByDay[d] ?: 0),
                "sleepMinutes" to (sleepByDay[d] ?: 0),
                "heartRateAvg" to (if (!hrs.isNullOrEmpty()) hrs.average().toInt() else null),
            )
        }
    }

    /**
     * Exchanges the saved Xiaomi `passToken` for a `sid=xiaomiio` session
     * (`io_ssecurity` + `io_service_token`) so ENO can query Xiaomi IoT
     * (`/home/device_list` with `getHuamiDevices=1` & `/v2/device/blt_get_beaconkey`)
     * to extract paired Mi Smart Band 32-hex BLE Auth Keys.
     */
    private fun acquireXiaomiIoSession(
        userId: String,
        passToken: String,
        cUserId: String,
    ): Pair<String, String>? {
        val cookies = mutableMapOf(
            "deviceId" to getOrCreateDeviceId(),
            "sdkVersion" to "3.9",
            "passToken" to passToken,
            "userId" to userId,
        )
        if (cUserId.isNotBlank()) cookies["cUserId"] = cUserId
        val resp = httpGet(
            "https://account.xiaomi.com/pass/serviceLogin?sid=xiaomiio&_json=true",
            cookies,
        )
        val json = parseXiaomiJson(resp.body)
        val code = json.optInt("code", -1)
        val ssec = json.optString("ssecurity", "")
        val loc = json.optString("location", "")
        Log.d(TAG, "acquireXiaomiIoSession code=$code hasSsec=${ssec.isNotBlank()} hasLoc=${loc.isNotBlank()}")
        if (code != 0 || ssec.isBlank() || loc.isBlank()) return null
        val stsResp = httpGet(loc, resp.cookies)
        val token = stsResp.cookies["serviceToken"] ?: return null
        prefs.edit()
            .putString("io_ssecurity", ssec)
            .putString("io_service_token", token)
            .apply()
        return ssec to token
    }

    private fun iotRegionHost(region: String): String {
        return when (region) {
            "in" -> "https://i2.api.io.mi.com/app"
            "cn" -> "https://api.io.mi.com/app"
            "us" -> "https://us.api.io.mi.com/app"
            "de" -> "https://de.api.io.mi.com/app"
            "ru" -> "https://ru.api.io.mi.com/app"
            else -> "https://sg.api.io.mi.com/app"
        }
    }

    /** RC4 stream cipher with Xiaomi's standard 1024-byte keystream drop. */
    private fun rc4Drop1024(key: ByteArray, input: ByteArray): ByteArray {
        val s = IntArray(256) { it }
        var j = 0
        for (i in 0 until 256) {
            j = (j + s[i] + (key[i % key.size].toInt() and 0xFF)) and 0xFF
            val tmp = s[i]; s[i] = s[j]; s[j] = tmp
        }
        var i = 0
        j = 0
        // Drop first 1024 bytes of keystream
        repeat(1024) {
            i = (i + 1) and 0xFF
            j = (j + s[i]) and 0xFF
            val tmp = s[i]; s[i] = s[j]; s[j] = tmp
        }
        val out = ByteArray(input.size)
        for (k in input.indices) {
            i = (i + 1) and 0xFF
            j = (j + s[i]) and 0xFF
            val tmp = s[i]; s[i] = s[j]; s[j] = tmp
            val ks = s[(s[i] + s[j]) and 0xFF]
            out[k] = (input[k].toInt() xor ks).toByte()
        }
        return out
    }

    private fun generateEncSignature(
        path: String,
        method: String,
        signedNonce: String,
        params: Map<String, String>,
    ): String {
        val parts = mutableListOf(method.uppercase(Locale.ROOT), path)
        for (k in params.keys.sorted()) {
            parts.add("$k=${params[k]}")
        }
        parts.add(signedNonce)
        val joined = parts.joinToString("&")
        val sha1 = MessageDigest.getInstance("SHA-1").digest(joined.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(sha1, Base64.NO_WRAP)
    }

    private fun rc4XiaomiIoPost(
        region: String,
        path: String,
        dataJson: String,
        userId: String,
        serviceToken: String,
        ssecurity: String,
    ): String {
        val host = iotRegionHost(region)
        val nonceRaw = ByteArray(12)
        java.security.SecureRandom().nextBytes(nonceRaw)
        val minVal = (System.currentTimeMillis() / 60_000L).toInt()
        nonceRaw[8] = ((minVal ushr 24) and 0xFF).toByte()
        nonceRaw[9] = ((minVal ushr 16) and 0xFF).toByte()
        nonceRaw[10] = ((minVal ushr 8) and 0xFF).toByte()
        nonceRaw[11] = (minVal and 0xFF).toByte()
        val nonce = Base64.encodeToString(nonceRaw, Base64.NO_WRAP)
        val signedNonce = generateSignedNonce(ssecurity, nonce)
        val rc4Key = Base64.decode(signedNonce, Base64.DEFAULT)

        val plainParams = linkedMapOf("data" to dataJson)
        val rc4Hash = generateEncSignature(path, "POST", signedNonce, plainParams)
        plainParams["rc4_hash__"] = rc4Hash

        val encParams = linkedMapOf<String, String>()
        for ((k, v) in plainParams) {
            val enc = rc4Drop1024(rc4Key, v.toByteArray(Charsets.UTF_8))
            encParams[k] = Base64.encodeToString(enc, Base64.NO_WRAP)
        }
        val sig = generateEncSignature(path, "POST", signedNonce, encParams)
        encParams["signature"] = sig
        encParams["ssecurity"] = ssecurity
        encParams["_nonce"] = nonce

        val conn = (URL("$host$path").openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            connectTimeout = 15_000
            readTimeout = 20_000
            doOutput = true
            setRequestProperty("User-Agent", USER_AGENT)
            setRequestProperty("Accept-Encoding", "identity")
            setRequestProperty("x-xiaomi-protocal-flag-cli", "PROTOCAL-HTTP2")
            setRequestProperty("MIOT-ENCRYPT-ALGORITHM", "ENCRYPT-RC4")
            setRequestProperty("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8")
            setRequestProperty(
                "Cookie",
                "userId=$userId; yetAnotherServiceToken=$serviceToken; serviceToken=$serviceToken; locale=en_GB; is_daylight=0; channel=MI_APP_STORE; PassportDeviceId=${getOrCreateDeviceId()}",
            )
        }
        val encoded = encParams.entries.joinToString("&") { (k, v) ->
            "${URLEncoder.encode(k, "UTF-8")}=${URLEncoder.encode(v, "UTF-8")}"
        }
        OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { it.write(encoded) }
        val resp = readResp(conn, emptyMap())
        val rawBody = resp.body.trim()
        if (rawBody.startsWith("{")) return rawBody
        return try {
            val dec = rc4Drop1024(rc4Key, Base64.decode(rawBody, Base64.DEFAULT))
            String(dec, Charsets.UTF_8)
        } catch (_: Throwable) {
            rawBody
        }
    }

    /**
     * Queries Xiaomi IoT Cloud (`sid=xiaomiio`, RC4-Drop-1024) using
     * `/home/device_list` (`getHuamiDevices=1`) + `/v2/device/blt_get_beaconkey`
     * to extract paired Mi Smart Band 32-hex BLE Auth Keys.
     */
    fun fetchBandAuthKeys(): Map<String, Any?> {
        val userId = prefs.getString("user_id", null)
        val region = prefs.getString("region", "in") ?: "in"
        if (userId.isNullOrBlank()) {
            return mapOf(
                "ok" to false,
                "keys" to emptyList<Map<String, String>>(),
                "message" to "Sign in to Xiaomi Cloud below first so ENO can pull your band's 32-hex Auth Key from your Xiaomi account.",
            )
        }

        var ioSsec = prefs.getString("io_ssecurity", null)
        var ioToken = prefs.getString("io_service_token", null)
        if (ioSsec.isNullOrBlank() || ioToken.isNullOrBlank()) {
            val passToken = prefs.getString("pass_token", null).orEmpty()
            val cUserId = prefs.getString("c_user_id", null).orEmpty()
            if (passToken.isNotBlank()) {
                val acquired = runCatching { acquireXiaomiIoSession(userId, passToken, cUserId) }.getOrNull()
                if (acquired != null) {
                    ioSsec = acquired.first
                    ioToken = acquired.second
                }
            }
        }

        if (ioSsec.isNullOrBlank() || ioToken.isNullOrBlank()) {
            return mapOf(
                "ok" to false,
                "keys" to emptyList<Map<String, String>>(),
                "message" to "Sign out and sign in once more to Xiaomi Cloud below so ENO can capture the Xiaomi IoT (xiaomiio) session token for BLE key extraction.",
            )
        }

        val regionsToTry = linkedSetOf(region, "in", "sg", "cn", "de", "us")
        val found = linkedMapOf<String, Map<String, String>>()
        val hexRegex = Regex("^[0-9a-fA-F]{32}$")
        var lastErr = ""

        for (reg in regionsToTry) {
            try {
                val payload = """{"getVirtualModel":true,"getHuamiDevices":1,"get_split_device":false,"support_smart_home":true}"""
                val body = rc4XiaomiIoPost(
                    region = reg,
                    path = "/home/device_list",
                    dataJson = payload,
                    userId = userId,
                    serviceToken = ioToken,
                    ssecurity = ioSsec,
                )
                Log.d(TAG, "xiaomiio /home/device_list ($reg) body=${body.take(260)}")
                if (!body.trim().startsWith("{")) continue
                val root = JSONObject(body)
                if (root.optInt("code", -1) != 0) continue
                val list = root.optJSONObject("result")?.optJSONArray("list") ?: continue

                for (i in 0 until list.length()) {
                    val dev = list.optJSONObject(i) ?: continue
                    val name = dev.optString("name", "Mi Band")
                    val mac = dev.optString("mac", "")
                    val did = dev.optString("did", "")
                    val model = dev.optString("model", "")

                    // 1. Check direct token / extra.ble_key / encryptKey on the device object
                    val directCandidates = mutableListOf(
                        dev.optString("token", ""),
                        dev.optJSONObject("extra")?.optString("ble_key", "") ?: "",
                        dev.optJSONObject("extra")?.optString("encryptKey", "") ?: "",
                    )
                    // 2. Also query /v2/device/blt_get_beaconkey for BLE wearables / bands
                    if (did.isNotBlank() && (did.startsWith("blt.") || model.contains("band", true) || model.contains("wear", true) || model.contains("watch", true))) {
                        runCatching {
                            val bkBody = rc4XiaomiIoPost(
                                region = reg,
                                path = "/v2/device/blt_get_beaconkey",
                                dataJson = """{"did":"$did","pdid":1}""",
                                userId = userId,
                                serviceToken = ioToken,
                                ssecurity = ioSsec,
                            )
                            Log.d(TAG, "blt_get_beaconkey ($did): ${bkBody.take(180)}")
                            if (bkBody.trim().startsWith("{")) {
                                val bk = JSONObject(bkBody).optJSONObject("result")?.optString("beaconkey", "") ?: ""
                                if (bk.isNotBlank()) directCandidates.add(0, bk)
                            }
                        }
                    }

                    for (cand in directCandidates) {
                        val clean = cand.trim().replace("0x", "").lowercase(Locale.ROOT)
                        if (hexRegex.matches(clean)) {
                            found[clean] = mapOf(
                                "name" to "$name ($model)".trim(),
                                "mac" to mac,
                                "authKey" to clean,
                            )
                            break
                        }
                    }
                }
                if (found.isNotEmpty()) break
            } catch (t: Throwable) {
                lastErr = t.message ?: t.javaClass.simpleName
                Log.w(TAG, "xiaomiio ($reg) failed: $lastErr")
            }
        }

        val list = found.values.toList()
        return if (list.isNotEmpty()) {
            mapOf(
                "ok" to true,
                "keys" to list,
                "authKey" to list.first()["authKey"],
                "message" to "Extracted ${list.size} BLE Auth Key(s) (${list.first()["name"]})!",
            )
        } else {
            mapOf(
                "ok" to false,
                "keys" to emptyList<Map<String, String>>(),
                "message" to if (lastErr.isNotBlank()) {
                    "Xiaomi IoT key lookup failed ($lastErr)."
                } else {
                    "No Mi Band BLE key found under Xiaomi IoT across regions. If your band was paired in Zepp Life/Huami, use huami-token on Mac."
                },
            )
        }
    }

    fun disconnect() {
        prefs.edit().clear().apply()
        lastAuthCookies = emptyMap()
        try {
            android.webkit.CookieManager.getInstance().removeAllCookies(null)
            android.webkit.CookieManager.getInstance().flush()
        } catch (_: Throwable) {}
    }

    private fun normalizeRegion(r: String): String {
        return when (r.trim().lowercase(Locale.ROOT)) {
            "in", "i2" -> "in"
            "sg" -> "sg"
            "us" -> "us"
            "de", "eu" -> "de"
            "ru" -> "ru"
            "cn" -> "cn"
            else -> "in"
        }
    }

    private fun regionHost(region: String): String {
        return when (normalizeRegion(region)) {
            "in" -> "https://in.hlth.io.mi.com"
            "cn" -> "https://hlth.io.mi.com"
            "us" -> "https://us.hlth.io.mi.com"
            "de" -> "https://de.hlth.io.mi.com"
            "ru" -> "https://ru.hlth.io.mi.com"
            else -> "https://sg.hlth.io.mi.com"
        }
    }

    private fun signedHealthPost(
        host: String,
        path: String,
        dataJson: String,
        userId: String,
        serviceToken: String,
        ssecurity: String,
    ): String {
        val nonceBytes = ByteArray(12)
        java.security.SecureRandom().nextBytes(nonceBytes)
        val nonce = Base64.encodeToString(nonceBytes, Base64.NO_WRAP)
        val signedNonce = generateSignedNonce(ssecurity, nonce)
        val signature = generateSignature(path, signedNonce, nonce, dataJson)

        val cookies = mapOf(
            "userId" to userId,
            "serviceToken" to serviceToken,
            "PassportDeviceId" to "eno_android_client",
        )
        val form = mapOf(
            "_nonce" to nonce,
            "data" to dataJson,
            "signature" to signature,
        )
        val resp = httpPostForm("$host$path", form, cookies)
        return resp.body
    }

    private fun generateSignedNonce(ssecurity: String, nonce: String): String {
        val sha = MessageDigest.getInstance("SHA-256")
        sha.update(Base64.decode(ssecurity, Base64.DEFAULT))
        sha.update(Base64.decode(nonce, Base64.DEFAULT))
        return Base64.encodeToString(sha.digest(), Base64.NO_WRAP)
    }

    private fun generateSignature(path: String, signedNonce: String, nonce: String, data: String): String {
        val signStr = "$path&$signedNonce&$nonce&data=$data"
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(Base64.decode(signedNonce, Base64.DEFAULT), "HmacSHA256"))
        return Base64.encodeToString(mac.doFinal(signStr.toByteArray(Charsets.UTF_8)), Base64.NO_WRAP)
    }

    private fun md5Upper(input: String): String {
        val digest = MessageDigest.getInstance("MD5").digest(input.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02X".format(it) }
    }

    private fun parseXiaomiJson(raw: String): JSONObject {
        val cleaned = raw.trim().removePrefix("&&&START&&&").trim()
        return JSONObject(cleaned)
    }

    private data class HttpResp(val code: Int, val body: String, val cookies: Map<String, String>)

    private fun httpGet(urlStr: String, cookies: Map<String, String>): HttpResp {
        val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 15_000
            readTimeout = 15_000
            instanceFollowRedirects = true
            setRequestProperty("User-Agent", USER_AGENT)
            if (cookies.isNotEmpty()) {
                setRequestProperty("Cookie", cookies.entries.joinToString("; ") { "${it.key}=${it.value}" })
            }
        }
        return readResp(conn, cookies)
    }

    private fun httpPostForm(
        urlStr: String,
        form: Map<String, String>,
        cookies: Map<String, String>,
    ): HttpResp {
        val encoded = form.entries.joinToString("&") { (k, v) ->
            "${URLEncoder.encode(k, "UTF-8")}=${URLEncoder.encode(v, "UTF-8")}"
        }
        val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            connectTimeout = 15_000
            readTimeout = 15_000
            setRequestProperty("User-Agent", USER_AGENT)
            setRequestProperty("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8")
            if (cookies.isNotEmpty()) {
                setRequestProperty("Cookie", cookies.entries.joinToString("; ") { "${it.key}=${it.value}" })
            }
        }
        OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { it.write(encoded) }
        return readResp(conn, cookies)
    }

    private fun readResp(conn: HttpURLConnection, existingCookies: Map<String, String>): HttpResp {
        val code = conn.responseCode
        val stream = if (code in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
        val body = stream?.use { BufferedReader(InputStreamReader(it, Charsets.UTF_8)).readText() } ?: ""
        val merged = existingCookies.toMutableMap()
        conn.headerFields["Set-Cookie"]?.forEach { header ->
            val first = header.substringBefore(";").trim()
            val eq = first.indexOf('=')
            if (eq > 0) {
                merged[first.substring(0, eq).trim()] = first.substring(eq + 1).trim()
            }
        }
        conn.disconnect()
        return HttpResp(code, body, merged)
    }
}
