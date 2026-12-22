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
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.SimpleDateFormat
import java.util.ArrayDeque
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Direct Android BLE Fitness Band / Heart Rate Monitor connector.
 *
 * Supports:
 * - Standard BLE Heart Rate Service (0x180D / 0x2A37) live BPM notifications
 * - Standard BLE Battery Service (0x180F / 0x2A19)
 * - Standard BLE Device Information Service (0x180A)
 * - Huami / Mi Band realtime steps characteristic (0xFEE0 / 00000007-0000-3512-2118-0009af100700)
 * - Xiaomi Mi Wear / Band 8+ service detection (0xFE95 / 0xFEE0 / 0xFEE1) with diagnostic reporting
 */
class EnoBleFitnessManager private constructor(private val appContext: Context) {

    companion object {
        private const val TAG = "ENO_BLE"
        private const val PREFS = "eno_ble_fitness"

        private val UUID_CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
        private val UUID_HR_SERVICE = UUID.fromString("0000180d-0000-1000-8000-00805f9b34fb")
        private val UUID_HR_MEASUREMENT = UUID.fromString("00002a37-0000-1000-8000-00805f9b34fb")
        private val UUID_BATTERY_SERVICE = UUID.fromString("0000180f-0000-1000-8000-00805f9b34fb")
        private val UUID_BATTERY_LEVEL = UUID.fromString("00002a19-0000-1000-8000-00805f9b34fb")
        private val UUID_DEVICE_INFO_SERVICE = UUID.fromString("0000180a-0000-1000-8000-00805f9b34fb")
        private val UUID_MANUFACTURER = UUID.fromString("00002a29-0000-1000-8000-00805f9b34fb")
        private val UUID_MODEL_NUMBER = UUID.fromString("00002a24-0000-1000-8000-00805f9b34fb")

        // Huami / Mi Band legacy & Zepp services
        private val UUID_MI_BAND_SERVICE_1 = UUID.fromString("0000fee0-0000-1000-8000-00805f9b34fb")
        private val UUID_MI_BAND_SERVICE_2 = UUID.fromString("0000fee1-0000-1000-8000-00805f9b34fb")
        private val UUID_XIAOMI_MI_WEAR = UUID.fromString("0000fe95-0000-1000-8000-00805f9b34fb")
        private val UUID_MI_REALTIME_STEPS = UUID.fromString("00000007-0000-3512-2118-0009af100700")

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

    @Volatile private var heartRateBpm: Int? = null
    @Volatile private var heartRateAt: String? = null
    @Volatile private var heartRateTsMs: Long = 0L
    @Volatile private var heartRateMin: Int? = null
    @Volatile private var heartRateMax: Int? = null
    @Volatile private var heartRateAvg: Int? = null
    private val hrSamplesToday = java.util.concurrent.CopyOnWriteArrayList<Int>()
    @Volatile private var batteryPct: Int? = null
    @Volatile private var steps: Int? = null
    @Volatile private var distanceMeters: Int? = null
    @Volatile private var calories: Int? = null
    @Volatile private var manufacturer: String? = null
    @Volatile private var modelNumber: String? = null
    @Volatile private var protocolNote: String = ""
    @Volatile private var servicesSummary: List<String> = emptyList()
    @Volatile private var lastSyncMs: Long = 0L

    private val discoveredDevices = ConcurrentHashMap<String, Map<String, Any?>>()
    private var activeScanCallback: ScanCallback? = null
    private var scanStopRunnable: Runnable? = null

    private sealed class GattOp {
        data class Read(val ch: BluetoothGattCharacteristic) : GattOp()
        data class EnableNotify(val ch: BluetoothGattCharacteristic) : GattOp()
    }

    private val opQueue = ArrayDeque<GattOp>()
    @Volatile private var opInFlight = false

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

        // 0. First, include currently connected BLE GATT devices (e.g. Xiaomi band held by Mi Fitness,
        //    which won't advertise while connected!).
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

        // 1. Include already-bonded BLE/dual wearable devices (skip pure audio headsets/earbuds).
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

        // 2. Also run an active BLE scan for nearby advertising bands/HR monitors.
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
                        ?: return // skip unnamed BLE beacons
                    val svcUuids = result.scanRecord?.serviceUuids?.map { it.uuid } ?: emptyList()
                    val hasFitnessUuid = svcUuids.any {
                        it == UUID_HR_SERVICE || it == UUID_MI_BAND_SERVICE_1 || it == UUID_XIAOMI_MI_WEAR
                    }
                    val existing = discoveredDevices[addr]
                    val bonded = (existing?.get("bonded") as? Boolean) == true
                    discoveredDevices[addr] = mapOf(
                        "address" to addr,
                        "name" to name,
                        "rssi" to result.rssi,
                        "bonded" to bonded,
                        "likelyWearable" to (hasFitnessUuid || looksLikeWearable(name)),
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
            "xiaomi", "mi band", "smart band", "redmi", "watch", "band", "tian",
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

    fun saveAuthKey(key: String) {
        authKeyHex = key.trim()
        prefs.edit().putString("auth_key", authKeyHex).apply()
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
            batteryPct = null
            steps = null
            distanceMeters = null
            calories = null
            manufacturer = null
            modelNumber = null
            servicesSummary = emptyList()
            protocolNote = ""
            lastSyncMs = 0L
            prefs.edit().clear().apply()
        }
    }

    @SuppressLint("MissingPermission")
    fun refreshNow(): Boolean {
        val g = gatt ?: return false
        if (state != "connected") return false
        enqueueStandardReads(g)
        return true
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
                if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                    state = if (status == BluetoothGatt.GATT_SUCCESS) "disconnected" else "error"
                    protocolNote = when (status) {
                        BluetoothGatt.GATT_SUCCESS -> "Disconnected from $deviceName."
                        133 -> "BLE GATT busy (error 133). Another app (such as Mi Fitness) may hold the exclusive band connection."
                        8 -> "Band connection timed out (out of range or held by Mi Fitness)."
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
            var hasBat = false
            var hasXiaomi = false
            var hasMiSteps = false

            for (svc in g.services) {
                when (svc.uuid) {
                    UUID_HR_SERVICE -> {
                        hasHr = true
                        names.add("Heart Rate (0x180D)")
                    }
                    UUID_BATTERY_SERVICE -> {
                        hasBat = true
                        names.add("Battery (0x180F)")
                    }
                    UUID_DEVICE_INFO_SERVICE -> names.add("Device Info (0x180A)")
                    UUID_XIAOMI_MI_WEAR -> {
                        hasXiaomi = true
                        names.add("Xiaomi Mi Wear (0xFE95)")
                    }
                    UUID_MI_BAND_SERVICE_1 -> {
                        hasXiaomi = true
                        names.add("Mi Band (0xFEE0)")
                        if (svc.getCharacteristic(UUID_MI_REALTIME_STEPS) != null) {
                            hasMiSteps = true
                        }
                    }
                    UUID_MI_BAND_SERVICE_2 -> {
                        hasXiaomi = true
                        names.add("Mi Auth (0xFEE1)")
                    }
                    else -> {
                        val shortHex = svc.uuid.toString().substring(4, 8).uppercase(Locale.ROOT)
                        if (shortHex != "1800" && shortHex != "1801") {
                            names.add("0x$shortHex")
                        }
                    }
                }
            }
            servicesSummary = names
            lastSyncMs = System.currentTimeMillis()
            Log.d(TAG, "Discovered BLE services on $deviceName: ${names.joinToString(", ")}")

            protocolNote = when {
                hasHr && hasMiSteps -> "Live Heart Rate & Steps GATT active. (Sleep history requires Xiaomi Cloud or Health Connect.)"
                hasHr -> "Standard BLE Heart Rate stream active (0x180D). Sleep history is not sent over BLE—use Xiaomi Cloud or Health Connect."
                hasMiSteps -> "Mi Band steps service detected (0xFEE0); reading realtime counters."
                hasXiaomi ->
                    "Connected to Xiaomi encrypted band (${names.joinToString(", ")}). Note: BLE does not expose sleep history, and live HR over BLE requires turning on 'Heart rate broadcast / Share HR' on your band (or using Xiaomi Cloud for full HR & sleep history)."
                hasBat -> "Connected (Battery & Device Info available; band is not broadcasting open BLE Heart Rate 0x180D)."
                else -> "Connected (${g.services.size} GATT services: ${names.joinToString(", ")}). No open Heart Rate (0x180D) service exposed—enable HR Broadcast on the band or use Xiaomi Cloud."
            }

            enqueueStandardReads(g)
        }

        @Deprecated("Deprecated in API 33")
        override fun onCharacteristicRead(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int
        ) {
            if (status == BluetoothGatt.GATT_SUCCESS) {
                @Suppress("DEPRECATION")
                handleCharacteristicValue(characteristic.uuid, characteristic.value ?: ByteArray(0))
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
                handleCharacteristicValue(characteristic.uuid, value)
            }
            nextOp(g)
        }

        @Deprecated("Deprecated in API 33")
        override fun onCharacteristicChanged(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic
        ) {
            @Suppress("DEPRECATION")
            handleCharacteristicValue(characteristic.uuid, characteristic.value ?: ByteArray(0))
        }

        override fun onCharacteristicChanged(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray
        ) {
            handleCharacteristicValue(characteristic.uuid, value)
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
            g.getService(UUID_HR_SERVICE)?.getCharacteristic(UUID_HR_MEASUREMENT)?.let {
                opQueue.add(GattOp.EnableNotify(it))
            }
            g.getService(UUID_BATTERY_SERVICE)?.getCharacteristic(UUID_BATTERY_LEVEL)?.let {
                opQueue.add(GattOp.Read(it))
            }
            g.getService(UUID_DEVICE_INFO_SERVICE)?.let { info ->
                info.getCharacteristic(UUID_MANUFACTURER)?.let { opQueue.add(GattOp.Read(it)) }
                info.getCharacteristic(UUID_MODEL_NUMBER)?.let { opQueue.add(GattOp.Read(it)) }
            }
            g.getService(UUID_MI_BAND_SERVICE_1)?.getCharacteristic(UUID_MI_REALTIME_STEPS)?.let {
                opQueue.add(GattOp.Read(it))
                opQueue.add(GattOp.EnableNotify(it))
            }
        }
        if (!opInFlight) {
            nextOp(g)
        }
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

    private fun handleCharacteristicValue(uuid: UUID, bytes: ByteArray) {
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
            UUID_MANUFACTURER -> {
                manufacturer = bytes.toString(Charsets.UTF_8).trim().takeIf { it.isNotBlank() }
            }
            UUID_MODEL_NUMBER -> {
                modelNumber = bytes.toString(Charsets.UTF_8).trim().takeIf { it.isNotBlank() }
            }
            UUID_MI_REALTIME_STEPS -> {
                // Huami / Mi Band realtime steps packet: byte 0 = header, bytes 1..4 = uint32 LE steps,
                // bytes 5..8 = uint32 LE meters, bytes 9..12 = uint32 LE kcal.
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
                }
            }
        }
    }

    fun getSnapshot(): Map<String, Any?> {
        val freshHr = heartRateBpm != null && (System.currentTimeMillis() - heartRateTsMs) < 10 * 60_000L
        return mapOf(
            "hasPermission" to hasPermissions(),
            "bluetoothEnabled" to isBluetoothEnabled(),
            "state" to state,
            "connected" to (state == "connected"),
            "deviceName" to deviceName,
            "deviceAddress" to deviceAddress,
            "hasAuthKey" to authKeyHex.isNotBlank(),
            "heartRateBpm" to if (freshHr) heartRateBpm else null,
            "heartRateAt" to if (freshHr) heartRateAt else null,
            "heartRateMin" to heartRateMin,
            "heartRateMax" to heartRateMax,
            "heartRateAvg" to heartRateAvg,
            "batteryPct" to batteryPct,
            "steps" to steps,
            "distanceKm" to distanceMeters?.let { (it / 100.0).toInt() / 10.0 },
            "calories" to calories,
            "manufacturer" to manufacturer,
            "modelNumber" to modelNumber,
            "services" to servicesSummary,
            "protocolNote" to protocolNote,
            "lastSyncMs" to lastSyncMs,
        )
    }
}
