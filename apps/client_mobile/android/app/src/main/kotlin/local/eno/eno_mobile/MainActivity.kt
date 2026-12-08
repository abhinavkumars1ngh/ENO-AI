package local.eno.eno_mobile

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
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
        MethodChannel(engine.dartExecutor.binaryMessenger, "local.eno/dictation")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "dictate" -> {
                        if (pending != null) {
                            result.error("busy", null, null)
                        } else {
                            pending = result
                            if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                                startLocal()
                            } else {
                                requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), permissionCode)
                            }
                        }
                    }
                    "finish" -> {
                        try { recognizer?.stopListening() } catch (_: RuntimeException) { complete(null) }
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

    private fun startLocal() {
        try {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                !SpeechRecognizer.isOnDeviceRecognitionAvailable(this)) {
                complete(null)
                return
            }
            recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(this)
            recognizer?.setRecognitionListener(this)
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            recognizer?.startListening(intent)
        } catch (_: RuntimeException) { complete(null) }
    }

    private fun complete(words: String?) {
        val callback = pending ?: return
        pending = null
        recognizer?.destroy()
        recognizer = null
        callback.success(words)
    }

    override fun onResults(results: Bundle) {
        complete(results.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull())
    }
    override fun onError(error: Int) = complete(null)
    override fun onReadyForSpeech(params: Bundle?) {}
    override fun onBeginningOfSpeech() {}
    override fun onRmsChanged(rmsdB: Float) {}
    override fun onBufferReceived(buffer: ByteArray?) {}
    override fun onEndOfSpeech() {}
    override fun onPartialResults(partialResults: Bundle?) {}
    override fun onEvent(eventType: Int, params: Bundle?) {}
    override fun onDestroy() {
        sensorBridge?.dispose()
        sensorBridge = null
        complete(null)
        super.onDestroy()
    }
}
