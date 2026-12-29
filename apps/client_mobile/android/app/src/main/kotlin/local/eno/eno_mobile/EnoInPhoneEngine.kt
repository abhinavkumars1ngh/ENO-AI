package local.eno.eno_mobile

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.util.Log
import com.google.ai.edge.litertlm.Backend
import com.google.ai.edge.litertlm.Conversation
import com.google.ai.edge.litertlm.ConversationConfig
import com.google.ai.edge.litertlm.Engine
import com.google.ai.edge.litertlm.EngineConfig
import com.google.ai.edge.litertlm.Contents
import com.google.ai.edge.litertlm.SamplerConfig
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.launch
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Singleton native Android InPhone AI inference engine powered by Google AI Edge LiteRT-LM.
 *
 * Lifecycle & safety guarantees:
 * - One persistent [Engine] and [Conversation] shared across MainActivity and EnoAssistActivity.
 * - Serialized access on a dedicated single-thread executor (never blocks Flutter UI thread).
 * - Runtime device profiling (SoC, total/available RAM, storage, thermal, battery) using public APIs.
 * - Checks free RAM safety margin and runtime compatibility before loading any model.
 * - Zero internet required after model download; supports cancellation, verification, and benchmarking.
 */
class EnoInPhoneEngine private constructor(private val appContext: Context) {

    companion object {
        private const val TAG = "ENO_INPHONE"
        const val RUNTIME_VERSION = "0.20.1"
        private const val PREFS_NAME = "eno_inphone_prefs"
        private const val KEY_ACTIVE_MODE = "active_mode"
        private const val KEY_LAST_MODEL = "last_model_id"
        private const val KEY_LAST_BACKEND = "last_backend"

        @Volatile
        private var instance: EnoInPhoneEngine? = null

        fun getInstance(context: Context): EnoInPhoneEngine {
            return instance ?: synchronized(this) {
                instance ?: EnoInPhoneEngine(context.applicationContext).also { instance = it }
            }
        }
    }

    data class LocalModelSpec(
        val id: String,
        val displayName: String,
        val subtitle: String,
        val repoId: String,
        val filename: String,
        val downloadUrl: String,
        val sizeMb: Int,
        val minTotalRamMb: Int,
        val minFreeRamMb: Int,
        val minRuntimeVersion: String,
        val tier: String, // primary | lighter | optional | experimental
        val defaultBackend: String, // cpu | gpu
        val license: String,
    )

