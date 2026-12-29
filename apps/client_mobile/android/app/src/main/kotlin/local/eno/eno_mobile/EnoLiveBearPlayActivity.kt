package local.eno.eno_mobile

import android.animation.ValueAnimator
import android.app.Activity
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.WindowManager
import android.view.animation.OvershootInterpolator
import android.widget.FrameLayout
import android.widget.TextView
import kotlin.math.hypot
import kotlin.math.sin

/**
 * Zero-dimming interactive ENO pixel-bear playground launched when the user taps
 * the bear/card inside the ColorOS Native Live Alert.
 *
 * - Tap the bear -> pet it (hearts burst, happy bounce, sweet rotating reaction).
 * - Tap & hold the bear -> pick up ONLY the bear and drag it anywhere across the screen
 *   with dangling wiggle physics.
 * - Drop the bear elsewhere -> it lands with a squash-bounce, shows a tiny obsidian
 *   speech bubble, speaks a rotating cheeky-polite line ("Oi, I was just doing my job!
 *   Let me be in peace."), and glides smoothly back home to the Native Live Alert!
 */
class EnoLiveBearPlayActivity : Activity() {

    companion object {
        private var petIndex = 0
        private var dropIndex = 0

        private val PET_LINES = listOf(
            "Hehe, right behind the ears, please!",
            "Aww, thanks for the head pats.",
            "Mmm, okay, I do quite like that.",
            "Best human around — don't stop.",
            "Careful with the yellow scarf, hehe.",
        )

        private val DROP_LINES = listOf(
            "Oi, I was just doing my job! Let me be in peace.",
            "Excuse me! I'm on the clock here — let me be in peace, please.",
            "Hey! A bear's trying to work up there, you know.",
            "Mind the yellow scarf! I was busy being your assistant.",
            "Unbelievable. Just trying to do an honest day's work here.",
            "Right, very funny. Back to my little home I go.",
        )
    }

    private val handler = Handler(Looper.getMainLooper())
    private var autoCloseRunnable: Runnable? = null
    private var wiggleAnimator: ValueAnimator? = null

