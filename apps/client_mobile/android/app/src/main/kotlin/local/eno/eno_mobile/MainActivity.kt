package local.eno.eno_mobile

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity(), RecognitionListener {
    private var pending: MethodChannel.Result? = null
    private var recognizer: SpeechRecognizer? = null
    private var tools: EnoAndroidTools? = null
    private var sensorBridge: EnoSensorBridge? = null
    private var lastPartial: String = ""
    private val mainHandler = Handler(Looper.getMainLooper())
    private var finishWatchdog: Runnable? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private val permissionCode = 8219

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        tools?.captureLaunchIntent(intent)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        EnoWidgetUpdater.schedulePeriodicRefresh(this)
        tools = EnoAndroidTools(this).also {
            it.captureLaunchIntent(intent)
            it.attach(engine.dartExecutor.binaryMessenger)
        }
        sensorBridge = EnoSensorBridge(this).also {
            it.attach(engine.dartExecutor.binaryMessenger)
        }
        EnoInPhoneEngine.getInstance(applicationContext).attach(engine.dartExecutor.binaryMessenger)
        MethodChannel(engine.dartExecutor.binaryMessenger, "local.eno/dictation")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "dictate" -> {
                        // Never allow a stale previous session to permanently wedge dictation.
                        if (pending != null) {
                            complete(lastPartial.ifBlank { null })
                        }
                        lastPartial = ""
                        pending = result
                        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                            startLocal()
                        } else {
                            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), permissionCode)
                        }
                    }
                    "finish" -> {
                        try {
                            recognizer?.stopListening()
                            // Watchdog: if Android SpeechRecognizer never fires onResults/onError
                            // after stopListening(), return the last captured partial within 1.2s.
                            scheduleFinishWatchdog()
                        } catch (_: RuntimeException) {
                            complete(lastPartial.ifBlank { null })
                        }
                        result.success(null)
                    }
                    "cancel" -> { complete(null); result.success(null) }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        if (tools?.onRequestPermissionsResult(code, results) == true) return
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == permissionCode && pending != null) {
            if (results.firstOrNull() == PackageManager.PERMISSION_GRANTED) startLocal() else complete(null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (tools?.onActivityResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun scheduleFinishWatchdog() {
        finishWatchdog?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable {
            if (pending != null) {
                complete(lastPartial.ifBlank { null })
            }
        }
        finishWatchdog = r
        mainHandler.postDelayed(r, 1200L)
    }

    private fun requestMicAudioFocus() {
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_ASSISTANT)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                    .setOnAudioFocusChangeListener { change ->
                        if (change == AudioManager.AUDIOFOCUS_LOSS ||
                            change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
                            complete(lastPartial.ifBlank { null })
                        }
                    }
                    .build()
                audioFocusRequest = req
                am.requestAudioFocus(req)
            }
        } catch (_: Throwable) {}
    }

    private fun abandonMicAudioFocus() {
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                audioFocusRequest?.let { am.abandonAudioFocusRequest(it) }
                audioFocusRequest = null
            }
        } catch (_: Throwable) {}
    }

    private fun startLocal() {
        try {
            recognizer?.destroy()
            recognizer = null
            val sr = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                SpeechRecognizer.isOnDeviceRecognitionAvailable(this)) {
                SpeechRecognizer.createOnDeviceSpeechRecognizer(this)
            } else if (SpeechRecognizer.isRecognitionAvailable(this)) {
                SpeechRecognizer.createSpeechRecognizer(this)
            } else {
                null
            }
            if (sr == null) {
                complete(null)
                return
            }
            requestMicAudioFocus()
            recognizer = sr
            sr.setRecognitionListener(this)
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                .putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 4000L)
                .putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 3000L)
            sr.startListening(intent)
        } catch (_: RuntimeException) { complete(null) }
    }

    private fun complete(words: String?) {
        finishWatchdog?.let { mainHandler.removeCallbacks(it) }
        finishWatchdog = null
        abandonMicAudioFocus()
        val callback = pending ?: return
        pending = null
        try {
            recognizer?.cancel()
            recognizer?.destroy()
        } catch (_: Throwable) {}
        recognizer = null
        callback.success(words)
    }

    override fun onResults(results: Bundle) {
        val text = results.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
        complete(text ?: lastPartial.ifBlank { null })
    }
    override fun onError(error: Int) {
        // If partial speech was captured before a silence timeout, preserve it instead of dropping.
        val recovered = if (
            (error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT ||
                error == SpeechRecognizer.ERROR_NO_MATCH) &&
            lastPartial.isNotBlank()
        ) lastPartial else null
        complete(recovered)
    }
    override fun onReadyForSpeech(params: Bundle?) {}
    override fun onBeginningOfSpeech() {}
    override fun onRmsChanged(rmsdB: Float) {}
    override fun onBufferReceived(buffer: ByteArray?) {}
    override fun onEndOfSpeech() {
        scheduleFinishWatchdog()
    }
    override fun onPartialResults(partialResults: Bundle?) {
        val text = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
        if (!text.isNullOrBlank()) {
            lastPartial = text
        }
    }
    override fun onEvent(eventType: Int, params: Bundle?) {}
    override fun onDestroy() {
        sensorBridge?.dispose()
        sensorBridge = null
        complete(null)
        super.onDestroy()
    }
}
