package local.eno.eno_mobile

import android.content.Intent
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Translucent top-anchored floating assistant card invoked via Android's Default
 * Digital Assistant (Power button / corner swipe / Home long-press) or the Home Widget.
 */
class EnoAssistActivity : FlutterActivity() {
    private var tools: EnoAndroidTools? = null
    private var initialAction: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
    }

    override fun getBackgroundMode(): FlutterActivityLaunchConfigs.BackgroundMode {
        return FlutterActivityLaunchConfigs.BackgroundMode.transparent
    }

    override fun getInitialRoute(): String = "/assist"

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        initialAction = intent.getStringExtra("eno_assist_action")
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        initialAction = intent?.getStringExtra("eno_assist_action")
        tools = EnoAndroidTools(this).also { it.attach(engine.dartExecutor.binaryMessenger) }

        MethodChannel(engine.dartExecutor.binaryMessenger, "local.eno/assist")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialAction" -> {
                        val action = initialAction
                        initialAction = null
                        result.success(action)
                    }
                    "dismiss" -> {
                        finish()
                        result.success(null)
                    }
                    "openFullApp" -> {
                        val launch = Intent(this, MainActivity::class.java).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        }
                        startActivity(launch)
                        finish()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        if (tools?.onRequestPermissionsResult(code, results) == true) return
        super.onRequestPermissionsResult(code, permissions, results)
    }
}
