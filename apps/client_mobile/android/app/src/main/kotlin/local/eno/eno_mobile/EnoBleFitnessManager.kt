package local.eno.eno_mobile

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothClass
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.SimpleDateFormat
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.util.ArrayDeque
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec

/**
 * Direct Android BLE Fitness Band / Mi Smart Band 4/5/6 / Heart Rate Monitor connector.
 *
 * Implements:
 * - Standard BLE Heart Rate Service (0x180D / 0x2A37) + Heart Rate Control Point (0x2A39) on-demand trigger
 * - Standard BLE Battery (0x180F / 0x2A19) + Huami Battery Info (00000006)
 * - Huami / Mi Band Realtime Steps, Distance, Calories (0xFEE0 / 00000007)
 * - Huami AES-128-ECB Challenge-Response Auth (0xFEE1 / 00000009) when Auth Key is supplied
 * - Huami Activity, Sleep (Deep/Light/REM), and Continuous Heart Rate History Fetch (00000004 & 00000005)
 */
class EnoBleFitnessManager private constructor(private val appContext: Context) {

    companion object {
        private const val TAG = "ENO_BLE"
        private const val PREFS = "eno_ble_fitness"
        private const val KEY_HISTORY_JSON = "ble_daily_history_json"
        private const val KEY_HISTORY_SCHEMA = "ble_history_schema_version"
        private const val CURRENT_HISTORY_SCHEMA = 7

        private val UUID_CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
        private val UUID_HR_SERVICE = UUID.fromString("0000180d-0000-1000-8000-00805f9b34fb")
        private val UUID_HR_MEASUREMENT = UUID.fromString("00002a37-0000-1000-8000-00805f9b34fb")
        private val UUID_HR_CONTROL_POINT = UUID.fromString("00002a39-0000-1000-8000-00805f9b34fb")
        private val UUID_BATTERY_SERVICE = UUID.fromString("0000180f-0000-1000-8000-00805f9b34fb")
        private val UUID_BATTERY_LEVEL = UUID.fromString("00002a19-0000-1000-8000-00805f9b34fb")
        private val UUID_DEVICE_INFO_SERVICE = UUID.fromString("0000180a-0000-1000-8000-00805f9b34fb")
        private val UUID_MANUFACTURER = UUID.fromString("00002a29-0000-1000-8000-00805f9b34fb")
        private val UUID_MODEL_NUMBER = UUID.fromString("00002a24-0000-1000-8000-00805f9b34fb")

        // Huami / Mi Smart Band 4 / 5 / 6 GATT services & characteristics
        private val UUID_MI_BAND_SERVICE_1 = UUID.fromString("0000fee0-0000-1000-8000-00805f9b34fb")
        private val UUID_MI_BAND_SERVICE_2 = UUID.fromString("0000fee1-0000-1000-8000-00805f9b34fb")
        private val UUID_XIAOMI_MI_WEAR = UUID.fromString("0000fe95-0000-1000-8000-00805f9b34fb")
        private val UUID_MI_FETCH_CONTROL = UUID.fromString("00000004-0000-3512-2118-0009af100700")
        private val UUID_MI_ACTIVITY_DATA = UUID.fromString("00000005-0000-3512-2118-0009af100700")
        private val UUID_MI_BATTERY_INFO = UUID.fromString("00000006-0000-3512-2118-0009af100700")
        private val UUID_MI_REALTIME_STEPS = UUID.fromString("00000007-0000-3512-2118-0009af100700")
        private val UUID_MI_AUTH = UUID.fromString("00000009-0000-3512-2118-0009af100700")

        @Volatile
        private var instance: EnoBleFitnessManager? = null

        fun getInstance(context: Context): EnoBleFitnessManager {
            return instance ?: synchronized(this) {
                instance ?: EnoBleFitnessManager(context.applicationContext).also { instance = it }
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    @Volatile private var gatt: BluetoothGatt? = null
    @Volatile private var state: String = "disconnected" // disconnected, connecting, connected, error
    @Volatile private var deviceName: String = prefs.getString("device_name", "") ?: ""
    @Volatile private var deviceAddress: String = prefs.getString("device_address", "") ?: ""
    @Volatile private var authKeyHex: String = prefs.getString("auth_key", "") ?: ""
    @Volatile private var bleAuthenticated: Boolean = false
    @Volatile private var authRequired: Boolean = false
    @Volatile private var activeAuthFlag: Byte = 0x08
    @Volatile private var authFallbackTried: Boolean = false

    @Volatile private var heartRateBpm: Int? = null
    @Volatile private var heartRateAt: String? = null
    @Volatile private var heartRateTsMs: Long = 0L
    @Volatile private var heartRateMin: Int? = null
    @Volatile private var heartRateMax: Int? = null
    @Volatile private var heartRateAvg: Int? = null
    private val hrSamplesToday = CopyOnWriteArrayList<Int>()

    @Volatile private var batteryPct: Int? = null
    @Volatile private var steps: Int? = null
    @Volatile private var distanceMeters: Int? = null
    @Volatile private var calories: Int? = null
    @Volatile private var sleepMinutesToday: Int = 0
    @Volatile private var sleepDetailToday: String? = null
    @Volatile private var activeDayKey: String = LocalDate.now().toString()
    @Volatile private var manufacturer: String? = null
    @Volatile private var modelNumber: String? = null
    @Volatile private var protocolNote: String = ""
    @Volatile private var servicesSummary: List<String> = emptyList()
    @Volatile private var lastSyncMs: Long = 0L

    // Huami activity/sleep/HR history streaming state
    @Volatile private var historyFetching: Boolean = false
    @Volatile private var historyFetchStartEpochSec: Long = 0L
    @Volatile private var historyExpectedSamples: Int = 0
    @Volatile private var historySamplesReceived: Int = 0
    @Volatile private var historyChunksRemaining: Int = 0
    private val historyRawPackets = mutableListOf<ByteArray>()
    private var historyTimeoutRunnable: Runnable? = null
    private var hrKeepAliveRunnable: Runnable? = null

    private val discoveredDevices = ConcurrentHashMap<String, Map<String, Any?>>()
    private var activeScanCallback: ScanCallback? = null
    private var scanStopRunnable: Runnable? = null

    private sealed class GattOp {
        data class Read(val ch: BluetoothGattCharacteristic) : GattOp()
        data class Write(val ch: BluetoothGattCharacteristic, val data: ByteArray, val noResponse: Boolean = false) : GattOp()
        data class EnableNotify(val ch: BluetoothGattCharacteristic) : GattOp()
    }

    private val opQueue = ArrayDeque<GattOp>()
    @Volatile private var opInFlight = false

    init {
        // Wipe legacy 4-byte-decoded Mi Band 6 history cache so fresh 8-byte data is clean
        if (prefs.getInt(KEY_HISTORY_SCHEMA, 0) < CURRENT_HISTORY_SCHEMA) {
            prefs.edit()
                .remove(KEY_HISTORY_JSON)
                .putInt(KEY_HISTORY_SCHEMA, CURRENT_HISTORY_SCHEMA)
                .apply()
        }
        loadTodayFromStoredHistory()
    }

    fun hasPermissions(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            appContext.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED &&
                appContext.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
        } else {
            appContext.checkSelfPermission(Manifest.permission.BLUETOOTH) == PackageManager.PERMISSION_GRANTED
        }
    }

    fun requiredPermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            arrayOf(Manifest.permission.BLUETOOTH, Manifest.permission.BLUETOOTH_ADMIN)
        }
    }

    private fun bluetoothAdapter(): BluetoothAdapter? {
        val mgr = appContext.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        return mgr?.adapter
    }

    fun isBluetoothEnabled(): Boolean = try {
        bluetoothAdapter()?.isEnabled == true
    } catch (_: Throwable) {
        false
    }