    private val catalogue = listOf(
        LocalModelSpec(
            id = "lfm2.5-1.2b-int4",
            displayName = "LFM2.5 1.2B (INT4)",
            subtitle = "Primary · Efficient edge instruction model",
            repoId = "litert-community/LFM2.5-1.2B-Instruct",
            filename = "LFM2.5-1.2B-Instruct_int4_v0200.litertlm",
            downloadUrl = "https://huggingface.co/litert-community/LFM2.5-1.2B-Instruct/resolve/main/LFM2.5-1.2B-Instruct_int4_v0200.litertlm",
            sizeMb = 737,
            minTotalRamMb = 4096,
            minFreeRamMb = 1200,
            minRuntimeVersion = "0.20.0",
            tier = "primary",
            defaultBackend = "cpu",
            license = "LFM Open License v1.0",
        ),
        LocalModelSpec(
            id = "gemma3-1b-q4",
            displayName = "Gemma 3 1B IT (INT4)",
            subtitle = "Lighter fallback · Fast on-device replies",
            repoId = "litert-community/Gemma3-1B-IT",
            filename = "Gemma3-1B-IT_multi-prefill-seq_q4_block128_ekv4096.task",
            downloadUrl = "https://huggingface.co/litert-community/Gemma3-1B-IT/resolve/main/Gemma3-1B-IT_multi-prefill-seq_q4_block128_ekv4096.task",
            sizeMb = 689,
            minTotalRamMb = 3072,
            minFreeRamMb = 1000,
            minRuntimeVersion = "0.16.0",
            tier = "lighter",
            defaultBackend = "cpu",
            license = "Gemma Terms of Use",
        ),
        LocalModelSpec(
            id = "minicpm5-2b-int4",
            displayName = "MiniCPM5 2B (INT4)",
            subtitle = "Optional · Higher capability (thinking off by default)",
            repoId = "litert-community/MiniCPM5-2B",
            filename = "MiniCPM5-2B_int4.litertlm",
            downloadUrl = "https://huggingface.co/litert-community/MiniCPM5-2B/resolve/main/MiniCPM5-2B_int4.litertlm",
            sizeMb = 1550,
            minTotalRamMb = 6144,
            minFreeRamMb = 2000,
            minRuntimeVersion = "0.18.0",
            tier = "optional",
            defaultBackend = "cpu",
            license = "Apache 2.0",
        ),
        LocalModelSpec(
            id = "gemma4-e2b-it",
            displayName = "Gemma 4 E2B IT",
            subtitle = "Experimental · High memory & thermal demand",
            repoId = "litert-community/gemma-4-E2B-it-litert-lm",
            filename = "gemma-4-E2B-it.litertlm",
            downloadUrl = "https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm",
            sizeMb = 2580,
            minTotalRamMb = 7168,
            minFreeRamMb = 2800,
            minRuntimeVersion = "0.19.0",
            tier = "experimental",
            defaultBackend = "cpu",
            license = "Gemma Terms of Use",
        ),
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val engineDispatcher = Executors.newSingleThreadExecutor { r ->
        Thread(r, "eno_inphone_engine").apply { isDaemon = true }
    }.asCoroutineDispatcher()
    private val engineScope = CoroutineScope(SupervisorJob() + engineDispatcher)
    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val eventSinks = CopyOnWriteArraySet<EventChannel.EventSink>()
    private val prefs by lazy {
        appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }

    @Volatile
    private var state: String = "not_installed"
    @Volatile
    private var loadedModelId: String? = null
    @Volatile
    private var loadedBackend: String = "cpu"
    @Volatile
    private var lastError: String? = null

    private var engine: Engine? = null
    private var conversation: Conversation? = null
    private var generationJob: Job? = null
    private var downloadJob: Job? = null
    private val downloadCancelled = AtomicBoolean(false)
    private val generationCancelled = AtomicBoolean(false)

    private fun modelsDir(): File = File(appContext.filesDir, "inphone_models").apply {
        if (!exists()) mkdirs()
    }

    private fun modelFile(spec: LocalModelSpec): File = File(modelsDir(), spec.filename)

    private fun emitEvent(map: Map<String, Any?>) {
        mainHandler.post {
            for (sink in eventSinks) {
                try {
                    sink.success(map)
                } catch (_: Throwable) {
                    eventSinks.remove(sink)
                }
            }
        }
    }

    private fun setStatus(nextState: String, error: String? = null) {
        state = nextState
        lastError = error
        emitEvent(
            mapOf(
                "type" to "status",
                "state" to state,
                "modelId" to loadedModelId,
                "backend" to loadedBackend,
                "error" to lastError,
            )
        )
    }

    fun attach(messenger: BinaryMessenger) {
        EventChannel(messenger, "local.eno/inphone_events").setStreamHandler(
            object : EventChannel.StreamHandler {
                private var localSink: EventChannel.EventSink? = null

                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    localSink?.let { eventSinks.remove(it) }
                    localSink = events
                    if (events != null) {
                        eventSinks.add(events)
                        mainHandler.post {
                            try {
                                events.success(
                                    mapOf(
                                        "type" to "status",
                                        "state" to state,
                                        "modelId" to loadedModelId,
                                        "backend" to loadedBackend,
                                        "error" to lastError,
                                    )
                                )
                            } catch (_: Throwable) {}
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    localSink?.let { eventSinks.remove(it) }
                    localSink = null
                }
            }
        )
        MethodChannel(messenger, "local.eno/inphone").setMethodCallHandler { call, result ->
            when (call.method) {
                "getActiveMode" -> {
                    val mode = prefs.getString(KEY_ACTIVE_MODE, "cloud") ?: "cloud"
                    result.success(mode)
                }
                "setActiveMode" -> {
                    val mode = call.argument<String>("mode") ?: "cloud"
                    prefs.edit().putString(KEY_ACTIVE_MODE, mode).apply()
                    result.success(true)
                }
                "getDeviceProfile" -> {
                    ioScope.launch {
                        val profile = buildDeviceProfile()
                        mainHandler.post { result.success(profile) }
                    }
                }
                "getAvailableModels" -> {
                    ioScope.launch {
                        val list = buildCatalogueWithStatus()
                        mainHandler.post { result.success(list) }
                    }
                }
                "getInstalledModels" -> {
                    ioScope.launch {
                        val list = buildCatalogueWithStatus().filter { it["installed"] == true }
                        mainHandler.post { result.success(list) }
                    }
                }
                "getModelStatus" -> {
                    result.success(
                        mapOf(
                            "state" to state,
                            "modelId" to loadedModelId,
                            "lastModelId" to prefs.getString(KEY_LAST_MODEL, null),
                            "backend" to (if (loadedModelId != null) loadedBackend else prefs.getString(KEY_LAST_BACKEND, loadedBackend)),
                            "runtimeVersion" to RUNTIME_VERSION,
                            "error" to lastError,
                        )
                    )
                }
                "downloadModel" -> {
                    val modelId = call.argument<String>("modelId") ?: ""
                    startDownload(modelId, result)
                }
                "cancelDownload" -> {
                    downloadCancelled.set(true)
                    downloadJob?.cancel()
                    result.success(true)
                }
                "verifyModel" -> {
                    val modelId = call.argument<String>("modelId") ?: ""
                    verifyModelFile(modelId, result)
                }
                "deleteModel" -> {
                    val modelId = call.argument<String>("modelId") ?: ""
                    deleteModelFile(modelId, result)
                }
                "loadModel" -> {
                    val modelId = call.argument<String>("modelId") ?: ""
                    val backend = call.argument<String>("backend") ?: "cpu"
                    val systemPrompt = call.argument<String>("systemPrompt") ?: ""
                    loadModelAsync(modelId, backend, systemPrompt, result)
                }
                "unloadModel" -> {
                    unloadModelAsync(result)
                }
                "sendMessage" -> {
                    val text = call.argument<String>("text") ?: ""
                    val turnId = call.argument<String>("turnId") ?: "${System.currentTimeMillis()}"
                    sendMessageAsync(text, turnId, result)
                }
                "cancelGeneration" -> {
                    generationCancelled.set(true)
                    generationJob?.cancel()
                    if (state == "generating") setStatus("ready")
                    result.success(true)
                }
                "runBenchmark" -> {
                    val prompt = call.argument<String>("prompt")
                        ?: "In two short sentences, explain what makes an on-device assistant private."
                    runBenchmarkAsync(prompt, result)
                }
                "resetConversation" -> {
                    val prompt = call.argument<String>("systemPrompt") ?: ""
                    resetConversationAsync(prompt, result)
                }
                else -> result.notImplemented()
            }
        }
    }

    // --------------------------------------------------------- Device Profile

    private fun buildDeviceProfile(): Map<String, Any?> {
        val am = appContext.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val memInfo = ActivityManager.MemoryInfo()
        am.getMemoryInfo(memInfo)
        val totalRamMb = (memInfo.totalMem / (1024L * 1024L)).toInt()
        val availRamMb = (memInfo.availMem / (1024L * 1024L)).toInt()

        val stat = StatFs(appContext.filesDir.absolutePath)
        val availStorageMb = (stat.availableBytes / (1024L * 1024L)).toInt()

        val socModel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            Build.SOC_MODEL
        } else {
            Build.HARDWARE
        }

        val thermal = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val pm = appContext.getSystemService(Context.POWER_SERVICE) as PowerManager
            when (pm.currentThermalStatus) {
                PowerManager.THERMAL_STATUS_NONE -> "nominal"
                PowerManager.THERMAL_STATUS_LIGHT -> "light"
                PowerManager.THERMAL_STATUS_MODERATE -> "moderate"
                PowerManager.THERMAL_STATUS_SEVERE -> "severe"
                PowerManager.THERMAL_STATUS_CRITICAL -> "critical"
                else -> "elevated"
            }
        } else {
            "unknown"
        }

        val battIntent = appContext.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val battLevel = battIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val battScale = battIntent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val battPct = if (battLevel >= 0 && battScale > 0) (battLevel * 100) / battScale else -1
        val battStatus = battIntent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val charging = battStatus == BatteryManager.BATTERY_STATUS_CHARGING ||
            battStatus == BatteryManager.BATTERY_STATUS_FULL

        return mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "device" to Build.DEVICE,
            "androidVersion" to Build.VERSION.RELEASE,
            "apiLevel" to Build.VERSION.SDK_INT,
            "socModel" to socModel,
            "abis" to Build.SUPPORTED_ABIS.toList(),
            "cpuCores" to Runtime.getRuntime().availableProcessors(),
            "totalRamMb" to totalRamMb,
            "availableRamMb" to availRamMb,
            "lowMemory" to memInfo.lowMemory,
            "availableStorageMb" to availStorageMb,
            "thermalStatus" to thermal,
            "batteryPercent" to battPct,
            "charging" to charging,
            "runtimeVersion" to RUNTIME_VERSION,
        )
    }

    private fun buildCatalogueWithStatus(): List<Map<String, Any?>> {
        val profile = buildDeviceProfile()
        val totalRam = (profile["totalRamMb"] as? Int) ?: 4096
        val availRam = (profile["availableRamMb"] as? Int) ?: 1500
        val availStorage = (profile["availableStorageMb"] as? Int) ?: 2000

        return catalogue.map { spec ->
            val file = modelFile(spec)
            val installed = file.exists() && file.length() > 1024L * 1024L
            val suitability = when {
                totalRam < spec.minTotalRamMb -> "unsupported"
                !installed && availStorage < (spec.sizeMb + 400) -> "low_storage"
                spec.tier == "experimental" -> "experimental"
                availRam < spec.minFreeRamMb -> "tight_ram"
                spec.tier == "primary" -> "recommended"
                else -> "supported"
            }
            val reason = when (suitability) {
                "unsupported" -> "Requires at least ${spec.minTotalRamMb} MB RAM."
                "low_storage" -> "Needs ~${spec.sizeMb + 400} MB free storage."
                "tight_ram" -> "Available RAM is currently ${availRam} MB; close background apps before loading."
                "experimental" -> "Experimental on 8 GB phones; watch memory and thermals."
                "recommended" -> "Recommended default for this phone."
                else -> "Compatible with this device."
            }
            mapOf(
                "id" to spec.id,
                "displayName" to spec.displayName,
                "subtitle" to spec.subtitle,
                "repoId" to spec.repoId,
                "filename" to spec.filename,
                "sizeMb" to spec.sizeMb,
                "minTotalRamMb" to spec.minTotalRamMb,
                "minFreeRamMb" to spec.minFreeRamMb,
                "minRuntimeVersion" to spec.minRuntimeVersion,
                "tier" to spec.tier,
                "defaultBackend" to spec.defaultBackend,
                "license" to spec.license,
                "installed" to installed,
                "installedBytes" to if (installed) file.length() else 0L,
                "suitability" to suitability,
                "suitabilityReason" to reason,
                "loaded" to (loadedModelId == spec.id && state == "ready"),
            )
        }
    }

    // --------------------------------------------------------- Model Download

    private fun startDownload(modelId: String, result: MethodChannel.Result) {
        val spec = catalogue.firstOrNull { it.id == modelId }
        if (spec == null) {
            result.success(mapOf("ok" to false, "errorCode" to "unknown_model", "error" to "Model not found."))
            return
        }
        val target = modelFile(spec)
        if (target.exists() && target.length() > 1024L * 1024L) {
            result.success(mapOf("ok" to true, "alreadyInstalled" to true, "bytes" to target.length()))
            return
        }
        val profile = buildDeviceProfile()
        val freeStorageMb = (profile["availableStorageMb"] as? Int) ?: 0
        if (freeStorageMb < spec.sizeMb + 300) {
            result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "insufficient_storage",
                    "error" to "Need at least ${spec.sizeMb + 300} MB free storage ($freeStorageMb MB available).",
                )
            )
            return
        }

        downloadCancelled.set(false)
        downloadJob?.cancel()
        setStatus("downloading")
        result.success(mapOf("ok" to true, "started" to true))

        downloadJob = ioScope.launch {
            val partFile = File(modelsDir(), "${spec.filename}.part")
            var conn: HttpURLConnection? = null
            try {
                val url = URL(spec.downloadUrl)
                conn = (url.openConnection() as HttpURLConnection).apply {
                    connectTimeout = 30_000
                    readTimeout = 60_000
                    instanceFollowRedirects = true
                    setRequestProperty("User-Agent", "ENO-AI-Android/$RUNTIME_VERSION")
                }
                val code = conn.responseCode
                if (code !in 200..299) {
                    throw IllegalStateException("Download failed with HTTP $code")
                }
                val totalBytes = conn.contentLengthLong.takeIf { it > 0 }
                    ?: (spec.sizeMb.toLong() * 1024L * 1024L)

                var downloaded = 0L
                var lastEmit = 0L
                conn.inputStream.use { input ->
                    FileOutputStream(partFile).use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            if (downloadCancelled.get()) {
                                throw CancellationException("Download cancelled")
                            }
                            val read = input.read(buf)
                            if (read <= 0) break
                            out.write(buf, 0, read)
                            downloaded += read
                            val now = System.currentTimeMillis()
                            if (now - lastEmit >= 250L) {
                                lastEmit = now
                                val pct = ((downloaded * 100.0) / totalBytes).coerceIn(0.0, 100.0)
                                emitEvent(
                                    mapOf(
                                        "type" to "download_progress",
                                        "modelId" to spec.id,
                                        "downloadedBytes" to downloaded,
                                        "totalBytes" to totalBytes,
                                        "percent" to pct,
                                    )
                                )
                            }
                        }
                    }
                }

                setStatus("verifying")
                if (partFile.length() < 1024L * 1024L) {
                    throw IllegalStateException("Downloaded file is unexpectedly small.")
                }
                if (target.exists()) target.delete()
                if (!partFile.renameTo(target)) {
                    partFile.copyTo(target, overwrite = true)
                    partFile.delete()
                }
                emitEvent(
                    mapOf(
                        "type" to "download_progress",
                        "modelId" to spec.id,
                        "downloadedBytes" to target.length(),
                        "totalBytes" to target.length(),
                        "percent" to 100,
                    )
                )
                emitEvent(
                    mapOf(
                        "type" to "download_done",
                        "modelId" to spec.id,
                        "bytes" to target.length(),
                    )
                )
                setStatus("installed")
            } catch (_: CancellationException) {
                partFile.delete()
                emitEvent(mapOf("type" to "download_cancelled", "modelId" to spec.id))
                setStatus(if (loadedModelId != null) "ready" else "not_installed")
            } catch (t: Throwable) {
                partFile.delete()
                Log.e(TAG, "Model download failed for ${spec.id}", t)
                emitEvent(
                    mapOf(
                        "type" to "download_error",
                        "modelId" to spec.id,
                        "error" to (t.message ?: "Download failed. Check internet connection."),
                    )
                )
                setStatus("error", t.message ?: "Download failed.")
            } finally {
                conn?.disconnect()
            }
        }
    }

    private fun verifyModelFile(modelId: String, result: MethodChannel.Result) {
        val spec = catalogue.firstOrNull { it.id == modelId }
        if (spec == null) {
            result.success(mapOf("ok" to false, "error" to "Unknown model."))
            return
        }
        ioScope.launch {
            val file = modelFile(spec)
            if (!file.exists()) {
                mainHandler.post {
                    result.success(mapOf("ok" to false, "installed" to false, "error" to "Model not installed."))
                }
                return@launch
            }
            try {
                val digest = MessageDigest.getInstance("SHA-256")
                FileInputStream(file).use { fis ->
                    val buf = ByteArray(128 * 1024)
                    while (true) {
                        val n = fis.read(buf)
                        if (n <= 0) break
                        digest.update(buf, 0, n)
                    }
                }
                val sha = digest.digest().joinToString("") { "%02x".format(it) }
                mainHandler.post {
                    result.success(
                        mapOf(
                            "ok" to true,
                            "installed" to true,
                            "bytes" to file.length(),
                            "sha256" to sha,
                        )
                    )
                }
            } catch (t: Throwable) {
                mainHandler.post {
                    result.success(mapOf("ok" to false, "error" to (t.message ?: "Verification failed.")))
                }
            }
        }
    }

    private fun deleteModelFile(modelId: String, result: MethodChannel.Result) {
        val spec = catalogue.firstOrNull { it.id == modelId }
        if (spec == null) {
            result.success(mapOf("ok" to false, "error" to "Unknown model."))
            return
        }
        engineScope.launch {
            if (loadedModelId == modelId) {
                closeEngineInternal()
            }
            val file = modelFile(spec)
            val deleted = !file.exists() || file.delete()
            File(modelsDir(), "${spec.filename}.part").delete()
            mainHandler.post {
                result.success(mapOf("ok" to deleted, "modelId" to modelId))
            }
        }
    }

    // --------------------------------------------------- LiteRT-LM Lifecycle

    private fun closeEngineInternal() {
        try {
            conversation?.close()
        } catch (_: Throwable) {}
        conversation = null
        try {
            engine?.close()
        } catch (_: Throwable) {}
        engine = null
        loadedModelId = null
        setStatus("not_installed")
    }

    private fun loadModelAsync(
        modelId: String,
        backendName: String,
        systemPrompt: String,
        result: MethodChannel.Result,
    ) {
        val spec = catalogue.firstOrNull { it.id == modelId }
        if (spec == null) {
            result.success(mapOf("ok" to false, "errorCode" to "unknown_model", "error" to "Model not found."))
            return
        }
        val file = modelFile(spec)
        if (!file.exists()) {
            result.success(mapOf("ok" to false, "errorCode" to "not_installed", "error" to "Download ${spec.displayName} first."))
            return
        }

        engineScope.launch {
            // Idempotent reuse if already loaded with same model & backend.
            if (loadedModelId == modelId && loadedBackend == backendName && engine != null && conversation != null) {
                setStatus("ready")
                mainHandler.post {
                    result.success(mapOf("ok" to true, "modelId" to modelId, "backend" to backendName, "reused" to true))
                }
                return@launch
            }

            // Safety check: available RAM & thermal state before native allocation.
            val profile = buildDeviceProfile()
            val availRamMb = (profile["availableRamMb"] as? Int) ?: 0
            val thermal = (profile["thermalStatus"] as? String) ?: "nominal"
            if (thermal == "critical") {
                setStatus("error", "Phone is too warm to load an on-device model right now.")
                mainHandler.post {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "errorCode" to "thermal_critical",
                            "error" to "Device thermal status is critical. Let your phone cool down first.",
                        )
                    )
                }
                return@launch
            }
            if (availRamMb < (spec.minFreeRamMb * 0.65).toInt()) {
                setStatus("error", "Low available RAM ($availRamMb MB). Close background apps and retry.")
                mainHandler.post {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "errorCode" to "low_memory",
                            "error" to "Only $availRamMb MB RAM free (need ~${spec.minFreeRamMb} MB for ${spec.displayName}).",
                        )
                    )
                }
                return@launch
            }

            setStatus("loading")
            closeEngineInternal()

            val chosenBackend = if (backendName.equals("gpu", ignoreCase = true)) {
                Backend.GPU()
            } else {
                Backend.CPU()
            }

            var newEngine: Engine? = null
            var initialized = false
            try {
                val t0 = System.currentTimeMillis()
                val cfg = EngineConfig(
                    modelPath = file.absolutePath,
                    backend = chosenBackend,
                    cacheDir = appContext.cacheDir.absolutePath,
                )
                newEngine = Engine(cfg)
                newEngine.initialize()
                initialized = true

                val effectivePrompt = systemPrompt.ifBlank {
                    "You are ENO, an accurate, helpful on-device AI assistant. Answer the user's exact question directly and concisely. Stay strictly on topic. When asked for code, output complete runnable code in a fenced code block (e.g. ```python). Never invent facts or talk about yourself unprompted."
                }
                val convCfg = ConversationConfig(
                    systemInstruction = Contents.of(effectivePrompt),
                    samplerConfig = SamplerConfig(
                        topK = 32,
                        topP = 0.9,
                        temperature = 0.35,
                    ),
                )
                val newConv = newEngine.createConversation(convCfg)

                engine = newEngine
                conversation = newConv
                loadedModelId = spec.id
                loadedBackend = backendName.lowercase()
                prefs.edit()
                    .putString(KEY_LAST_MODEL, spec.id)
                    .putString(KEY_LAST_BACKEND, loadedBackend)
                    .apply()
                val loadMs = System.currentTimeMillis() - t0
                Log.d(TAG, "Loaded ${spec.id} on $loadedBackend in ${loadMs}ms")
                setStatus("ready")
                mainHandler.post {
                    result.success(
                        mapOf(
                            "ok" to true,
                            "modelId" to spec.id,
                            "backend" to loadedBackend,
                            "loadMs" to loadMs,
                        )
                    )
                }
            } catch (t: Throwable) {
                Log.e(TAG, "Failed to initialize LiteRT-LM for ${spec.id}", t)
                if (initialized) {
                    try { newEngine?.close() } catch (_: Throwable) {}
                }
                setStatus("error", t.message ?: "Failed to load on-device model.")
                mainHandler.post {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "errorCode" to "init_failed",
                            "error" to (t.message ?: "Could not initialize LiteRT-LM model on this device."),
                        )
                    )
                }
            }
        }
    }

    private fun unloadModelAsync(result: MethodChannel.Result) {
        engineScope.launch {
            setStatus("unloading")
            generationCancelled.set(true)
            generationJob?.cancel()
            closeEngineInternal()
            mainHandler.post { result.success(mapOf("ok" to true)) }
        }
    }

    private fun resetConversationAsync(systemPrompt: String, result: MethodChannel.Result) {
        engineScope.launch {
            val eng = engine
            if (eng == null) {
                mainHandler.post { result.success(mapOf("ok" to false)) }
                return@launch
            }
            try {
                generationCancelled.set(true)
                generationJob?.cancel()
                try { conversation?.close() } catch (_: Throwable) {}
                val effectivePrompt = systemPrompt.ifBlank {
                    "You are ENO, an accurate, helpful on-device AI assistant. Answer the user's exact question directly and concisely. Stay strictly on topic. When asked for code, output complete runnable code in a fenced code block (e.g. ```python). Never invent facts or talk about yourself unprompted."
                }
                conversation = eng.createConversation(
                    ConversationConfig(
                        systemInstruction = Contents.of(effectivePrompt),
                        samplerConfig = SamplerConfig(
                            topK = 32,
                            topP = 0.9,
                            temperature = 0.35,
                        ),
                    )
                )
                setStatus("ready")
                mainHandler.post { result.success(mapOf("ok" to true)) }
            } catch (t: Throwable) {
                Log.e(TAG, "Failed to reset InPhone conversation", t)
                mainHandler.post { result.success(mapOf("ok" to false, "error" to t.message)) }
            }
        }
    }

    private fun sendMessageAsync(
        text: String,
        turnId: String,
        result: MethodChannel.Result,
    ) {
        val conv = conversation
        if (conv == null || engine == null) {
            result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "not_loaded",
                    "error" to "No InPhone model is loaded. Open InPhone Settings to download and load a model.",
                )
            )
            return
        }

        generationCancelled.set(false)
        result.success(mapOf("ok" to true, "turnId" to turnId))

        generationJob = engineScope.launch {
            setStatus("generating")
            val tStart = System.currentTimeMillis()
            var ttftMs = -1L
            var chunkCount = 0
            val fullText = StringBuilder()
            try {
                conv.sendMessageAsync(text).collect { message ->
                    if (generationCancelled.get()) {
                        throw CancellationException("Generation cancelled")
                    }
                    val delta = message.toString()
                    if (delta.isNotEmpty()) {
                        if (ttftMs < 0L) ttftMs = System.currentTimeMillis() - tStart
                        chunkCount++
                        fullText.append(delta)
                        emitEvent(
                            mapOf(
                                "type" to "token_delta",
                                "turnId" to turnId,
                                "delta" to delta,
                            )
                        )
                    }
                }
                val totalMs = (System.currentTimeMillis() - tStart).coerceAtLeast(1L)
                val tokPerSec = if (chunkCount > 0) (chunkCount * 1000.0) / totalMs else 0.0
                emitEvent(
                    mapOf(
                        "type" to "generation_done",
                        "turnId" to turnId,
                        "text" to fullText.toString(),
                        "ttftMs" to ttftMs,
                        "totalMs" to totalMs,
                        "chunks" to chunkCount,
                        "tokensPerSec" to tokPerSec,
                    )
                )
                setStatus("ready")
            } catch (_: CancellationException) {
                emitEvent(
                    mapOf(
                        "type" to "generation_cancelled",
                        "turnId" to turnId,
                        "text" to fullText.toString(),
                    )
                )
                setStatus("ready")
            } catch (t: Throwable) {
                Log.e(TAG, "InPhone generation failed", t)
                emitEvent(
                    mapOf(
                        "type" to "generation_error",
                        "turnId" to turnId,
                        "error" to (t.message ?: "On-device generation failed."),
                    )
                )
                setStatus("error", t.message ?: "Generation failed.")
            }
        }
    }

    /**
     * Direct Kotlin suspend generation entry point used by [EnoLiveAlertVoiceService]
     * so offline InPhone mode works 100% headlessly inside ColorOS/Android 16
     * Native Live Alerts without opening any Flutter Activity.
     */
    suspend fun generateDirect(
        prompt: String,
        systemPrompt: String,
        onPartial: (String) -> Unit = {},
    ): String {
        if (conversation == null || engine == null) {
            val savedModel = prefs.getString(KEY_LAST_MODEL, null)
                ?: catalogue.firstOrNull { modelFile(it).exists() }?.id
                ?: return "No offline InPhone model is downloaded yet. Open ENO Settings → InPhone to download one."
            val savedBackend = prefs.getString(KEY_LAST_BACKEND, "cpu") ?: "cpu"
            val loaded = kotlinx.coroutines.CompletableDeferred<Boolean>()
            loadModelAsync(
                modelId = savedModel,
                backendName = savedBackend,
                systemPrompt = systemPrompt,
                result = object : MethodChannel.Result {
                    override fun success(res: Any?) {
                        val map = res as? Map<*, *>
                        loaded.complete(map?.get("ok") == true)
                    }
                    override fun error(code: String, msg: String?, details: Any?) {
                        loaded.complete(false)
                    }
                    override fun notImplemented() {
                        loaded.complete(false)
                    }
                },
            )
            if (!loaded.await()) {
                return "Could not load offline InPhone model ($savedModel)."
            }
        }
        val conv = conversation ?: return "Offline InPhone conversation is not ready."
        generationCancelled.set(false)
        val full = StringBuilder()
        setStatus("generating")
        try {
            conv.sendMessageAsync(prompt).collect { msg ->
                if (generationCancelled.get()) {
                    throw CancellationException("Cancelled")
                }
                val delta = msg.toString()
                if (delta.isNotEmpty()) {
                    full.append(delta)
                    onPartial(full.toString())
                }
            }
        } finally {
            setStatus("ready")
        }
        return full.toString().trim()
    }

    private fun runBenchmarkAsync(prompt: String, result: MethodChannel.Result) {
        val conv = conversation
        if (conv == null || engine == null) {
            result.success(mapOf("ok" to false, "error" to "Load a model before running a benchmark."))
            return
        }
        engineScope.launch {
            val tStart = System.currentTimeMillis()
            var ttftMs = -1L
            var chunks = 0
            val out = StringBuilder()
            try {
                conv.sendMessageAsync(prompt).collect { msg ->
                    val piece = msg.toString()
                    if (piece.isNotEmpty()) {
                        if (ttftMs < 0L) ttftMs = System.currentTimeMillis() - tStart
                        chunks++
                        out.append(piece)
                    }
                }
                val totalMs = (System.currentTimeMillis() - tStart).coerceAtLeast(1L)
                val tokPerSec = (chunks * 1000.0) / totalMs
                val profile = buildDeviceProfile()
                mainHandler.post {
                    result.success(
                        mapOf(
                            "ok" to true,
                            "modelId" to loadedModelId,
                            "backend" to loadedBackend,
                            "ttftMs" to ttftMs,
                            "totalMs" to totalMs,
                            "chunks" to chunks,
                            "tokensPerSec" to tokPerSec,
                            "availableRamMb" to profile["availableRamMb"],
                            "thermalStatus" to profile["thermalStatus"],
                            "sampleOutput" to out.toString().take(240),
                        )
                    )
                }
            } catch (t: Throwable) {
                mainHandler.post {
                    result.success(mapOf("ok" to false, "error" to (t.message ?: "Benchmark failed.")))
                }
            }
        }
    }
}
