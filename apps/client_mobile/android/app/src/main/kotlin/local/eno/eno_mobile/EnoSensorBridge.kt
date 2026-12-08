package local.eno.eno_mobile

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import android.view.Surface
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Native Android sensor fusion stream and mascot platform bridge.
 *
 * Streams local-only accelerometer, gyroscope, gravity, ambient light, and
 * proximity samples with monotonic timestamps and adaptive throttling.
 * Never transmits raw sensor streams off-device.
 */
class EnoSensorBridge(private val activity: Activity) :
    EventChannel.StreamHandler, SensorEventListener {

    private val sensorManager =
        activity.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private var eventSink: EventChannel.EventSink? = null
    private var intervalMs: Long = 40L
    private var lastEmitMs: Long = 0L

    private var ax = 0f
    private var ay = 9.81f
    private var az = 0f
    private var gx = 0f
    private var gy = 0f
    private var gz = 0f
    private var gravX: Float? = null
    private var gravY: Float? = null
    private var gravZ: Float? = null
    private var ambientLux: Float? = null
    private var nearProximity: Boolean? = null

    private var hasAccel = false
    private var hasGyro = false

    fun attach(messenger: BinaryMessenger) {
        EventChannel(messenger, "local.eno/mascot_sensors").setStreamHandler(this)
        MethodChannel(messenger, "local.eno/mascot_bridge")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasOverlayPermission" -> {
                        result.success(Settings.canDrawOverlays(activity))
                    }
                    "requestOverlayPermission" -> {
                        try {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:${activity.packageName}"),
                            )
                            activity.startActivity(intent)
                        } catch (_: Throwable) {}
                        result.success(null)
                    }
                    "startFloatingOverlay" -> {
                        if (!Settings.canDrawOverlays(activity)) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        try {
                            val intent = Intent(activity, EnoFloatingOverlayService::class.java)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                activity.startForegroundService(intent)
                            } else {
                                activity.startService(intent)
                            }
                            result.success(true)
                        } catch (_: Throwable) {
                            result.success(false)
                        }
                    }
                    "stopFloatingOverlay" -> {
                        try {
                            activity.stopService(
                                Intent(activity, EnoFloatingOverlayService::class.java),
                            )
                        } catch (_: Throwable) {}
                        result.success(true)
                    }
                    "syncMascotState" -> {
                        val pose = call.argument<String>("pose") ?: "neutral"
                        val bubble = call.argument<String>("bubble") ?: ""
                        if (bubble.isNotEmpty()) {
                            EnoWidgetState.markCompletedAction(activity)
                        }
                        EnoFloatingOverlayService.updateSharedPose(pose, bubble)
                        EnoWidgetUpdater.refreshAllWidgets(activity)
                        result.success(null)
                    }
                    "isReduceMotionEnabled" -> {
                        val scale = try {
                            Settings.Global.getFloat(
                                activity.contentResolver,
                                Settings.Global.ANIMATOR_DURATION_SCALE,
                                1.0f,
                            )
                        } catch (_: Throwable) {
                            1.0f
                        }
                        result.success(scale == 0.0f)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        val args = arguments as? Map<*, *>
        intervalMs = ((args?.get("intervalMs") as? Number)?.toLong() ?: 40L)
            .coerceIn(20L, 250L)
        registerSensors()
    }

    override fun onCancel(arguments: Any?) {
        unregisterSensors()
        eventSink = null
    }

    fun dispose() {
        unregisterSensors()
        eventSink = null
    }

    private fun registerSensors() {
        unregisterSensors()
        val delayUs = (intervalMs * 1000L).toInt()
        val accel = sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
        val gyro = sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
        val gravity = sensorManager.getDefaultSensor(Sensor.TYPE_GRAVITY)
        val light = sensorManager.getDefaultSensor(Sensor.TYPE_LIGHT)
        val prox = sensorManager.getDefaultSensor(Sensor.TYPE_PROXIMITY)

        hasAccel = accel != null
        hasGyro = gyro != null

        accel?.let { sensorManager.registerListener(this, it, delayUs) }
        gyro?.let { sensorManager.registerListener(this, it, delayUs) }
        gravity?.let { sensorManager.registerListener(this, it, delayUs) }
        light?.let { sensorManager.registerListener(this, it, SensorManager.SENSOR_DELAY_NORMAL) }
        prox?.let { sensorManager.registerListener(this, it, SensorManager.SENSOR_DELAY_NORMAL) }
    }

    private fun unregisterSensors() {
        try {
            sensorManager.unregisterListener(this)
        } catch (_: Throwable) {}
    }

    override fun onSensorChanged(event: SensorEvent) {
        when (event.sensor.type) {
            Sensor.TYPE_ACCELEROMETER -> {
                ax = event.values[0]
                ay = event.values[1]
                az = event.values[2]
            }
            Sensor.TYPE_GYROSCOPE -> {
                gx = event.values[0]
                gy = event.values[1]
                gz = event.values[2]
            }
            Sensor.TYPE_GRAVITY -> {
                gravX = event.values[0]
                gravY = event.values[1]
                gravZ = event.values[2]
            }
            Sensor.TYPE_LIGHT -> {
                ambientLux = event.values[0]
            }
            Sensor.TYPE_PROXIMITY -> {
                nearProximity = event.values[0] < (event.sensor.maximumRange.coerceAtMost(5f))
            }
            else -> return
        }

        val nowMs = SystemClock.elapsedRealtime()
        if (nowMs - lastEmitMs < intervalMs) return
        lastEmitMs = nowMs

        val payload = HashMap<String, Any?>()
        payload["timestampMs"] = nowMs
        payload["ax"] = ax.toDouble()
        payload["ay"] = ay.toDouble()
        payload["az"] = az.toDouble()
        payload["gx"] = gx.toDouble()
        payload["gy"] = gy.toDouble()
        payload["gz"] = gz.toDouble()
        gravX?.let { payload["gravX"] = it.toDouble() }
        gravY?.let { payload["gravY"] = it.toDouble() }
        gravZ?.let { payload["gravZ"] = it.toDouble() }
        ambientLux?.let { payload["ambientLux"] = it.toDouble() }
        nearProximity?.let { payload["nearProximity"] = it }
        payload["orientationDegrees"] = currentOrientationDegrees()
        payload["hasAccelerometer"] = hasAccel
        payload["hasGyroscope"] = hasGyro

        activity.runOnUiThread {
            eventSink?.success(payload)
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    @Suppress("DEPRECATION")
    private fun currentOrientationDegrees(): Int {
        val rot = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                activity.display?.rotation ?: Surface.ROTATION_0
            } else {
                (activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager)
                    .defaultDisplay.rotation
            }
        } catch (_: Throwable) {
            Surface.ROTATION_0
        }
        return when (rot) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
    }
}