    @SuppressLint("MissingPermission")
    fun scanDevices(durationMs: Long = 5000L, onComplete: (Map<String, Any?>) -> Unit) {
        if (!hasPermissions()) {
            onComplete(
                mapOf(
                    "ok" to false,
                    "needsPermission" to true,
                    "devices" to emptyList<Map<String, Any?>>(),
                    "message" to "Grant Nearby Devices (Bluetooth) permission to scan for your fitness band.",
                )
            )
            return
        }
        val adapter = bluetoothAdapter()
        if (adapter == null || !adapter.isEnabled) {
            onComplete(
                mapOf(
                    "ok" to false,
                    "needsPermission" to false,
                    "devices" to emptyList<Map<String, Any?>>(),
                    "message" to "Bluetooth is turned off. Turn on Bluetooth and try again.",
                )
            )
            return
        }

        stopScanInternal()
        discoveredDevices.clear()

        try {
            val mgr = appContext.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            val connectedGatt = mgr?.getConnectedDevices(BluetoothProfile.GATT).orEmpty()
            for (dev in connectedGatt) {
                val addr = dev.address ?: continue
                if (isAudioOnlyHeadset(dev)) continue
                val name = dev.name?.trim().orEmpty().ifBlank { "Connected BLE Band" }
                discoveredDevices[addr] = mapOf(
                    "address" to addr,
                    "name" to name,
                    "rssi" to 0,
                    "bonded" to (dev.bondState == BluetoothDevice.BOND_BONDED),
                    "connectedNow" to true,
                    "likelyWearable" to true,
                )
            }
        } catch (t: Throwable) {
            Log.w(TAG, "getConnectedDevices(GATT) failed: ${t.message}")
        }

        try {
            for (dev in adapter.bondedDevices.orEmpty()) {
                val addr = dev.address ?: continue
                if (isAudioOnlyHeadset(dev)) continue
                val name = dev.name?.trim().orEmpty().ifBlank { "Paired BLE Device" }
                val existing = discoveredDevices[addr]
                val connectedNow = (existing?.get("connectedNow") as? Boolean) == true
                val isWearable = connectedNow || looksLikeWearable(name) || dev.type == BluetoothDevice.DEVICE_TYPE_LE
                discoveredDevices[addr] = mapOf(
                    "address" to addr,
                    "name" to name,
                    "rssi" to 0,
                    "bonded" to true,
                    "connectedNow" to connectedNow,
                    "likelyWearable" to isWearable,
                )
            }
        } catch (t: Throwable) {
            Log.w(TAG, "bondedDevices failed: ${t.message}")
        }

        val scanner = adapter.bluetoothLeScanner
        if (scanner == null) {
            onComplete(buildScanResult())
            return
        }

        val cb = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                try {
                    val dev = result.device ?: return
                    val addr = dev.address ?: return
                    val scanName = result.scanRecord?.deviceName?.trim()
                    val devName = try { dev.name?.trim() } catch (_: Throwable) { null }
                    val name = scanName?.takeIf { it.isNotBlank() }
                        ?: devName?.takeIf { it.isNotBlank() }
                        ?: return
                    val svcUuids = result.scanRecord?.serviceUuids?.map { it.uuid } ?: emptyList()
                    val hasFitnessUuid = svcUuids.any {
                        it == UUID_HR_SERVICE || it == UUID_MI_BAND_SERVICE_1 || it == UUID_XIAOMI_MI_WEAR
                    }
                    val existing = discoveredDevices[addr]
                    val bonded = (existing?.get("bonded") as? Boolean) == true
                    val connectedNow = (existing?.get("connectedNow") as? Boolean) == true
                    discoveredDevices[addr] = mapOf(
                        "address" to addr,
                        "name" to name,
                        "rssi" to result.rssi,
                        "bonded" to bonded,
                        "connectedNow" to connectedNow,
                        "likelyWearable" to (connectedNow || hasFitnessUuid || looksLikeWearable(name)),
                    )
                } catch (_: Throwable) {}
            }

