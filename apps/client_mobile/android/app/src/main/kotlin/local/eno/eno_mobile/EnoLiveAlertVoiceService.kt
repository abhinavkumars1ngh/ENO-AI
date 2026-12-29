package local.eno.eno_mobile

import android.Manifest
import android.app.NotificationManager
import android.app.RemoteInput
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Headless Native Live Alert Voice Assistant Service for Android 16 / ColorOS 16.
 *
 * Runs the entire ENO voice loop (Listening -> live waveform progress & partial
 * transcript -> Thinking -> Cloud / offline InPhone LLM + BLE Health context ->
 * Speaking with Lewis/Lucy British TTS) 100% WITHOUT launching any foreground
 * Activity — so ColorOS 16 NEVER hides or demotes the punch-hole Live Alert capsule!
 */
class EnoLiveAlertVoiceService : Service(), SensorEventListener {

    companion object {
        private const val TAG = "ENO_LIVE_VOICE"
        const val ACTION_PIN = "local.eno.eno_mobile.LIVE_ALERT_PIN"
        const val ACTION_START_LISTEN = "local.eno.eno_mobile.LIVE_ALERT_START_LISTEN"
        const val ACTION_SUBMIT_TEXT = "local.eno.eno_mobile.LIVE_ALERT_SUBMIT_TEXT"
        const val EXTRA_TYPED_TEXT = "eno_typed_text"
        const val ACTION_PET_BEAR = "local.eno.eno_mobile.LIVE_ALERT_PET_BEAR"
        const val ACTION_BEAR_REACTION = "local.eno.eno_mobile.LIVE_ALERT_BEAR_REACTION"
        const val EXTRA_REACTION_LINE = "eno_reaction_line"
        const val EXTRA_REACTION_POSE = "eno_reaction_pose"
        const val ACTION_STOP_TURN = "local.eno.eno_mobile.LIVE_ALERT_STOP_TURN"
        const val ACTION_SHUTDOWN = "local.eno.eno_mobile.LIVE_ALERT_SHUTDOWN"

        fun pinCapsule(context: Context) {
            val appCtx = context.applicationContext
            val intent = Intent(appCtx, EnoLiveAlertVoiceService::class.java).apply {
                action = ACTION_PIN
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    appCtx.startForegroundService(intent)
                } else {
                    appCtx.startService(intent)
                }
            } catch (t: Throwable) {
                Log.w(TAG, "pinCapsule startService skipped: ${t.message}")
            }
        }