    private fun dp(v: Float): Float = v * resources.displayMetrics.density
    private fun dpInt(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private inner class PixelBearView : View(this) {
        private val bitmaps = mutableMapOf<String, Bitmap>()
        private val pixelPaint = Paint().apply {
            isFilterBitmap = false
            isDither = false
        }
        private val particlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = dp(20f)
            typeface = android.graphics.Typeface.DEFAULT_BOLD
            textAlign = Paint.Align.CENTER
        }

        var pose: String = "happy"
            set(value) {
                field = value
                invalidate()
            }
        var particle: String = ""
            set(value) {
                field = value
                invalidate()
            }
        var particleColor: Int = Color.parseColor("#F08A9D")
        var particleLift: Float = 0f

        private fun getBitmap(name: String): Bitmap? {
            bitmaps[name]?.let { if (!it.isRecycled) return it }
            return try {
                assets.open("flutter_assets/assets/bear/$name.png").use { stream ->
                    val bmp = BitmapFactory.decodeStream(stream) ?: return null
                    bitmaps[name] = bmp
                    bmp
                }
            } catch (_: Throwable) {
                null
            }
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val bmp = getBitmap(pose) ?: getBitmap("happy") ?: return
            val pad = dpInt(10)
            val dst = Rect(pad, pad + dpInt(12), width - pad, height - pad)
            canvas.drawBitmap(bmp, Rect(0, 0, bmp.width, bmp.height), dst, pixelPaint)
            if (particle.isNotEmpty()) {
                particlePaint.color = particleColor
                canvas.drawText(particle, width * 0.5f, dp(22f) - particleLift, particlePaint)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        window.addFlags(WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN)
        window.setLayout(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        window.setBackgroundDrawableResource(android.R.color.transparent)

        val root = FrameLayout(this)

        val bearSize = dpInt(92)
        val homeX = dp(24f)
        val homeY = dp(86f)

        val bear = PixelBearView().apply {
            layoutParams = FrameLayout.LayoutParams(bearSize, bearSize)
            x = homeX
            y = homeY
            pose = "happy"
            particle = "✦"
            particleColor = Color.parseColor("#E5B84E")
        }

        val bubbleBg = GradientDrawable().apply {
            setColor(Color.parseColor("#F20E0D0B"))
            cornerRadius = dp(18f)
            setStroke(dpInt(1), Color.parseColor("#4D4230"))
        }
        val bubble = TextView(this).apply {
            text = "Tap to pet · Hold to drag me!"
            setTextColor(Color.parseColor("#F7F3EA"))
            textSize = 13f
            background = bubbleBg
            setPadding(dpInt(14), dpInt(8), dpInt(14), dpInt(8))
            maxWidth = dpInt(250)
            elevation = dp(8f)
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }

        fun positionBubbleNearBear() {
            val screenW = resources.displayMetrics.widthPixels.toFloat()
            val screenH = resources.displayMetrics.heightPixels.toFloat()
            bubble.measure(
                View.MeasureSpec.makeMeasureSpec(dpInt(250), View.MeasureSpec.AT_MOST),
                View.MeasureSpec.makeMeasureSpec(dpInt(120), View.MeasureSpec.AT_MOST),
            )
            val bw = bubble.measuredWidth.toFloat()
            val bh = bubble.measuredHeight.toFloat()
            val targetX = (bear.x + bearSize * 0.5f - bw * 0.5f)
                .coerceIn(dp(14f), (screenW - bw - dp(14f)).coerceAtLeast(dp(14f)))
            val aboveY = bear.y - bh - dp(8f)
            val belowY = bear.y + bearSize + dp(8f)
            bubble.x = targetX
            bubble.y = if (aboveY >= dp(54f)) aboveY else belowY.coerceAtMost(screenH - bh - dp(24f))
        }

        fun scheduleAutoClose(delayMs: Long) {
            autoCloseRunnable?.let { handler.removeCallbacks(it) }
            val r = Runnable { returnHomeAndClose(bear, homeX, homeY) }
            autoCloseRunnable = r
            handler.postDelayed(r, delayMs)
        }

        fun haptic(ms: Long) {
            try {
                val vib = getSystemService(Vibrator::class.java) ?: return
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    vib.vibrate(VibrationEffect.createOneShot(ms, VibrationEffect.DEFAULT_AMPLITUDE))
                } else {
                    @Suppress("DEPRECATION")
                    vib.vibrate(ms)
                }
            } catch (_: Throwable) {}
        }

        fun triggerPetReaction() {
            haptic(22L)
            val line = PET_LINES[petIndex % PET_LINES.size]
            petIndex++
            bear.pose = "hearts"
            bear.particle = "♥ ♥"
            bear.particleColor = Color.parseColor("#F08A9D")
            bubble.text = line
            positionBubbleNearBear()

            bear.animate()
                .scaleX(1.16f)
                .scaleY(0.86f)
                .setDuration(110L)
                .withEndAction {
                    bear.animate()
                        .scaleX(1f)
                        .scaleY(1f)
                        .setInterpolator(OvershootInterpolator(2.4f))
                        .setDuration(260L)
                        .start()
                }
                .start()

            EnoLiveAlertVoiceService.speakBearReaction(this, line, pose = "hearts")
            scheduleAutoClose(3000L)
        }

        fun triggerDropReaction() {
            haptic(35L)
            val line = DROP_LINES[dropIndex % DROP_LINES.size]
            dropIndex++
            bear.pose = "exercising"
            bear.particle = "!"
            bear.particleColor = Color.parseColor("#E5B84E")
            bubble.text = line
            positionBubbleNearBear()

            bear.animate()
                .rotation(0f)
                .scaleX(1.22f)
                .scaleY(0.80f)
                .setDuration(120L)
                .withEndAction {
                    bear.animate()
                        .scaleX(1f)
                        .scaleY(1f)
                        .setInterpolator(OvershootInterpolator(2.2f))
                        .setDuration(280L)
                        .start()
                }
                .start()

            EnoLiveAlertVoiceService.speakBearReaction(this, line, pose = "exercising")
            scheduleAutoClose(3400L)
        }

        val touchSlop = ViewConfiguration.get(this).scaledTouchSlop.toFloat()
        var downRawX = 0f
        var downRawY = 0f
        var startBearX = 0f
        var startBearY = 0f
        var dragging = false
        var longPressRunnable: Runnable? = null

        bear.setOnTouchListener { _, ev ->
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    autoCloseRunnable?.let { handler.removeCallbacks(it) }
                    downRawX = ev.rawX
                    downRawY = ev.rawY
                    startBearX = bear.x
                    startBearY = bear.y
                    dragging = false

                    val lpTask = Runnable {
                        dragging = true
                        haptic(30L)
                        bear.pose = "waving"
                        bear.particle = "~"
                        bear.particleColor = Color.parseColor("#E5B84E")
                        bubble.text = "Whoa — hey! Put me down!"
                        positionBubbleNearBear()
                        bear.animate().scaleX(1.12f).scaleY(1.12f).setDuration(120L).start()
                        wiggleAnimator?.cancel()
                        wiggleAnimator = ValueAnimator.ofFloat(0f, (Math.PI * 2).toFloat()).apply {
                            duration = 420L
                            repeatCount = ValueAnimator.INFINITE
                            addUpdateListener { a ->
                                val v = a.animatedValue as Float
                                bear.rotation = (sin(v.toDouble()) * 11.0).toFloat()
                            }
                            start()
                        }
                    }
                    longPressRunnable = lpTask
                    handler.postDelayed(lpTask, 230L)
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = ev.rawX - downRawX
                    val dy = ev.rawY - downRawY
                    if (!dragging && hypot(dx.toDouble(), dy.toDouble()) > touchSlop * 2.2) {
                        // Allow immediate pickup if user intentionally drags far
                        longPressRunnable?.let { handler.removeCallbacks(it) }
                        longPressRunnable = null
                        dragging = true
                        haptic(25L)
                        bear.pose = "waving"
                        bear.particle = "~"
                        bear.particleColor = Color.parseColor("#E5B84E")
                        bubble.text = "Whoa — hey! Where are we going?!"
                    }
                    if (dragging) {
                        val maxX = (resources.displayMetrics.widthPixels - bearSize).toFloat()
                        val maxY = (resources.displayMetrics.heightPixels - bearSize).toFloat()
                        bear.x = (startBearX + dx).coerceIn(0f, maxX)
                        bear.y = (startBearY + dy).coerceIn(dp(28f), maxY)
                        positionBubbleNearBear()
                    }
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    longPressRunnable?.let { handler.removeCallbacks(it) }
                    longPressRunnable = null
                    wiggleAnimator?.cancel()
                    wiggleAnimator = null
                    if (dragging) {
                        dragging = false
                        val movedDist = hypot(
                            (bear.x - startBearX).toDouble(),
                            (bear.y - startBearY).toDouble(),
                        )
                        if (movedDist > dp(28f)) {
                            triggerDropReaction()
                        } else {
                            bear.animate().rotation(0f).scaleX(1f).scaleY(1f).setDuration(140L).start()
                            triggerPetReaction()
                        }
                    } else {
                        triggerPetReaction()
                    }
                    true
                }
                else -> false
            }
        }

        // Tapping outside the bear closes cleanly back to the Live Alert
        root.setOnClickListener { returnHomeAndClose(bear, homeX, homeY) }

        root.addView(bear)
        root.addView(bubble)
        setContentView(root)

        bear.post {
            positionBubbleNearBear()
            // Pop-in animation from the Live Alert bear spot
            bear.scaleX = 0.72f
            bear.scaleY = 0.72f
            bear.animate()
                .scaleX(1f)
                .scaleY(1f)
                .setInterpolator(OvershootInterpolator(2.0f))
                .setDuration(240L)
                .start()
        }
        scheduleAutoClose(6500L)
    }

    private fun returnHomeAndClose(bear: View, homeX: Float, homeY: Float) {
        autoCloseRunnable?.let { handler.removeCallbacks(it) }
        wiggleAnimator?.cancel()
        bear.animate()
            .x(homeX)
            .y(homeY)
            .scaleX(0.65f)
            .scaleY(0.65f)
            .alpha(0f)
            .setDuration(200L)
            .withEndAction {
                finish()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
                } else {
                    @Suppress("DEPRECATION")
                    overridePendingTransition(0, 0)
                }
            }
            .start()
    }

    override fun onDestroy() {
        autoCloseRunnable?.let { handler.removeCallbacks(it) }
        wiggleAnimator?.cancel()
        super.onDestroy()
    }
}
