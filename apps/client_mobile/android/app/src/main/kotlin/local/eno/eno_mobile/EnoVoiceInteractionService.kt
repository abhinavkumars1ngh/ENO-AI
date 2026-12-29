package local.eno.eno_mobile

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.service.voice.VoiceInteractionService
import android.service.voice.VoiceInteractionSession
import android.service.voice.VoiceInteractionSessionService
import android.speech.RecognitionService

class EnoVoiceInteractionService : VoiceInteractionService()

/**
 * Minimal RecognitionService declaration required by Android 12-16
 * VoiceInteractionManagerService so ENO AI is bound as a full Digital Assistant
 * for Power-button long-press, corner-swipe, and Home long-press triggers.
 */
class EnoRecognitionService : RecognitionService() {
    override fun onStartListening(recognizerIntent: Intent?, listener: Callback?) {
        // Voice dictation is handled directly inside the floating ENO overlay card.
    }

    override fun onCancel(listener: Callback?) {}

    override fun onStopListening(listener: Callback?) {}
}

class EnoVoiceInteractionSessionService : VoiceInteractionSessionService() {
    override fun onNewSession(args: Bundle?): VoiceInteractionSession {
        return EnoVoiceInteractionSession(this)
    }
}

class EnoVoiceInteractionSession(context: Context) : VoiceInteractionSession(context) {
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onShow(args: Bundle?, showFlags: Int) {
        super.onShow(args, showFlags)
        // When Native Live Alert mode is selected on Android 16 / ColorOS 16,
        // NEVER launch an Activity of local.eno.eno_mobile — otherwise ColorOS hides
        // the punch-hole Live Alert capsule! Run voice -> LLM -> TTS headlessly inside
        // EnoLiveAlertVoiceService so the native capsule stays 100% visible & interactive.
        if (EnoLiveAlertManager.isNativeModePreferred(context)) {
            EnoLiveAlertVoiceService.startListening(context)
            mainHandler.postDelayed({
                try { finish() } catch (_: Throwable) {}
            }, 120)
            return
        }

        val intent = Intent(context, EnoAssistActivity::class.java).apply {
            action = Intent.ACTION_ASSIST
            putExtra("eno_assist_action", "talk")
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            )
        }
        try {
            // Official Android API exempt from Background Activity Launch restrictions
            // when triggered via Power-button long-press or gesture navigation.
            startAssistantActivity(intent)
        } catch (_: Throwable) {
            try {
                context.startActivity(intent)
            } catch (_: Throwable) {}
        }
        // Delay session finish slightly so ActivityTaskManager completes the authorized launch.
        mainHandler.postDelayed({
            try {
                finish()
            } catch (_: Throwable) {}
        }, 350)
    }
}