            override fun onScanFailed(errorCode: Int) {
                Log.w(TAG, "BLE scan failed with code $errorCode")
            }
        }
        activeScanCallback = cb

        try {
            val settings = ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                .build()
            scanner.startScan(null, settings, cb)
        } catch (t: Throwable) {
            Log.w(TAG, "startScan error: ${t.message}")
            onComplete(buildScanResult())
            return
        }

        val stopTask = Runnable {
            stopScanInternal()
            onComplete(buildScanResult())
        }
        scanStopRunnable = stopTask
        mainHandler.postDelayed(stopTask, durationMs)
    }

    @SuppressLint("MissingPermission")
    private fun stopScanInternal() {
        scanStopRunnable?.let { mainHandler.removeCallbacks(it) }
        scanStopRunnable = null
        val cb = activeScanCallback ?: return
        activeScanCallback = null
        try {
            bluetoothAdapter()?.bluetoothLeScanner?.stopScan(cb)
        } catch (_: Throwable) {}
    }

    private fun buildScanResult(): Map<String, Any?> {
        val sorted = discoveredDevices.values.sortedWith(
            compareByDescending<Map<String, Any?>> { (it["connectedNow"] as? Boolean) == true }
                .thenByDescending { (it["likelyWearable"] as? Boolean) == true }
                .thenByDescending { (it["bonded"] as? Boolean) == true }
                .thenByDescending { (it["rssi"] as? Int) ?: -120 }
        )
        return mapOf(
            "ok" to true,
            "needsPermission" to false,
            "devices" to sorted,
            "message" to if (sorted.isEmpty()) "No Bluetooth fitness devices found nearby." else "",
        )
    }

    @SuppressLint("MissingPermission")
    private fun isAudioOnlyHeadset(dev: BluetoothDevice): Boolean {
        return try {
            val major = dev.bluetoothClass?.majorDeviceClass
            val name = dev.name?.lowercase(Locale.ROOT).orEmpty()
            val looksAudioName = listOf("buds", "airpods", "headphone", "headset", "earbud", "speaker", "pods")
                .any { name.contains(it) }
            (major == BluetoothClass.Device.Major.AUDIO_VIDEO || looksAudioName) &&
                dev.type != BluetoothDevice.DEVICE_TYPE_LE
        } catch (_: Throwable) {
            false
        }
    }

    private fun looksLikeWearable(name: String): Boolean {
        val lower = name.lowercase(Locale.ROOT)
        return listOf(
            "xiaomi", "mi band", "mi smart band", "smart band", "redmi", "watch", "band", "tian",
            "m22", "m23", "m24", "bhr", "amazfit", "zepp", "garmin", "polar",
            "fitbit", "whoop", "galaxy fit", "huawei", "honor", "coros", "suunto", "hr", "heart"
        ).any { lower.contains(it) }
    }

    @SuppressLint("MissingPermission")
    fun connect(address: String, name: String?, authKey: String?): Map<String, Any?> {
        if (!hasPermissions()) {
            return mapOf("ok" to false, "message" to "Bluetooth permission not granted.")
        }
        val adapter = bluetoothAdapter()
        if (adapter == null || !adapter.isEnabled) {
            return mapOf("ok" to false, "message" to "Bluetooth is turned off.")
        }
        stopScanInternal()
        disconnectInternal(clearSaved = false)

        val cleanAddr = address.trim()
        val cleanName = name?.trim()?.takeIf { it.isNotBlank() } ?: cleanAddr
        val cleanKey = authKey?.trim().orEmpty()

        deviceAddress = cleanAddr
        deviceName = cleanName
        if (cleanKey.isNotBlank()) {
            authKeyHex = cleanKey
        }
        prefs.edit()
            .putString("device_address", deviceAddress)
            .putString("device_name", deviceName)
            .putString("auth_key", authKeyHex)
            .apply()

        state = "connecting"
        bleAuthenticated = false
        protocolNote = "Connecting to $cleanName via BLE GATT..."

        return try {
            val remote = adapter.getRemoteDevice(cleanAddr)
            gatt = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                remote.connectGatt(appContext, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
            } else {
                remote.connectGatt(appContext, false, gattCallback)
            }
            mapOf("ok" to true, "state" to state, "message" to protocolNote)
        } catch (t: Throwable) {
            state = "error"
            protocolNote = "BLE connect failed: ${t.message ?: t.javaClass.simpleName}"
            mapOf("ok" to false, "state" to state, "message" to protocolNote)
        }
    }

    fun saveAuthKey(key: String): Boolean {
        authKeyHex = key.trim().replace("0x", "").replace(" ", "")
        prefs.edit().putString("auth_key", authKeyHex).apply()
        val g = gatt
        if (g != null && state == "connected" && authKeyHex.length == 32) {
            authRequired = false
            startHuamiAuth(g)
            return true
        }
        return false
    }

    /**
     * Generates a fresh 16-byte AES key and sends the Huami first-time pairing
     * handshake (`0x01, 0x00, <16-byte key>`) to 0xFEE1/00000009.
     * Works on factory-reset / unpaired Mi Smart Bands so ENO can pair 100%
     * standalone without Mi Fitness! (User taps checkmark on the band screen.)
     */
    @SuppressLint("MissingPermission")
    fun pairNewAuthKey(): Map<String, Any?> {
        val g = gatt
        if (g == null || state != "connected") {
            return mapOf("ok" to false, "message" to "Connect to your band first before pairing.")
        }
        val authSvc = g.getService(UUID_MI_BAND_SERVICE_2)
        val authCh = authSvc?.getCharacteristic(UUID_MI_AUTH)
            ?: return mapOf("ok" to false, "message" to "This band does not expose the Huami Auth service (0xFEE1).")

        val keyBytes = ByteArray(16)
        java.security.SecureRandom().nextBytes(keyBytes)
        authKeyHex = keyBytes.joinToString("") { "%02x".format(it) }
        prefs.edit().putString("auth_key", authKeyHex).apply()

        val payload = ByteArray(18)
        payload[0] = 0x01
        payload[1] = 0x00
        System.arraycopy(keyBytes, 0, payload, 2, 16)

        authRequired = false
        protocolNote = "Pairing request sent — tap the checkmark (✓) on your band if prompted!"
        Log.d(TAG, "Sending Huami 0x01,0x00 standalone pairing key (${authKeyHex.take(6)}...)")
        synchronized(opQueue) {
            opQueue.add(GattOp.EnableNotify(authCh))
            opQueue.add(GattOp.Write(authCh, payload, noResponse = true))
        }
        if (!opInFlight) nextOp(g)
        return mapOf(
            "ok" to true,
            "authKey" to authKeyHex,
            "message" to protocolNote,
        )
    }

    fun disconnect(forget: Boolean = false) {
        disconnectInternal(clearSaved = forget)
    }

    @SuppressLint("MissingPermission")
    private fun disconnectInternal(clearSaved: Boolean) {
        synchronized(opQueue) {
            opQueue.clear()
            opInFlight = false
        }
        cancelHistoryWatchdog()
        stopHrKeepAlive()
        historyFetching = false
        bleAuthenticated = false
        authRequired = false
        try {
            gatt?.disconnect()
            gatt?.close()
        } catch (_: Throwable) {}
        gatt = null
        state = "disconnected"
        if (clearSaved) {
            deviceAddress = ""
            deviceName = ""
            authKeyHex = ""
            heartRateBpm = null
            heartRateAt = null
            heartRateTsMs = 0L
            heartRateMin = null
            heartRateMax = null
            heartRateAvg = null
            hrSamplesToday.clear()
            batteryPct = null
            steps = null
            distanceMeters = null
            calories = null
            sleepMinutesToday = 0
            sleepDetailToday = null
            manufacturer = null
            modelNumber = null
            servicesSummary = emptyList()
            protocolNote = ""
            lastSyncMs = 0L
            prefs.edit().clear().apply()
        }
    }

    @SuppressLint("MissingPermission")
    fun triggerHeartRateNow(): Boolean {
        val g = gatt ?: return false
        if (state != "connected") return false
        val hrSvc = g.getService(UUID_HR_SERVICE) ?: return false
        val hrMeasure = hrSvc.getCharacteristic(UUID_HR_MEASUREMENT)
        val hrCtrl = hrSvc.getCharacteristic(UUID_HR_CONTROL_POINT)
        synchronized(opQueue) {
            if (hrMeasure != null) opQueue.add(GattOp.EnableNotify(hrMeasure))
            if (hrCtrl != null) {
                // Standard Mi Band 4/5/6 HR trigger: stop continuous, start manual + continuous HR
                opQueue.add(GattOp.Write(hrCtrl, byteArrayOf(0x15, 0x01, 0x00)))
                opQueue.add(GattOp.Write(hrCtrl, byteArrayOf(0x15, 0x02, 0x01)))
                opQueue.add(GattOp.Write(hrCtrl, byteArrayOf(0x15, 0x01, 0x01)))
            }
        }
        if (!opInFlight) nextOp(g)
        startHrKeepAlive(g)
        protocolNote = "Triggered live Heart Rate sensor on $deviceName..."
        return true
    }

    private fun startHrKeepAlive(g: BluetoothGatt) {
        stopHrKeepAlive()
        val task = object : Runnable {
            @SuppressLint("MissingPermission")
            override fun run() {
                if (gatt !== g || state != "connected") return
                val hrCtrl = g.getService(UUID_HR_SERVICE)?.getCharacteristic(UUID_HR_CONTROL_POINT)
                if (hrCtrl != null) {
                    synchronized(opQueue) {
                        opQueue.add(GattOp.Write(hrCtrl, byteArrayOf(0x16)))
                    }
                    if (!opInFlight) nextOp(g)
                }
                mainHandler.postDelayed(this, 12_000L)
            }
        }
        hrKeepAliveRunnable = task
        mainHandler.postDelayed(task, 12_000L)
    }

    private fun stopHrKeepAlive() {
        hrKeepAliveRunnable?.let { mainHandler.removeCallbacks(it) }
        hrKeepAliveRunnable = null
    }

    private fun armHistoryWatchdog() {
        cancelHistoryWatchdog()
        val task = Runnable {
            if (historyFetching && historyExpectedSamples == 0) {
                historyFetching = false
                if (!bleAuthenticated) {
                    authRequired = true
                    protocolNote = "Band firmware locked HR & history (AES-128 Auth Key required on phones without Mi Fitness)."
                } else {
                    protocolNote = "Band did not respond to history request. Try Sync Band History again."
                }
                Log.w(TAG, "History fetch timed out (authRequired=$authRequired)")
            }
        }
        historyTimeoutRunnable = task
        mainHandler.postDelayed(task, 8_000L)
    }

    private fun cancelHistoryWatchdog() {
        historyTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        historyTimeoutRunnable = null
    }

    @SuppressLint("MissingPermission")
    fun syncBandHistory(days: Int = 7): Boolean {
        val g = gatt ?: return false
        if (state != "connected") return false
        if (historyFetching) {
            Log.d(TAG, "syncBandHistory ignored: fetch already in progress")
            return false
        }
        val startDt = LocalDateTime.now().minusDays(days.coerceIn(1, 14).toLong())
        historyChunksRemaining = 6
        return requestHistoryChunk(g, startDt)
    }

    @SuppressLint("MissingPermission")
    private fun requestHistoryChunk(g: BluetoothGatt, startDt: LocalDateTime): Boolean {
        val miSvc = g.getService(UUID_MI_BAND_SERVICE_1) ?: return false
        val fetchCtrl = miSvc.getCharacteristic(UUID_MI_FETCH_CONTROL) ?: return false
        val actData = miSvc.getCharacteristic(UUID_MI_ACTIVITY_DATA) ?: return false

        historyFetching = true
        historyExpectedSamples = 0
        historyFetchStartEpochSec = 0L
        historySamplesReceived = 0
        synchronized(historyRawPackets) { historyRawPackets.clear() }

        val year = startDt.year
        val tzOffsetQuarterHours = (TimeZone.getDefault().getOffset(System.currentTimeMillis()) / (15 * 60 * 1000)).toByte()
        val cmd = byteArrayOf(
            0x01,
            0x01,
            (year and 0xFF).toByte(),
            ((year shr 8) and 0xFF).toByte(),
            startDt.monthValue.toByte(),
            startDt.dayOfMonth.toByte(),
            startDt.hour.toByte(),
            startDt.minute.toByte(),
            0x00,
            tzOffsetQuarterHours,
        )
        Log.d(TAG, "Requesting Mi Band history chunk from $startDt (chunksLeft=$historyChunksRemaining)")
        protocolNote = "Syncing sleep, HR & steps history from $deviceName..."

        synchronized(opQueue) {
            opQueue.add(GattOp.EnableNotify(fetchCtrl))
            opQueue.add(GattOp.EnableNotify(actData))
            opQueue.add(GattOp.Write(fetchCtrl, cmd))
        }
        armHistoryWatchdog()
        if (!opInFlight) nextOp(g)
        return true
    }

    @SuppressLint("MissingPermission")
    fun refreshNow(): Boolean {
        val g = gatt ?: return false
        if (state != "connected") return false
        enqueueStandardReads(g)
        return true
    }

    @SuppressLint("MissingPermission")
    private fun startHuamiAuth(g: BluetoothGatt, authFlag: Byte = 0x08, isFallback: Boolean = false) {
        val authSvc = g.getService(UUID_MI_BAND_SERVICE_2) ?: return
        val authCh = authSvc.getCharacteristic(UUID_MI_AUTH) ?: return
        val keyBytes = hexToBytes(authKeyHex)
        if (keyBytes == null || keyBytes.size != 16) return
        activeAuthFlag = authFlag
        authFallbackTried = isFallback
        val reqCmd = if (authFlag == 0x08.toByte()) {
            byteArrayOf(0x02, 0x08)
        } else {
            byteArrayOf(0x02, 0x00)
        }
        Log.i(TAG, "Starting Huami AES-128-ECB auth on 0xFEE1 (flag=0x${authFlag.toInt().toString(16)}, fallback=$isFallback)...")
        protocolNote = "Authenticating with $deviceName (flag 0x${authFlag.toInt().toString(16)})..."
        synchronized(opQueue) {
            opQueue.add(GattOp.EnableNotify(authCh))
            opQueue.add(GattOp.Write(authCh, reqCmd, noResponse = true))
        }
        if (!opInFlight) nextOp(g)
    }

    private val gattCallback = object : BluetoothGattCallback() {
        @SuppressLint("MissingPermission")
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            Log.d(TAG, "onConnectionStateChange status=$status newState=$newState")
            if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                state = "connected"
                protocolNote = "Connected. Discovering fitness GATT services..."
                lastSyncMs = System.currentTimeMillis()
                try {
                    g.discoverServices()
                } catch (t: Throwable) {
                    protocolNote = "Service discovery error: ${t.message}"
                }
            } else {
                synchronized(opQueue) {
                    opQueue.clear()
                    opInFlight = false
                }
                historyFetching = false
                if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                    state = if (status == BluetoothGatt.GATT_SUCCESS) "disconnected" else "error"
                    protocolNote = when (status) {
                        BluetoothGatt.GATT_SUCCESS -> "Disconnected from $deviceName."
                        133 -> "BLE GATT busy (error 133). Retry or toggle Bluetooth."
                        8 -> "Band connection timed out (out of range)."
                        else -> "Disconnected (GATT status $status)."
                    }
                    try { g.close() } catch (_: Throwable) {}
                    if (gatt === g) gatt = null
                }
            }
        }

        @SuppressLint("MissingPermission")
        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            if (status != BluetoothGatt.GATT_SUCCESS) {
                protocolNote = "GATT service discovery failed ($status)."
                return
            }
            val names = mutableListOf<String>()
            var hasHr = false
            var hasMiBand = false
            var hasAuth = false

            for (svc in g.services) {
                when (svc.uuid) {
                    UUID_HR_SERVICE -> {
                        hasHr = true
                        names.add("Heart Rate (0x180D)")
                    }
                    UUID_BATTERY_SERVICE -> names.add("Battery (0x180F)")
                    UUID_DEVICE_INFO_SERVICE -> names.add("Device Info (0x180A)")
                    UUID_XIAOMI_MI_WEAR -> names.add("Xiaomi Mi Wear (0xFE95)")
                    UUID_MI_BAND_SERVICE_1 -> {
                        hasMiBand = true
                        names.add("Mi Band (0xFEE0)")
                    }
                    UUID_MI_BAND_SERVICE_2 -> {
                        hasAuth = true
                        names.add("Mi Auth (0xFEE1)")
                    }
                    else -> {
                        val shortHex = svc.uuid.toString().substring(4, 8).uppercase(Locale.ROOT)
                        if (shortHex != "1800" && shortHex != "1801") names.add("0x$shortHex")
                    }
                }
            }
            servicesSummary = names
            lastSyncMs = System.currentTimeMillis()
            Log.d(TAG, "Discovered BLE services on $deviceName: ${names.joinToString(", ")}")

            protocolNote = when {
                hasHr && hasMiBand -> "Mi Band connected: live Heart Rate + Steps + Sleep history fetch ready."
                hasHr -> "Standard BLE Heart Rate stream active (0x180D)."
                hasMiBand -> "Mi Band service detected (0xFEE0); reading counters & history."
                else -> "Connected (${g.services.size} GATT services)."
            }

            if (hasAuth && authKeyHex.length == 32) {
                // Authenticate FIRST before touching protected HR/history characteristics,
                // otherwise Mi Band 6 may drop the GATT link (status 19).
                startHuamiAuth(g, authFlag = 0x08, isFallback = false)
            } else {
                enqueueStandardReads(g)
                if (hasMiBand) {
                    // Attempt history fetch immediately on the active link (works if already authenticated)
                    syncBandHistory(days = 7)
                }
            }
        }

        @Deprecated("Deprecated in API 33")
        override fun onCharacteristicRead(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int
        ) {
            if (status == BluetoothGatt.GATT_SUCCESS) {
                @Suppress("DEPRECATION")
                handleCharacteristicValue(g, characteristic.uuid, characteristic.value ?: ByteArray(0))
            }
            nextOp(g)
        }

        override fun onCharacteristicRead(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
            status: Int
        ) {
            if (status == BluetoothGatt.GATT_SUCCESS) {
                handleCharacteristicValue(g, characteristic.uuid, value)
            }
            nextOp(g)
        }

        override fun onCharacteristicWrite(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int
        ) {
            Log.d(TAG, "onCharacteristicWrite uuid=${characteristic.uuid} status=$status")
            nextOp(g)
        }

        @Deprecated("Deprecated in API 33")
        override fun onCharacteristicChanged(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic
        ) {
            @Suppress("DEPRECATION")
            handleCharacteristicValue(g, characteristic.uuid, characteristic.value ?: ByteArray(0))
        }

        override fun onCharacteristicChanged(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray
        ) {
            handleCharacteristicValue(g, characteristic.uuid, value)
        }

        override fun onDescriptorWrite(
            g: BluetoothGatt,
            descriptor: BluetoothGattDescriptor,
            status: Int
        ) {
            nextOp(g)
        }
    }

    @SuppressLint("MissingPermission")
    private fun enqueueStandardReads(g: BluetoothGatt) {
        synchronized(opQueue) {
            g.getService(UUID_HR_SERVICE)?.let { hrSvc ->
                hrSvc.getCharacteristic(UUID_HR_MEASUREMENT)?.let {
                    opQueue.add(GattOp.EnableNotify(it))
                }
                // Trigger on-demand HR sensor right away so live BPM starts immediately!
                hrSvc.getCharacteristic(UUID_HR_CONTROL_POINT)?.let { ctrl ->
                    opQueue.add(GattOp.Write(ctrl, byteArrayOf(0x15, 0x02, 0x01)))
                    opQueue.add(GattOp.Write(ctrl, byteArrayOf(0x15, 0x01, 0x01)))
                }
            }
            g.getService(UUID_BATTERY_SERVICE)?.getCharacteristic(UUID_BATTERY_LEVEL)?.let {
                opQueue.add(GattOp.Read(it))
            }
            g.getService(UUID_DEVICE_INFO_SERVICE)?.let { info ->
                info.getCharacteristic(UUID_MANUFACTURER)?.let { opQueue.add(GattOp.Read(it)) }
                info.getCharacteristic(UUID_MODEL_NUMBER)?.let { opQueue.add(GattOp.Read(it)) }
            }
            g.getService(UUID_MI_BAND_SERVICE_1)?.let { miSvc ->
                miSvc.getCharacteristic(UUID_MI_BATTERY_INFO)?.let { opQueue.add(GattOp.Read(it)) }
                miSvc.getCharacteristic(UUID_MI_REALTIME_STEPS)?.let {
                    opQueue.add(GattOp.Read(it))
                    opQueue.add(GattOp.EnableNotify(it))
                }
            }
        }
        if (!opInFlight) nextOp(g)
    }

    @SuppressLint("MissingPermission")
    private fun nextOp(g: BluetoothGatt) {
        val op = synchronized(opQueue) {
            if (opQueue.isEmpty()) {
                opInFlight = false
                null
            } else {
                opInFlight = true
                opQueue.removeFirst()
            }
        } ?: return

        try {
            when (op) {
                is GattOp.Read -> {
                    if (!g.readCharacteristic(op.ch)) nextOp(g)
                }
                is GattOp.Write -> {
                    val supportsNoResp =
                        (op.ch.properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0
                    val supportsDefault =
                        (op.ch.properties and BluetoothGattCharacteristic.PROPERTY_WRITE) != 0
                    val writeType = when {
                        op.noResponse && supportsNoResp -> BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
                        !supportsDefault && supportsNoResp -> BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
                        else -> BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                    }
                    Log.d(TAG, "GATT write uuid=${op.ch.uuid} len=${op.data.size} type=$writeType")
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val rc = g.writeCharacteristic(op.ch, op.data, writeType)
                        if (rc != android.bluetooth.BluetoothStatusCodes.SUCCESS) {
                            Log.w(TAG, "writeCharacteristic failed rc=$rc")
                            nextOp(g)
                        }
                    } else {
                        @Suppress("DEPRECATION")
                        op.ch.writeType = writeType
                        @Suppress("DEPRECATION")
                        op.ch.value = op.data
                        @Suppress("DEPRECATION")
                        if (!g.writeCharacteristic(op.ch)) nextOp(g)
                    }
                }
                is GattOp.EnableNotify -> {
                    g.setCharacteristicNotification(op.ch, true)
                    val cccd = op.ch.getDescriptor(UUID_CCCD)
                    if (cccd != null) {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            g.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
                        } else {
                            @Suppress("DEPRECATION")
                            cccd.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                            @Suppress("DEPRECATION")
                            g.writeDescriptor(cccd)
                        }
                    } else {
                        nextOp(g)
                    }
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "GATT op error: ${t.message}")
            nextOp(g)
        }
    }

    @SuppressLint("MissingPermission")
    private fun handleCharacteristicValue(g: BluetoothGatt, uuid: UUID, bytes: ByteArray) {
        if (bytes.isEmpty()) return
        lastSyncMs = System.currentTimeMillis()
        when (uuid) {
            UUID_HR_MEASUREMENT -> {
                val flags = bytes[0].toInt() and 0xFF
                val is16Bit = (flags and 0x01) != 0
                val bpm = if (is16Bit && bytes.size >= 3) {
                    ((bytes[1].toInt() and 0xFF) or ((bytes[2].toInt() and 0xFF) shl 8))
                } else if (bytes.size >= 2) {
                    bytes[1].toInt() and 0xFF
                } else {
                    0
                }
                if (bpm in 25..240) {
                    heartRateBpm = bpm
                    heartRateTsMs = System.currentTimeMillis()
                    heartRateAt = SimpleDateFormat("h:mm:ss a", Locale.getDefault()).format(Date(heartRateTsMs))
                    hrSamplesToday.add(bpm)
                    if (hrSamplesToday.size > 500) hrSamplesToday.removeAt(0)
                    heartRateMin = hrSamplesToday.minOrNull()
                    heartRateMax = hrSamplesToday.maxOrNull()
                    heartRateAvg = hrSamplesToday.average().toInt()
                    Log.d(TAG, "Live BLE HR: $bpm bpm (min=$heartRateMin max=$heartRateMax avg=$heartRateAvg)")
                }
            }
            UUID_BATTERY_LEVEL -> {
                val pct = bytes[0].toInt() and 0xFF
                if (pct in 0..100) batteryPct = pct
            }
            UUID_MI_BATTERY_INFO -> {
                if (bytes.size >= 2) {
                    val pct = bytes[1].toInt() and 0xFF
                    if (pct in 0..100) batteryPct = pct
                }
            }
            UUID_MANUFACTURER -> {
                manufacturer = bytes.toString(Charsets.UTF_8).trim().takeIf { it.isNotBlank() }
            }
            UUID_MODEL_NUMBER -> {
                modelNumber = bytes.toString(Charsets.UTF_8).trim().takeIf { it.isNotBlank() }
            }
            UUID_MI_REALTIME_STEPS -> {
                if (bytes.size >= 5) {
                    val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
                    val s = buf.getInt(1)
                    if (s in 0..250_000) steps = s
                    if (bytes.size >= 9) {
                        val m = buf.getInt(5)
                        if (m in 0..500_000) distanceMeters = m
                    }
                    if (bytes.size >= 13) {
                        val c = buf.getInt(9)
                        if (c in 0..50_000) calories = c
                    }
                    Log.d(TAG, "Mi Band realtime steps=$steps dist=${distanceMeters}m kcal=$calories")
                    persistTodayLiveSnapshot()
                }
            }
            UUID_MI_AUTH -> {
                handleHuamiAuthResponse(g, bytes)
            }
            UUID_MI_FETCH_CONTROL -> {
                handleHuamiFetchControl(g, bytes)
            }
            UUID_MI_ACTIVITY_DATA -> {
                handleHuamiActivityPacket(bytes)
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun handleHuamiAuthResponse(g: BluetoothGatt, bytes: ByteArray) {
        if (bytes.size < 3 || bytes[0] != 0x10.toByte()) return
        val cmd = bytes[1].toInt() and 0xFF
        val status = bytes[2].toInt() and 0xFF
        val hexBytes = bytes.joinToString(" ") { "%02x".format(it) }
        Log.i(TAG, "Huami Auth response cmd=0x${cmd.toString(16)} status=0x${status.toString(16)} len=${bytes.size} raw=[$hexBytes]")
        if (cmd == 0x01 && status == 0x01) {
            // Standalone key accepted on band! Request random challenge immediately.
            protocolNote = "Band accepted new pairing key! Completing AES-128 handshake..."
            val authCh = g.getService(UUID_MI_BAND_SERVICE_2)?.getCharacteristic(UUID_MI_AUTH) ?: return
            synchronized(opQueue) {
                opQueue.add(GattOp.Write(authCh, byteArrayOf(0x02, activeAuthFlag), noResponse = true))
            }
            if (!opInFlight) nextOp(g)
        } else if (cmd == 0x01) {
            authRequired = true
            protocolNote = "Band is already paired to another phone/Mi Fitness. Enter its 32-hex Auth Key (or reset band to pair fresh)."
        } else if (cmd == 0x02 && status == 0x01 && bytes.size >= 19) {
            val challenge = bytes.copyOfRange(3, 19)
            val keyBytes = hexToBytes(authKeyHex) ?: return
            try {
                val cipher = Cipher.getInstance("AES/ECB/NoPadding")
                cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(keyBytes, "AES"))
                val encrypted = cipher.doFinal(challenge)
                val payload = ByteArray(18)
                payload[0] = 0x03
                payload[1] = activeAuthFlag
                System.arraycopy(encrypted, 0, payload, 2, 16)
                val authCh = g.getService(UUID_MI_BAND_SERVICE_2)?.getCharacteristic(UUID_MI_AUTH) ?: return
                Log.i(TAG, "Sending AES-128-ECB challenge response (flag=0x${activeAuthFlag.toInt().toString(16)})")
                synchronized(opQueue) {
                    opQueue.add(GattOp.Write(authCh, payload, noResponse = true))
                }
                if (!opInFlight) nextOp(g)
            } catch (t: Throwable) {
                protocolNote = "AES auth error: ${t.message}"
            }
        } else if (cmd == 0x02 && !authFallbackTried) {
            val altFlag: Byte = if (activeAuthFlag == 0x08.toByte()) 0x00 else 0x08
            Log.i(TAG, "Huami cmd=0x02 rejected (status=0x${status.toString(16)}); retrying with flag=0x${altFlag.toInt().toString(16)}")
            startHuamiAuth(g, authFlag = altFlag, isFallback = true)
        } else if (cmd == 0x03 && status == 0x01) {
            bleAuthenticated = true
            authRequired = false
            protocolNote = "Unlocked $deviceName via AES-128! Syncing live HR + 14-day sleep & steps..."
            Log.i(TAG, "Huami AES-128-ECB Auth SUCCEEDED!")
            enqueueStandardReads(g)
            triggerHeartRateNow()
            syncBandHistory(days = 14)
        } else if (cmd == 0x03 && !authFallbackTried) {
            val altFlag: Byte = if (activeAuthFlag == 0x08.toByte()) 0x00 else 0x08
            Log.i(TAG, "Huami cmd=0x03 rejected (status=0x${status.toString(16)}); retrying with flag=0x${altFlag.toInt().toString(16)}")
            startHuamiAuth(g, authFlag = altFlag, isFallback = true)
        } else if (cmd == 0x03) {
            bleAuthenticated = false
            authRequired = true
            protocolNote = "Mi Band Auth Key rejected (status 0x${status.toString(16)}). Verify this is the band's 32-hex BLE Auth Key."
        }
    }

    @SuppressLint("MissingPermission")
    private fun handleHuamiFetchControl(g: BluetoothGatt, bytes: ByteArray) {
        if (bytes.size < 3 || bytes[0] != 0x10.toByte()) return
        val cmd = bytes[1].toInt() and 0xFF
        val status = bytes[2].toInt() and 0xFF
        Log.d(TAG, "Huami FetchControl cmd=0x${cmd.toString(16)} status=0x${status.toString(16)} len=${bytes.size}")
        when {
            cmd == 0x01 && status == 0x01 && bytes.size >= 15 -> {
                cancelHistoryWatchdog()
                authRequired = false
                synchronized(historyRawPackets) { historyRawPackets.clear() }
                historySamplesReceived = 0
                val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
                val totalSamples = buf.getInt(3)
                historyExpectedSamples = totalSamples
                val year = buf.getShort(7).toInt() and 0xFFFF
                val month = (bytes[9].toInt() and 0xFF).coerceIn(1, 12)
                val day = (bytes[10].toInt() and 0xFF).coerceIn(1, 31)
                val hour = (bytes[11].toInt() and 0xFF).coerceIn(0, 23)
                val minute = (bytes[12].toInt() and 0xFF).coerceIn(0, 59)
                val second = (bytes[13].toInt() and 0xFF).coerceIn(0, 59)
                historyFetchStartEpochSec = runCatching {
                    LocalDateTime.of(year, month, day, hour, minute, second)
                        .atZone(ZoneId.systemDefault())
                        .toEpochSecond()
                }.getOrElse { 0L }
                Log.d(TAG, "Band history header: totalSamples=$totalSamples start=$year-$month-$day $hour:$minute")
                if (totalSamples > 0 && historyFetchStartEpochSec > 0L) {
                    val fetchCtrl = g.getService(UUID_MI_BAND_SERVICE_1)?.getCharacteristic(UUID_MI_FETCH_CONTROL)
                    if (fetchCtrl != null) {
                        synchronized(opQueue) { opQueue.add(GattOp.Write(fetchCtrl, byteArrayOf(0x02))) }
                        if (!opInFlight) nextOp(g)
                    }
                } else {
                    historyFetching = false
                    protocolNote = "Band history is up to date."
                }
            }
            cmd == 0x02 && status == 0x01 -> {
                // Current chunk finished! Decode and chain next chunk if we haven't reached now yet.
                val lastEndSec = decodeAndPersistHistory()
                val nowSec = System.currentTimeMillis() / 1000L
                if (lastEndSec > 0L && lastEndSec < nowSec - 1800L && historyChunksRemaining > 1) {
                    historyChunksRemaining--
                    val nextDt = Instant.ofEpochSecond(lastEndSec + 60L)
                        .atZone(ZoneId.systemDefault())
                        .toLocalDateTime()
                    requestHistoryChunk(g, nextDt)
                } else {
                    historyFetching = false
                }
            }
            status == 0x04 -> {
                cancelHistoryWatchdog()
                historyFetching = false
                authRequired = true
                protocolNote = "Band firmware locked HR & history (AES-128 Auth Key required on phones without Mi Fitness)."
            }
        }
    }

    private fun handleHuamiActivityPacket(bytes: ByteArray) {
        // Byte 0 is the packet sequence counter; bytes[1..] are raw minute sample bytes (4 or 8 bytes/sample).
        if (bytes.size < 5) return
        val payload = bytes.copyOfRange(1, bytes.size)
        synchronized(historyRawPackets) {
            historyRawPackets.add(payload)
            historySamplesReceived = historyRawPackets.size
        }
    }

    private fun decodeAndPersistHistory(): Long {
        if (historyExpectedSamples <= 0 || historyFetchStartEpochSec <= 0L) {
            Log.w(TAG, "Skipping decode: missing valid header (expected=$historyExpectedSamples, start=$historyFetchStartEpochSec)")
            return 0L
        }
        val packets = synchronized(historyRawPackets) {
            val copy = historyRawPackets.toList()
            historyRawPackets.clear()
            copy
        }
        if (packets.isEmpty()) {
            protocolNote = "Band history sync complete (0 new minute samples)."
            return 0L
        }
        val totalPayloadBytes = packets.sumOf { it.size }
        // Auto-detect Mi Band 5/6 (8-byte samples) vs Mi Band 3/4 (4-byte samples) using header totalSamples!
        val bytesPerSample = if ((totalPayloadBytes / historyExpectedSamples) >= 8) {
            8
        } else if (deviceName.contains("Band 5", ignoreCase = true) || deviceName.contains("Band 6", ignoreCase = true)) {
            8
        } else {
            4
        }
        val sampleCount = (totalPayloadBytes / bytesPerSample).coerceAtMost(historyExpectedSamples)
        val flat = ByteArray(totalPayloadBytes)
        var pos = 0
        for (p in packets) {
            System.arraycopy(p, 0, flat, pos, p.size)
            pos += p.size
        }

        val zone = ZoneId.systemDefault()
        val nowSec = System.currentTimeMillis() / 1000L
        val startSec = if (historyFetchStartEpochSec > 0L) historyFetchStartEpochSec else (nowSec - sampleCount * 60L)
        val todayKey = LocalDate.now(zone).toString()

        data class DayAgg(
            var steps: Int = 0,
            var deepMin: Int = 0,
            var lightMin: Int = 0,
            var remMin: Int = 0,
            var awakeMin: Int = 0,
            var timeInBedMin: Int = 0,
            var napMin: Int = 0,
            var sleepStart: String = "",
            var sleepWake: String = "",
            var sleepStages: List<Pair<String, Int>> = emptyList(),
            val hrs: MutableList<Int> = mutableListOf(),
            val hrsByHour: MutableMap<Int, MutableList<Int>> = mutableMapOf(),
        )

        val byDay = linkedMapOf<String, DayAgg>()
        val kindCounts = mutableMapOf<Int, Int>()

        // Pass 1: Decode steps, HR, and collect minute-level sleep flags for contiguous session detection.
        val sampleTimestamps = LongArray(sampleCount)
        val sampleBaseKinds = IntArray(sampleCount)
        var validCount = 0

        for (i in 0 until sampleCount) {
            val offset = i * bytesPerSample
            val kind = flat[offset].toInt() and 0xFF
            // On Mi Band 5/6, bit 7 (0x80) is a flag bit; bits 0..6 are the Huami activity/sleep category:
            // 112 (0x70) = Light Sleep, 122 (0x7A) = Deep Sleep, 123 (0x7B) = REM Sleep.
            // 121 (0x79) / 124 (0x7C) = Awake / transition in bed (do NOT count as asleep!).
            val baseKind = kind and 0x7F
            val stp = flat[offset + 2].toInt() and 0xFF
            val hr = flat[offset + 3].toInt() and 0xFF
            val tsSec = startSec + i * 60L
            if (tsSec > nowSec + 300L) break

            sampleTimestamps[validCount] = tsSec
            sampleBaseKinds[validCount] = baseKind
            validCount++

            kindCounts[baseKind] = (kindCounts[baseKind] ?: 0) + 1
            val dt = Instant.ofEpochSecond(tsSec).atZone(zone).toLocalDateTime()
            val isNotWorn = baseKind == 0 || baseKind == 3 || baseKind == 6 || baseKind == 83 || baseKind == 99 || baseKind == 100 || baseKind == 115 || baseKind == 126 || baseKind == 127

            val dayKey = dt.toLocalDate().toString()
            val agg = byDay.getOrPut(dayKey) { DayAgg() }
            if (!isNotWorn && stp in 1..250) {
                agg.steps += stp
            }
            if (hr in 30..220) {
                agg.hrs.add(hr)
                agg.hrsByHour.getOrPut(dt.hour) { mutableListOf() }.add(hr)
            }
        }

        // Pass 2: Detect real contiguous sleep sessions (>= 20 asleep minutes, bridging <= 5 min awake gaps).
        // Separates main overnight sleep (matching the band's screen) from daytime naps!
        data class SleepSession(
            val wakeDayKey: String,
            val startIdx: Int,
            val endIdx: Int,
            val lightMin: Int,
            val deepMin: Int,
            val remMin: Int,
            val startLabel: String,
            val wakeLabel: String,
        ) {
            val totalMin: Int get() = lightMin + deepMin + remMin
        }

        val sessionsByDay = mutableMapOf<String, MutableList<SleepSession>>()
        var inSession = false
        var sessStartIdx = 0
        var sessLastSleepIdx = 0
        var gapCount = 0
        var sLight = 0
        var sDeep = 0
        var sRem = 0

        fun flushSession() {
            val total = sLight + sDeep + sRem
            if (inSession && total >= 20) {
                val startDt = Instant.ofEpochSecond(sampleTimestamps[sessStartIdx]).atZone(zone).toLocalDateTime()
                val wakeDt = Instant.ofEpochSecond(sampleTimestamps[sessLastSleepIdx]).atZone(zone).toLocalDateTime()
                val wakeDayKey = wakeDt.toLocalDate().toString()
                val startLbl = "%02d:%02d".format(startDt.hour, startDt.minute)
                val wakeLbl = "%02d:%02d".format(wakeDt.hour, wakeDt.minute)
                sessionsByDay.getOrPut(wakeDayKey) { mutableListOf() }.add(
                    SleepSession(
                        wakeDayKey = wakeDayKey,
                        startIdx = sessStartIdx,
                        endIdx = sessLastSleepIdx,
                        lightMin = sLight,
                        deepMin = sDeep,
                        remMin = sRem,
                        startLabel = startLbl,
                        wakeLabel = wakeLbl,
                    )
                )
            }
            inSession = false
            gapCount = 0
            sLight = 0
            sDeep = 0
            sRem = 0
        }

        for (i in 0 until validCount) {
            val bk = sampleBaseKinds[i]
            val isAsleep = bk == 112 || bk == 122 || bk == 123
            if (isAsleep) {
                if (!inSession) {
                    inSession = true
                    sessStartIdx = i
                }
                sessLastSleepIdx = i
                gapCount = 0
                when (bk) {
                    122 -> sDeep++
                    123 -> sRem++
                    112 -> sLight++
                }
            } else if (inSession) {
                gapCount++
                // End session after > 5 consecutive non-sleep minutes
                if (gapCount > 5) {
                    flushSession()
                }
            }
        }
        flushSession()

        for ((dayKey, sessions) in sessionsByDay) {
            val agg = byDay.getOrPut(dayKey) { DayAgg() }
            val main = sessions.maxByOrNull { it.totalMin } ?: continue
            agg.deepMin = main.deepMin
            agg.lightMin = main.lightMin
            agg.remMin = main.remMin
            agg.napMin = sessions.filter { it !== main }.sumOf { it.totalMin }
            agg.sleepStart = main.startLabel
            agg.sleepWake = main.wakeLabel
            val spanMin = (main.endIdx - main.startIdx + 1).coerceAtLeast(main.totalMin)
            agg.timeInBedMin = spanMin
            agg.awakeMin = (spanMin - main.totalMin).coerceAtLeast(0)

            // Build run-length encoded stage timeline for the hypnogram chart
            val stages = mutableListOf<Pair<String, Int>>()
            var curStage = ""
            var curLen = 0
            for (idx in main.startIdx..main.endIdx) {
                val st = when (sampleBaseKinds[idx]) {
                    122 -> "deep"
                    123 -> "rem"
                    112 -> "light"
                    else -> "awake"
                }
                if (st == curStage) {
                    curLen++
                } else {
                    if (curLen > 0) stages.add(curStage to curLen)
                    curStage = st
                    curLen = 1
                }
            }
            if (curLen > 0) stages.add(curStage to curLen)
            agg.sleepStages = stages
        }

        val topKinds = kindCounts.entries.sortedByDescending { it.value }.take(8)
            .joinToString(", ") { "${it.key}:${it.value}" }
        Log.d(
            TAG,
            "Decoded $validCount samples (${bytesPerSample}B/sample, expected=$historyExpectedSamples) across ${byDay.size} days. Top baseKinds=[$topKinds]"
        )

        // Replace stored days cleanly (no double-counting!) and keep TODAY's steps authoritative from live 00000007
        val existingRoot = runCatching {
            JSONObject(prefs.getString(KEY_HISTORY_JSON, "{}") ?: "{}")
        }.getOrElse { JSONObject() }

        for ((dayKey, agg) in byDay) {
            val sleepTotal = agg.deepMin + agg.lightMin + agg.remMin
            val authoritativeSteps = if (dayKey == todayKey && (steps ?: 0) > 0) {
                steps!!
            } else {
                agg.steps
            }
            val eff = if (agg.timeInBedMin > 0) {
                ((sleepTotal * 100.0) / agg.timeInBedMin).toInt().coerceIn(0, 100)
            } else 0
            val durScore = ((sleepTotal / 480.0).coerceIn(0.0, 1.0) * 60.0)
            val effScore = (eff / 100.0) * 25.0
            val deepBonus = if (sleepTotal > 0) ((agg.deepMin.toDouble() / sleepTotal) / 0.15).coerceIn(0.0, 1.0) * 15.0 else 0.0
            val sleepScore = if (sleepTotal > 0) (durScore + effScore + deepBonus).toInt().coerceIn(1, 100) else 0

            val stagesArr = JSONArray()
            for ((st, mins) in agg.sleepStages) {
                stagesArr.put(JSONObject().apply {
                    put("stage", st)
                    put("minutes", mins)
                })
            }
            val hrHourlyArr = JSONArray()
            for (h in 0..23) {
                val list = agg.hrsByHour[h] ?: continue
                if (list.isEmpty()) continue
                hrHourlyArr.put(JSONObject().apply {
                    put("hour", h)
                    put("avg", list.average().toInt())
                    put("min", list.min())
                    put("max", list.max())
                })
            }

            val obj = JSONObject().apply {
                put("steps", authoritativeSteps)
                put("sleepMinutes", sleepTotal)
                put("deepMin", agg.deepMin)
                put("lightMin", agg.lightMin)
                put("remMin", agg.remMin)
                put("awakeMin", agg.awakeMin)
                put("timeInBedMin", agg.timeInBedMin)
                put("sleepEfficiency", eff)
                put("sleepScore", sleepScore)
                put("sleepStart", agg.sleepStart)
                put("sleepWake", agg.sleepWake)
                put("sleepStages", stagesArr)
                put("hrHourly", hrHourlyArr)
                put("napMin", agg.napMin)
                if (agg.hrs.isNotEmpty()) {
                    put("heartRateMin", agg.hrs.min())
                    put("heartRateMax", agg.hrs.max())
                    put("heartRateAvg", agg.hrs.average().toInt())
                }
            }
            existingRoot.put(dayKey, obj)
            Log.d(
                TAG,
                "BLE Day $dayKey: steps=$authoritativeSteps mainSleep=${sleepTotal}m (D:${agg.deepMin}/L:${agg.lightMin}/R:${agg.remMin}) nap=${agg.napMin}m hrs=${agg.hrs.size}"
            )
        }

        prefs.edit()
            .putInt(KEY_HISTORY_SCHEMA, CURRENT_HISTORY_SCHEMA)
            .putString(KEY_HISTORY_JSON, existingRoot.toString())
            .apply()
        loadTodayFromStoredHistory()
        protocolNote = "Synced $sampleCount minutes (${byDay.size} days) directly from $deviceName."
        return if (validCount > 0) sampleTimestamps[validCount - 1] else 0L
    }

    private fun persistTodayLiveSnapshot() {
        try {
            ensureCurrentDayRolledOver()
            val todayKey = LocalDate.now().toString()
            val root = runCatching {
                JSONObject(prefs.getString(KEY_HISTORY_JSON, "{}") ?: "{}")
            }.getOrElse { JSONObject() }
            // Mutate the existing day JSON in place so we NEVER wipe sleepStages,
            // sleepScore, sleepEfficiency, timeInBedMin, sleepStart, sleepWake, or hrHourly!
            val obj = root.optJSONObject(todayKey) ?: JSONObject()
            if ((steps ?: 0) > 0) {
                obj.put("steps", steps!!)
            } else if (!obj.has("steps")) {
                obj.put("steps", 0)
            }
            if (heartRateAvg != null) {
                obj.put("heartRateMin", heartRateMin ?: heartRateAvg)
                obj.put("heartRateMax", heartRateMax ?: heartRateAvg)
                obj.put("heartRateAvg", heartRateAvg)
            }
            root.put(todayKey, obj)
            prefs.edit().putString(KEY_HISTORY_JSON, root.toString()).apply()
        } catch (_: Throwable) {}
    }

    private fun ensureCurrentDayRolledOver() {
        val nowKey = LocalDate.now().toString()
        if (activeDayKey != nowKey) {
            Log.d(TAG, "Midnight rollover detected: $activeDayKey -> $nowKey; resetting Today counters")
            activeDayKey = nowKey
            steps = 0
            distanceMeters = 0
            calories = 0
            sleepMinutesToday = 0
            sleepDetailToday = null
            heartRateMin = null
            heartRateMax = null
            heartRateAvg = null
            hrSamplesToday.clear()
            loadTodayFromStoredHistory()
        }
    }

    private fun loadTodayFromStoredHistory() {
        val todayKey = LocalDate.now().toString()
        activeDayKey = todayKey
        // Reset Today's sleep & HR summary first so yesterday's values never leak past midnight
        sleepMinutesToday = 0
        sleepDetailToday = null
        val root = runCatching {
            JSONObject(prefs.getString(KEY_HISTORY_JSON, "{}") ?: "{}")
        }.getOrNull() ?: return
        val obj = root.optJSONObject(todayKey) ?: return
        val s = obj.optInt("steps", 0)
        // Only seed steps from stored history if live 00000007 hasn't reported yet
        if ((steps ?: 0) == 0 && s > 0) steps = s
        val sl = obj.optInt("sleepMinutes", 0)
        if (sl > 0) {
            sleepMinutesToday = sl
            val d = obj.optInt("deepMin", 0)
            val l = obj.optInt("lightMin", 0)
            val r = obj.optInt("remMin", 0)
            val nap = obj.optInt("napMin", 0)
            val parts = mutableListOf<String>()
            if (d > 0) parts.add("Deep ${d}m")
            if (l > 0) parts.add("Light ${l}m")
            if (r > 0) parts.add("REM ${r}m")
            if (nap > 0) parts.add("+Nap ${nap / 60}h ${nap % 60}m")
            sleepDetailToday = if (parts.isNotEmpty()) parts.joinToString(" · ") else "BLE Band"
        }
        if (heartRateAvg == null && obj.has("heartRateAvg")) {
            heartRateMin = obj.optInt("heartRateMin").takeIf { it > 0 }
            heartRateMax = obj.optInt("heartRateMax").takeIf { it > 0 }
            heartRateAvg = obj.optInt("heartRateAvg").takeIf { it > 0 }
        }
    }

    fun getStoredHistoryDays(): Map<String, Map<String, Any?>> {
        val root = runCatching {
            JSONObject(prefs.getString(KEY_HISTORY_JSON, "{}") ?: "{}")
        }.getOrNull() ?: return emptyMap()
        val out = mutableMapOf<String, Map<String, Any?>>()
        val keys = root.keys()
        while (keys.hasNext()) {
            val k = keys.next()
            val obj = root.optJSONObject(k) ?: continue
            val stagesList = mutableListOf<Map<String, Any?>>()
            val sArr = obj.optJSONArray("sleepStages")
            if (sArr != null) {
                for (i in 0 until sArr.length()) {
                    val item = sArr.optJSONObject(i) ?: continue
                    stagesList.add(mapOf("stage" to item.optString("stage"), "minutes" to item.optInt("minutes")))
                }
            }
            val hrHourlyList = mutableListOf<Map<String, Any?>>()
            val hArr = obj.optJSONArray("hrHourly")
            if (hArr != null) {
                for (i in 0 until hArr.length()) {
                    val item = hArr.optJSONObject(i) ?: continue
                    hrHourlyList.add(
                        mapOf(
                            "hour" to item.optInt("hour"),
                            "avg" to item.optInt("avg"),
                            "min" to item.optInt("min"),
                            "max" to item.optInt("max"),
                        )
                    )
                }
            }
            out[k] = mapOf(
                "steps" to obj.optInt("steps", 0),
                "sleepMinutes" to obj.optInt("sleepMinutes", 0),
                "deepMin" to obj.optInt("deepMin", 0),
                "lightMin" to obj.optInt("lightMin", 0),
                "remMin" to obj.optInt("remMin", 0),
                "awakeMin" to obj.optInt("awakeMin", 0),
                "timeInBedMin" to obj.optInt("timeInBedMin", 0),
                "sleepEfficiency" to obj.optInt("sleepEfficiency", 0),
                "sleepScore" to obj.optInt("sleepScore", 0),
                "sleepStart" to obj.optString("sleepStart", ""),
                "sleepWake" to obj.optString("sleepWake", ""),
                "napMin" to obj.optInt("napMin", 0),
                "sleepStages" to stagesList,
                "hrHourly" to hrHourlyList,
                "heartRateMin" to obj.optInt("heartRateMin", -1).takeIf { it > 0 },
                "heartRateMax" to obj.optInt("heartRateMax", -1).takeIf { it > 0 },
                "heartRateAvg" to obj.optInt("heartRateAvg", -1).takeIf { it > 0 },
            )
        }
        return out
    }

    private fun hexToBytes(hex: String): ByteArray? {
        val clean = hex.trim().replace("0x", "").replace(" ", "")
        if (clean.length % 2 != 0) return null
        return try {
            ByteArray(clean.length / 2) { i ->
                clean.substring(i * 2, i * 2 + 2).toInt(16).toByte()
            }
        } catch (_: Throwable) {
            null
        }
    }

    fun getSnapshot(): Map<String, Any?> {
        ensureCurrentDayRolledOver()
        val freshHr = heartRateBpm != null && (System.currentTimeMillis() - heartRateTsMs) < 10 * 60_000L
        return mapOf(
            "hasPermission" to hasPermissions(),
            "bluetoothEnabled" to isBluetoothEnabled(),
            "state" to state,
            "connected" to (state == "connected"),
            "authenticated" to bleAuthenticated,
            "authRequired" to authRequired,
            "historyFetching" to historyFetching,
            "historySamplesReceived" to historySamplesReceived,
            "deviceName" to deviceName,
            "deviceAddress" to deviceAddress,
            "hasAuthKey" to (authKeyHex.length == 32),
            "heartRateBpm" to if (freshHr) heartRateBpm else null,
            "heartRateAt" to if (freshHr) heartRateAt else null,
            "heartRateMin" to heartRateMin,
            "heartRateMax" to heartRateMax,
            "heartRateAvg" to heartRateAvg,
            "batteryPct" to batteryPct,
            "steps" to steps,
            "distanceKm" to distanceMeters?.let { Math.round((it / 1000.0) * 100.0) / 100.0 },
            "calories" to calories,
            "sleepMinutes" to sleepMinutesToday,
            "sleepDetail" to sleepDetailToday,
            "manufacturer" to manufacturer,
            "modelNumber" to modelNumber,
            "services" to servicesSummary,
            "protocolNote" to protocolNote,
            "lastSyncMs" to lastSyncMs,
        )
    }
}