        fun startListening(context: Context) {
            val appCtx = context.applicationContext
            val intent = Intent(appCtx, EnoLiveAlertVoiceService::class.java).apply {
                action = ACTION_START_LISTEN
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    appCtx.startForegroundService(intent)
                } else {
                    appCtx.startService(intent)
                }
            } catch (t: Throwable) {
                Log.e(TAG, "startListening failed", t)
            }
        }

        fun submitTypedQuestion(context: Context, question: String) {
            val clean = question.trim()
            if (clean.isEmpty()) return
            val appCtx = context.applicationContext
            val intent = Intent(appCtx, EnoLiveAlertVoiceService::class.java).apply {
                action = ACTION_SUBMIT_TEXT
                putExtra(EXTRA_TYPED_TEXT, clean)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    appCtx.startForegroundService(intent)
                } else {
                    appCtx.startService(intent)
                }
            } catch (t: Throwable) {
                Log.e(TAG, "submitTypedQuestion failed", t)
            }
        }

        fun speakBearReaction(context: Context, line: String, pose: String = "happy") {
            val appCtx = context.applicationContext
            val intent = Intent(appCtx, EnoLiveAlertVoiceService::class.java).apply {
                action = ACTION_BEAR_REACTION
                putExtra(EXTRA_REACTION_LINE, line)
                putExtra(EXTRA_REACTION_POSE, pose)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    appCtx.startForegroundService(intent)
                } else {
                    appCtx.startService(intent)
                }
            } catch (t: Throwable) {
                Log.w(TAG, "speakBearReaction failed: ${t.message}")
            }
        }

        fun stopServiceCleanly(context: Context) {
            val appCtx = context.applicationContext
            try {
                appCtx.stopService(Intent(appCtx, EnoLiveAlertVoiceService::class.java))
            } catch (_: Throwable) {}
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var activeJob: Job? = null
    private var recognizer: SpeechRecognizer? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var isListeningNow = false
    private var latestPartial = ""
    private var silenceSubmitRunnable: Runnable? = null
    private var lastRmsPushMs = 0L

    // Gyro + accelerometer reactive bear physics inside the Live Alert bubble
    private var sensorManager: SensorManager? = null
    private var powerManager: PowerManager? = null
    private var gravX = 0f
    private var gravY = 9.8f
    private var lastSentTilt = 0f
    private var lastSentShiftX = 0f
    private var lastSensorPushMs = 0L
    private var lastBurstUntilMs = 0L
    private var activeBurst = ""

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        initTts()
        powerManager = getSystemService(PowerManager::class.java)
        sensorManager = getSystemService(SensorManager::class.java)
        registerBearMotionSensors()
    }

    private fun registerBearMotionSensors() {
        val sm = sensorManager ?: return
        try {
            sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)?.let {
                sm.registerListener(this, it, SensorManager.SENSOR_DELAY_UI)
            }
            sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE)?.let {
                sm.registerListener(this, it, SensorManager.SENSOR_DELAY_UI)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Motion sensor registration skipped: ${t.message}")
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    override fun onSensorChanged(event: SensorEvent) {
        if (powerManager?.isInteractive == false) return
        val now = System.currentTimeMillis()
        when (event.sensor.type) {
            Sensor.TYPE_ACCELEROMETER -> {
                val ax = event.values[0]
                val ay = event.values[1]
                val az = event.values[2]
                // Low-pass filter gravity vector
                gravX = gravX * 0.78f + ax * 0.22f
                gravY = gravY * 0.78f + ay * 0.22f

                // Linear acceleration spike -> deliberate shake / toss burst
                val linX = ax - gravX
                val linY = ay - gravY
                val linMag = kotlin.math.sqrt(linX * linX + linY * linY + (az - 0f) * (az - 0f))
                if (linMag > 16.5f && now > lastBurstUntilMs) {
                    activeBurst = "shake"
                    lastBurstUntilMs = now + 1100L
                    lastSensorPushMs = now
                    EnoLiveAlertManager.updateMotionPhysics(
                        context = this,
                        tiltDeg = (-gravX * 4.2f).coerceIn(-28f, 28f),
                        shiftX = (-gravX * 3.0f).coerceIn(-20f, 20f),
                        shiftY = -12f,
                        squashY = 1.14f,
                        motionBurst = "shake",
                    )
                    return
                }

                // Clear expired motion burst back to live tilt
                if (activeBurst.isNotEmpty() && now >= lastBurstUntilMs) {
                    activeBurst = ""
                }
                if (now - lastSensorPushMs < 240L) return

                val targetTilt = (-gravX * 3.6f).coerceIn(-26f, 26f)
                val targetShiftX = (-gravX * 2.5f).coerceIn(-18f, 18f)
                val targetShiftY = ((gravY - 7.5f) * 1.4f).coerceIn(-10f, 12f)
                val deltaTilt = kotlin.math.abs(targetTilt - lastSentTilt)
                val deltaShift = kotlin.math.abs(targetShiftX - lastSentShiftX)
                if (deltaTilt >= 3.0f || deltaShift >= 2.2f) {
                    lastSentTilt = targetTilt
                    lastSentShiftX = targetShiftX
                    lastSensorPushMs = now
                    val leanSquash = 1f - (kotlin.math.abs(targetTilt) / 260f)
                    EnoLiveAlertManager.updateMotionPhysics(
                        context = this,
                        tiltDeg = targetTilt,
                        shiftX = targetShiftX,
                        shiftY = targetShiftY,
                        squashY = leanSquash,
                        motionBurst = activeBurst,
                    )
                }
            }
            Sensor.TYPE_GYROSCOPE -> {
                // Fast twist/flick on gyro triggers playful bounce inside the bear bubble
                val omega = kotlin.math.sqrt(
                    event.values[0] * event.values[0] +
                        event.values[1] * event.values[1] +
                        event.values[2] * event.values[2],
                )
                if (omega > 4.8f && now > lastBurstUntilMs) {
                    activeBurst = "shake"
                    lastBurstUntilMs = now + 950L
                    lastSensorPushMs = now
                    EnoLiveAlertManager.updateMotionPhysics(
                        context = this,
                        tiltDeg = (event.values[2] * 6f).coerceIn(-26f, 26f),
                        shiftX = (-gravX * 2.8f).coerceIn(-20f, 20f),
                        shiftY = -10f,
                        squashY = 1.12f,
                        motionBurst = "shake",
                    )
                }
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: ACTION_PIN
        val hasMicPerm = checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

        val initialNotif = EnoLiveAlertManager.buildNotification(
            context = this,
            title = if (action == ACTION_START_LISTEN) "eno.  ·  Listening" else "eno.",
            body = if (action == ACTION_START_LISTEN) "Listening to you..." else "Ready when you are.",
            chipText = if (action == ACTION_START_LISTEN) "Listening" else "eno.",
            pose = if (action == ACTION_START_LISTEN) "listening" else "happy",
            phase = if (action == ACTION_START_LISTEN) "listening" else "idle",
            progress = if (action == ACTION_START_LISTEN) 24 else -1,
        )

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val fgsType = if (action == ACTION_START_LISTEN && hasMicPerm) {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                } else {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                }
                startForeground(EnoLiveAlertManager.NOTIF_ID, initialNotif, fgsType)
            } else {
                startForeground(EnoLiveAlertManager.NOTIF_ID, initialNotif)
            }
            EnoLiveAlertManager.setVisibleFlag(this, true)
        } catch (t: Throwable) {
            Log.e(TAG, "startForeground failed ($action): ${t.message}")
            stopSelf()
            return START_NOT_STICKY
        }

        when (action) {
            ACTION_START_LISTEN -> {
                if (!hasMicPerm) {
                    pushCapsule(
                        title = "eno.  ·  Mic Needed",
                        body = "Open ENO once to grant Microphone permission.",
                        chip = "Mic",
                        pose = "waving",
                        phase = "idle",
                    )
                } else {
                    beginListeningSession()
                }
            }
            ACTION_SUBMIT_TEXT -> {
                val direct = intent?.getStringExtra(EXTRA_TYPED_TEXT)?.trim().orEmpty()
                val remote = RemoteInput.getResultsFromIntent(intent)
                    ?.getCharSequence(EnoLiveAlertManager.KEY_TEXT_REPLY)
                    ?.toString()
                    ?.trim()
                    .orEmpty()
                val typed = direct.ifBlank { remote }
                if (typed.isNotBlank()) {
                    stopRecognizerOnly()
                    tts?.stop()
                    submitTranscript(typed)
                }
            }
            ACTION_BEAR_REACTION -> {
                val line = intent?.getStringExtra(EXTRA_REACTION_LINE)?.trim().orEmpty()
                val pose = intent?.getStringExtra(EXTRA_REACTION_POSE)?.trim().orEmpty().ifBlank { "happy" }
                if (line.isNotBlank()) {
                    pushCapsule(
                        title = "eno.",
                        body = line,
                        chip = "eno.",
                        pose = pose,
                        phase = "idle",
                    )
                    val engine = tts
                    if (engine != null && ttsReady) {
                        configurePersonaVoice()
                        engine.speak(line, TextToSpeech.QUEUE_FLUSH, null, "eno_bear_${System.currentTimeMillis()}")
                    }
                }
            }
            ACTION_PET_BEAR -> {
                val now = System.currentTimeMillis()
                activeBurst = "pet"
                lastBurstUntilMs = now + 1500L
                EnoLiveAlertManager.updateMotionPhysics(
                    context = this,
                    tiltDeg = 6f,
                    shiftX = 0f,
                    shiftY = -8f,
                    squashY = 0.88f,
                    motionBurst = "pet",
                )
                mainHandler.postDelayed({
                    if (activeBurst == "pet") {
                        activeBurst = ""
                        EnoLiveAlertManager.updateMotionPhysics(
                            context = this,
                            tiltDeg = lastSentTilt,
                            shiftX = lastSentShiftX,
                            shiftY = 0f,
                            squashY = 1f,
                            motionBurst = "",
                        )
                    }
                }, 1400L)
            }
            ACTION_STOP_TURN -> {
                if (isListeningNow && latestPartial.isNotBlank()) {
                    val captured = latestPartial
                    stopRecognizerOnly()
                    submitTranscript(captured)
                } else {
                    cancelActiveTurnToIdle()
                }
            }
            ACTION_SHUTDOWN -> {
                cancelActiveTurnToIdle()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            else -> {
                EnoLiveAlertManager.startBearAnimation(this, listOf("happy", "waving"))
            }
        }
        return START_STICKY
    }

    private fun initTts() {
        tts = TextToSpeech(applicationContext) { status ->
            if (status == TextToSpeech.SUCCESS) {
                ttsReady = true
                configurePersonaVoice()
            }
        }
    }

    private fun configurePersonaVoice() {
        val t = tts ?: return
        if (!ttsReady) return
        val prefs = getSharedPreferences(EnoLiveAlertManager.PREFS, Context.MODE_PRIVATE)
        val persona = prefs.getString("cfg_persona", "Lewis") ?: "Lewis"
        val wantFemale = persona.equals("Lucy", ignoreCase = true)
        t.language = Locale.UK
        try {
            val voices = t.voices?.filter {
                it.locale.language == "en" && it.locale.country.equals("GB", true) && !it.isNetworkConnectionRequired
            }.orEmpty()
            val picked = voices.firstOrNull { v ->
                val n = v.name.lowercase(Locale.ROOT)
                if (wantFemale) (n.contains("female") || n.contains("gba") || n.contains("gbc"))
                else (n.contains("male") || n.contains("gbb") || n.contains("gbd"))
            } ?: voices.firstOrNull()
            if (picked != null) t.voice = picked
        } catch (_: Throwable) {}
        t.setSpeechRate(if (wantFemale) 1.0f else 0.96f)
        t.setPitch(if (wantFemale) 1.03f else 0.94f)
    }

    private fun beginListeningSession() {
        mainHandler.post {
            activeJob?.cancel()
            tts?.stop()
            stopRecognizerOnly()
            latestPartial = ""
            isListeningNow = true

            pushCapsule(
                title = "eno.  ·  Listening",
                body = "Go ahead — I'm listening...",
                chip = "Listening",
                pose = "listening",
                phase = "listening",
                progress = 22,
            )
            EnoLiveAlertManager.startBearAnimation(this, listOf("listening", "waving"))

            if (!SpeechRecognizer.isRecognitionAvailable(this)) {
                isListeningNow = false
                pushCapsule(
                    title = "eno.",
                    body = "Speech recognition isn't available on this phone.",
                    chip = "eno.",
                    pose = "neutral",
                    phase = "idle",
                )
                return@post
            }

            val prefs = getSharedPreferences(EnoLiveAlertManager.PREFS, Context.MODE_PRIVATE)
            val engineMode = prefs.getString("cfg_engine_mode", "cloud") ?: "cloud"

            val sr = SpeechRecognizer.createSpeechRecognizer(this)
            recognizer = sr
            sr.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {
                    Log.i(TAG, "Native Live Alert mic ready for speech")
                }

                override fun onBeginningOfSpeech() {}

                override fun onRmsChanged(rmsdB: Float) {
                    if (!isListeningNow) return
                    val now = System.currentTimeMillis()
                    if (now - lastRmsPushMs < 240L) return
                    lastRmsPushMs = now
                    val bars = when {
                        rmsdB > 8f -> "▂▅█▇▅▂"
                        rmsdB > 5f -> "▁▄▇▅▃▁"
                        rmsdB > 2f -> "▁▃▅▃▂▁"
                        else -> "▁▂▃▂▁"
                    }
                    val shown = if (latestPartial.isNotBlank()) "\"$latestPartial\"" else "$bars  Listening..."
                    pushCapsule(
                        title = "eno.  ·  Listening",
                        body = shown,
                        chip = "Listening",
                        pose = "listening",
                        phase = "listening",
                    )
                }

                override fun onBufferReceived(buffer: ByteArray?) {}

                override fun onEndOfSpeech() {}

                override fun onError(error: Int) {
                    Log.w(TAG, "SpeechRecognizer onError=$error partial='$latestPartial'")
                    silenceSubmitRunnable?.let { mainHandler.removeCallbacks(it) }
                    isListeningNow = false
                    if (latestPartial.isNotBlank()) {
                        val captured = latestPartial
                        latestPartial = ""
                        submitTranscript(captured)
                    } else {
                        pushCapsule(
                            title = "eno.",
                            body = "Didn't catch anything — tap Talk or press Power anytime.",
                            chip = "eno.",
                            pose = "waving",
                            phase = "idle",
                        )
                    }
                }

                override fun onResults(results: Bundle?) {
                    silenceSubmitRunnable?.let { mainHandler.removeCallbacks(it) }
                    isListeningNow = false
                    val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    val text = matches?.firstOrNull()?.trim().orEmpty().ifBlank { latestPartial.trim() }
                    latestPartial = ""
                    if (text.isBlank()) {
                        pushCapsule(
                            title = "eno.",
                            body = "Ready when you are.",
                            chip = "eno.",
                            pose = "happy",
                            phase = "idle",
                        )
                    } else {
                        submitTranscript(text)
                    }
                }

                override fun onPartialResults(partialResults: Bundle?) {
                    val part = partialResults
                        ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?.firstOrNull()
                        ?.trim()
                        .orEmpty()
                    if (part.isNotBlank()) {
                        latestPartial = part
                        pushCapsule(
                            title = "eno.  ·  Listening",
                            body = "\"$part\"",
                            chip = "Listening",
                            pose = "listening",
                            phase = "listening",
                            progress = 68,
                        )
                        // Safety pause timer so ColorOS never swallows final speech callback
                        silenceSubmitRunnable?.let { mainHandler.removeCallbacks(it) }
                        val submitTask = Runnable {
                            if (isListeningNow && latestPartial.isNotBlank()) {
                                val captured = latestPartial
                                latestPartial = ""
                                stopRecognizerOnly()
                                submitTranscript(captured)
                            }
                        }
                        silenceSubmitRunnable = submitTask
                        mainHandler.postDelayed(submitTask, 2400L)
                    }
                }

                override fun onEvent(eventType: Int, params: Bundle?) {}
            })

            val recIntent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 1800L)
                putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 1500L)
                if (engineMode.equals("inPhone", ignoreCase = true)) {
                    putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                }
            }
            sr.startListening(recIntent)
        }
    }

    private fun stopRecognizerOnly() {
        silenceSubmitRunnable?.let { mainHandler.removeCallbacks(it) }
        silenceSubmitRunnable = null
        isListeningNow = false
        try {
            recognizer?.stopListening()
            recognizer?.cancel()
            recognizer?.destroy()
        } catch (_: Throwable) {}
        recognizer = null
    }

    private fun cancelActiveTurnToIdle() {
        stopRecognizerOnly()
        activeJob?.cancel()
        tts?.stop()
        pushCapsule(
            title = "eno.",
            body = "Ready when you are.",
            chip = "eno.",
            pose = "happy",
            phase = "idle",
        )
        EnoLiveAlertManager.startBearAnimation(this, listOf("happy", "waving"))
    }

    private fun submitTranscript(question: String) {
        Log.i(TAG, "Submitting transcript in Native Live Alert: '$question'")
        pushCapsule(
            title = "eno.  ·  Thinking",
            body = "\"$question\"",
            chip = "Thinking",
            pose = "thinking",
            phase = "thinking",
            progress = -1,
        )
        EnoLiveAlertManager.startBearAnimation(this, listOf("thinking", "neutral"))

        activeJob?.cancel()
        activeJob = serviceScope.launch(Dispatchers.IO) {
            val prefs = getSharedPreferences(EnoLiveAlertManager.PREFS, Context.MODE_PRIVATE)
            val engineMode = prefs.getString("cfg_engine_mode", "cloud") ?: "cloud"
            val provider = prefs.getString("cfg_cloud_provider", "modeluxai") ?: "modeluxai"
            val apiKey = prefs.getString("cfg_cloud_key", "") ?: ""
            val model = prefs.getString("cfg_cloud_model", "") ?: ""
            val persona = prefs.getString("cfg_persona", "Lewis") ?: "Lewis"
            val respMode = prefs.getString("cfg_response_mode", "Normal") ?: "Normal"
            Log.i(TAG, "Inference config: engine=$engineMode provider=$provider model=$model hasKey=${apiKey.isNotBlank()}")

            val sysPrompt = buildSystemPrompt(persona, respMode, question)
            val rawAnswer = try {
                if (engineMode.equals("inPhone", ignoreCase = true)) {
                    var lastPush = 0L
                    EnoInPhoneEngine.getInstance(applicationContext).generateDirect(
                        prompt = question,
                        systemPrompt = sysPrompt,
                        onPartial = { partial ->
                            val now = System.currentTimeMillis()
                            if (now - lastPush >= 420L) {
                                lastPush = now
                                val clean = stripCameraTag(partial).first
                                pushCapsule(
                                    title = "eno.  ·  Thinking",
                                    body = clean.takeLast(180),
                                    chip = "Thinking",
                                    pose = "thinking",
                                    phase = "thinking",
                                    progress = 72,
                                )
                            }
                        },
                    )
                } else {
                    queryCloudDirect(provider, apiKey, model, sysPrompt, question)
                }
            } catch (t: Throwable) {
                Log.e(TAG, "Native Live Alert inference error", t)
                "I hit a snag answering that (${t.message?.take(60) ?: "check your AI Engine settings"})."
            }

            val (cleanReply, _) = stripCameraTag(rawAnswer)
            val finalReply = cleanReply.ifBlank {
                "I'm here — ask me again anytime."
            }

            mainHandler.post {
                speakAndDisplayReply(finalReply, openCameraAfter = false)
            }
        }
    }

    private fun stripCameraTag(raw: String): Pair<String, Boolean> {
        val regex = Regex("\\[\\[?\\s*ENO_CAMERA_REQUEST\\s*\\]?\\]", RegexOption.IGNORE_CASE)
        val wants = regex.containsMatchIn(raw)
        val clean = raw.replace(regex, "").trim()
        return clean to wants
    }

    private fun buildSystemPrompt(persona: String, mode: String, question: String): String {
        val tone = if (mode == "Academic") "Be concise, structured, and precise." else "Be warm, concise, and direct (1-3 short sentences suited for spoken voice & a compact Live Alert capsule)."
        val lower = question.lowercase(Locale.ROOT)
        val healthContext = if (Regex("(step|walk|heart|bpm|hr|sleep|calorie|kcal|fitness|health|band)").containsMatchIn(lower)) {
            val snap = EnoBleFitnessManager.getInstance(applicationContext).getSnapshot()
            val s = snap["steps"]
            val hr = snap["heartRateBpm"] ?: snap["heartRateAvg"]
            val slp = snap["sleepMinutes"] as? Int ?: 0
            val kcal = snap["calories"]
            "\n[Live Fitness Snapshot: steps=${s ?: "unknown"}, heartRateBpm=${hr ?: "unknown"}, sleep=${slp / 60}h ${slp % 60}m, kcal=${kcal ?: "unknown"}]"
        } else ""
        return "You are ENO ($persona), a helpful voice-first personal AI companion. $tone Answer directly without asking to open a camera.$healthContext"
    }

    private fun queryCloudDirect(
        provider: String,
        apiKey: String,
        model: String,
        systemPrompt: String,
        question: String,
    ): String {
        val cleanKey = apiKey.trim()
        if (cleanKey.isBlank()) {
            return "Add your Cloud API key in ENO Settings → General (or switch AI Engine to InPhone for offline mode)."
        }
        val prov = provider.trim().lowercase(Locale.ROOT)
        val rawModel = model.trim()

        // Google AI Studio / Gemini — strictly use the exact Model ID selected in Settings!
        if (prov == "gemini") {
            val selectedModel = rawModel.ifBlank { "gemini-4-live" }
            if (selectedModel == "gemini-4-live") {
                return queryGeminiLiveWebSocket(cleanKey, systemPrompt, question)
            }
            val endpoint = "https://generativelanguage.googleapis.com/v1beta/models/$selectedModel:generateContent"
            val conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 15_000
                readTimeout = 30_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json; charset=UTF-8")
                setRequestProperty("x-goog-api-key", cleanKey)
            }
            val genCfg = JSONObject().apply {
                put("maxOutputTokens", 512)
                if (selectedModel.startsWith("gemma-4-")) {
                    put("thinkingConfig", JSONObject().put("thinkingLevel", "MINIMAL"))
                }
            }
            val payload = JSONObject().apply {
                put(
                    "systemInstruction",
                    JSONObject().put("parts", JSONArray().put(JSONObject().put("text", systemPrompt))),
                )
                put(
                    "contents",
                    JSONArray().put(
                        JSONObject()
                            .put("role", "user")
                            .put("parts", JSONArray().put(JSONObject().put("text", question))),
                    ),
                )
                put("generationConfig", genCfg)
            }.toString()

            OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { it.write(payload) }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val raw = stream?.let { BufferedReader(InputStreamReader(it, Charsets.UTF_8)).use { r -> r.readText() } }.orEmpty()
            if (code !in 200..299) {
                Log.w(TAG, "Gemini REST HTTP $code (model=$selectedModel): ${raw.take(240)}")
                return "Google Gemini returned HTTP $code for $selectedModel. Check your key or model in Settings."
            }
            val json = JSONObject(raw)
            val parts = json.optJSONArray("candidates")
                ?.optJSONObject(0)
                ?.optJSONObject("content")
                ?.optJSONArray("parts")
            val sb = StringBuilder()
            if (parts != null) {
                for (i in 0 until parts.length()) {
                    val p = parts.optJSONObject(i) ?: continue
                    if (p.optBoolean("thought", false)) continue
                    val t = p.optString("text", "")
                    if (t.isNotEmpty()) sb.append(t)
                }
            }
            return sb.toString().trim()
        }

        val endpoint = when (prov) {
            "groq" -> "https://api.groq.com/openai/v1/chat/completions"
            "claude" -> "https://api.anthropic.com/v1/messages"
            "openrouter" -> "https://openrouter.ai/api/v1/chat/completions"
            else -> "https://api.modeluxai.com/v1/chat/completions"
        }
        val effectiveModel = rawModel.ifBlank {
            when (prov) {
                "groq" -> "llama-3.3-70b-versatile"
                "claude" -> "claude-3-5-haiku-latest"
                "openrouter" -> "openai/gpt-4o-mini"
                else -> "bansos/deepseek-v4.1-flash"
            }
        }

        val conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            connectTimeout = 15_000
            readTimeout = 30_000
            doOutput = true
            setRequestProperty("Content-Type", "application/json; charset=UTF-8")
            if (prov == "claude") {
                setRequestProperty("x-api-key", cleanKey)
                setRequestProperty("anthropic-version", "2023-06-01")
            } else {
                setRequestProperty("Authorization", "Bearer $cleanKey")
            }
        }

        val bodyJson = if (prov == "claude") {
            JSONObject().apply {
                put("model", effectiveModel)
                put("max_tokens", 512)
                put("system", systemPrompt)
                put("messages", JSONArray().put(JSONObject().put("role", "user").put("content", question)))
            }.toString()
        } else {
            JSONObject().apply {
                put("model", effectiveModel)
                put("max_tokens", 512)
                put("stream", false)
                put(
                    "messages",
                    JSONArray()
                        .put(JSONObject().put("role", "system").put("content", systemPrompt))
                        .put(JSONObject().put("role", "user").put("content", question)),
                )
            }.toString()
        }

        OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { it.write(bodyJson) }
        val code = conn.responseCode
        val stream = if (code in 200..299) conn.inputStream else conn.errorStream
        val raw = stream?.let { BufferedReader(InputStreamReader(it, Charsets.UTF_8)).use { r -> r.readText() } }.orEmpty()
        if (code !in 200..299) {
            Log.w(TAG, "Cloud HTTP $code (provider=$prov, model=$effectiveModel): ${raw.take(240)}")
            return "Cloud provider ($prov) returned HTTP $code for $effectiveModel. Check your API key or model in Settings."
        }
        val json = JSONObject(raw)
        return if (prov == "claude") {
            json.optJSONArray("content")?.optJSONObject(0)?.optString("text", "")?.trim().orEmpty()
        } else {
            json.optJSONArray("choices")?.optJSONObject(0)?.optJSONObject("message")?.optString("content", "")?.trim().orEmpty()
        }
    }

    /**
     * Exact native implementation of Flutter's `googleLiveReply` (lib/google_models.dart)
     * so `gemini-4-live` selected in Settings works identically from the Home Screen Live Alert!
     */
    private fun queryGeminiLiveWebSocket(
        apiKey: String,
        systemPrompt: String,
        question: String,
    ): String {
        val client = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(35, TimeUnit.SECONDS)
            .build()
        val req = Request.Builder()
            .url("wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
            .header("x-goog-api-key", apiKey)
            .build()

        val latch = CountDownLatch(1)
        val resultRef = AtomicReference<String?>(null)
        val errorRef = AtomicReference<String?>(null)
        val sentTurn = AtomicBoolean(false)
        val answer = StringBuilder()

        fun handleJsonFrame(ws: WebSocket, rawText: String) {
            try {
                val event = JSONObject(rawText)
                if (event.has("setupComplete") && sentTurn.compareAndSet(false, true)) {
                    val turnPayload = JSONObject().put(
                        "clientContent",
                        JSONObject()
                            .put(
                                "turns",
                                JSONArray().put(
                                    JSONObject()
                                        .put("role", "user")
                                        .put("parts", JSONArray().put(JSONObject().put("text", question))),
                                ),
                            )
                            .put("turnComplete", true),
                    ).toString()
                    ws.send(turnPayload)
                }
                val content = event.optJSONObject("serverContent") ?: return
                val fragment = content.optJSONObject("outputTranscription")?.optString("text", "")
                if (!fragment.isNullOrEmpty()) {
                    answer.append(fragment)
                }
                if (content.optBoolean("interrupted", false)) {
                    errorRef.compareAndSet(null, "Gemini Live turn was interrupted.")
                    ws.close(1000, "interrupted")
                    latch.countDown()
                    return
                }
                if (content.optBoolean("turnComplete", false)) {
                    resultRef.compareAndSet(null, answer.toString().trim())
                    ws.close(1000, "done")
                    latch.countDown()
                }
            } catch (t: Throwable) {
                Log.w(TAG, "Gemini Live frame parse warning: ${t.message}")
            }
        }

        val ws = client.newWebSocket(req, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                val setup = JSONObject().put(
                    "setup",
                    JSONObject()
                        .put("model", "models/gemini-4-live")
                        .put(
                            "systemInstruction",
                            JSONObject().put("parts", JSONArray().put(JSONObject().put("text", systemPrompt))),
                        )
                        .put(
                            "generationConfig",
                            JSONObject().put("responseModalities", JSONArray().put("AUDIO")),
                        )
                        .put("outputAudioTranscription", JSONObject()),
                ).toString()
                webSocket.send(setup)
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                handleJsonFrame(webSocket, text)
            }

            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                handleJsonFrame(webSocket, bytes.utf8())
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                val code = response?.code
                Log.w(TAG, "Gemini Live WS failure (http=$code): ${t.message}")
                val partial = answer.toString().trim()
                if (partial.isNotEmpty()) {
                    resultRef.compareAndSet(null, partial)
                } else {
                    errorRef.compareAndSet(
                        null,
                        if (code != null) "Gemini Live returned HTTP $code. Check your AI Studio key."
                        else "Could not connect to Gemini Live (${t.message?.take(60) ?: "network error"}).",
                    )
                }
                latch.countDown()
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                val partial = answer.toString().trim()
                if (partial.isNotEmpty()) {
                    resultRef.compareAndSet(null, partial)
                }
                latch.countDown()
            }
        })

        val finished = latch.await(35, TimeUnit.SECONDS)
        try { ws.close(1000, "finish") } catch (_: Throwable) {}
        client.dispatcher.executorService.shutdown()
        client.connectionPool.evictAll()

        if (!finished) {
            return answer.toString().trim().ifBlank { "Gemini Live timed out. Try asking again." }
        }
        return resultRef.get()?.takeIf { it.isNotBlank() }
            ?: errorRef.get()
            ?: "Gemini Live ended without a reply. Try asking again."
    }

    private fun speakAndDisplayReply(reply: String, openCameraAfter: Boolean) {
        pushCapsule(
            title = "eno.  ·  Speaking",
            body = reply,
            chip = "Speaking",
            pose = "happy",
            phase = "speaking",
        )
        EnoLiveAlertManager.startBearAnimation(this, listOf("happy", "celebrating"))

        val engine = tts
        if (engine != null && ttsReady) {
            configurePersonaVoice()
            val uttId = "eno_live_${System.currentTimeMillis()}"
            engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) {}
                override fun onDone(utteranceId: String?) {
                    mainHandler.post {
                        onFinishSpeaking(reply, openCameraAfter)
                    }
                }
                @Deprecated("Deprecated in Java")
                override fun onError(utteranceId: String?) {
                    mainHandler.post {
                        onFinishSpeaking(reply, openCameraAfter)
                    }
                }
            })
            val speechClean = reply.replace(Regex("[*`_#]+"), "")
            engine.speak(speechClean, TextToSpeech.QUEUE_FLUSH, null, uttId)
        } else {
            onFinishSpeaking(reply, openCameraAfter)
        }
    }

    private fun onFinishSpeaking(reply: String, @Suppress("UNUSED_PARAMETER") openCameraAfter: Boolean) {
        pushCapsule(
            title = "eno.",
            body = reply,
            chip = "eno.",
            pose = "happy",
            phase = "idle",
        )
        EnoLiveAlertManager.startBearAnimation(this, listOf("happy", "waving"))
    }

    private fun pushCapsule(
        title: String,
        body: String,
        chip: String,
        pose: String,
        phase: String,
        progress: Int = -1,
    ) {
        val notif = EnoLiveAlertManager.buildNotification(
            context = this,
            title = title,
            body = body,
            chipText = chip,
            pose = pose,
            phase = phase,
            progress = progress,
        )
        try {
            getSystemService(NotificationManager::class.java)?.notify(EnoLiveAlertManager.NOTIF_ID, notif)
        } catch (_: Throwable) {}
    }

    override fun onDestroy() {
        try { sensorManager?.unregisterListener(this) } catch (_: Throwable) {}
        stopRecognizerOnly()
        activeJob?.cancel()
        serviceScope.cancel()
        try {
            tts?.stop()
            tts?.shutdown()
        } catch (_: Throwable) {}
        super.onDestroy()
    }
}
