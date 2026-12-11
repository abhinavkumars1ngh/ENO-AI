package local.eno.eno_mobile

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import kotlin.math.sin
import kotlin.random.Random

/**
 * Reusable native Android Living ENO Bear view preserving pixel-art crispness
 * (nearest-neighbor rendering) and organic personality behaviors:
 * - Irregular natural blinking
 * - Subtle breathing bob
 * - Head tilt & touch-position gaze tracking
 * - Petting heart (♥), happy sparkle (✦), waking (!), curious (?),
 *   thinking (••), sleepy (z) accents
 * - Animation continuity across size changes (never resets frame on resize)
 * - Automatic pause when detached/invisible (zero background rendering)
 */
class EnoLivingBearView(context: Context) : View(context) {

    enum class Accent { NONE, WAKING, CURIOUS, THINKING, PETTED, HAPPY, SLEEPY }

    private val handler = Handler(Looper.getMainLooper())
    private val bitmapCache = HashMap<Int, Bitmap>()
    private val pixelPaint = Paint().apply {
        isFilterBitmap = false
        isAntiAlias = false
        isDither = false
    }
    private val blinkPaint = Paint().apply {
        color = Color.parseColor("#805334")
        isAntiAlias = false
    }
    private val badgePaint = Paint().apply {
        isAntiAlias = true
        typeface = Typeface.DEFAULT_BOLD
        textAlign = Paint.Align.RIGHT
    }

    private val srcRect = Rect()
    private val dstRect = RectF()

    private var currentPose: String = "waving"
    private var currentAccent: Accent = Accent.NONE
    private var pettedUntilMs: Long = 0L
    private var tapCount: Int = 0
    private var lastTapMs: Long = 0L

    private var breathPhase: Double = 0.0
    private var tiltDeg: Float = 0f
    private var gazeOffsetX: Float = 0f
    private var gazeOffsetY: Float = 0f

    private var isBlinking: Boolean = false
    private var nextBlinkMs: Long = SystemClock.uptimeMillis() + 2600L
    private var blinkEndMs: Long = 0L
    private var running: Boolean = false

    private val frameTick = object : Runnable {
        override fun run() {
            if (!running) return
            val now = SystemClock.uptimeMillis()
            breathPhase = (breathPhase + 0.105) % (Math.PI * 2.0)

            // Organic irregular blinking
            if (currentPose != "sleepy" && now >= pettedUntilMs) {
                if (!isBlinking && now >= nextBlinkMs) {
                    isBlinking = true
                    blinkEndMs = now + 135L
                } else if (isBlinking && now >= blinkEndMs) {
                    isBlinking = false
                    nextBlinkMs = now + 2300L + Random.nextLong(3400L)
                }
            } else {
                isBlinking = false
            }

            // Gentle gaze decay toward neutral
            gazeOffsetX *= 0.92f
            gazeOffsetY *= 0.92f

            invalidate()
            handler.postDelayed(this, 50L) // ~20 fps balanced
        }
    }

    fun setPose(pose: String, accent: Accent? = null) {
        currentPose = pose
        if (accent != null) {
            currentAccent = accent
        } else {
            currentAccent = when (pose) {
                "thinking" -> Accent.THINKING
                "sleepy" -> Accent.SLEEPY
                "celebrating", "happy" -> Accent.HAPPY
                "reading" -> Accent.CURIOUS
                else -> Accent.NONE
            }
        }
        invalidate()
    }

    fun setMotionTilt(degrees: Float) {
        tiltDeg = degrees.coerceIn(-18f, 18f)
    }

    /** Playful/affectionate touch reaction without resetting animation state. */
    fun triggerPetReaction(touchXNorm: Float = 0.5f, touchYNorm: Float = 0.5f) {
        val now = SystemClock.uptimeMillis()
        gazeOffsetX = ((touchXNorm - 0.5f) * 2f).coerceIn(-1f, 1f)
        gazeOffsetY = ((touchYNorm - 0.5f) * 2f).coerceIn(-1f, 1f)
        tapCount = if (now - lastTapMs < 1800L) tapCount + 1 else 1
        lastTapMs = now
        pettedUntilMs = now + 1700L
        currentAccent = if (tapCount >= 2) Accent.HAPPY else Accent.PETTED
        invalidate()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        startLoop()
    }

    override fun onDetachedFromWindow() {
        stopLoop()
        super.onDetachedFromWindow()
    }

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        if (visibility == VISIBLE && isAttachedToWindow) {
            startLoop()
        } else {
            stopLoop()
        }
    }

    private fun startLoop() {
        if (running) return
        running = true
        handler.removeCallbacks(frameTick)
        handler.post(frameTick)
    }

    private fun stopLoop() {
        running = false
        handler.removeCallbacks(frameTick)
    }

    private fun drawableForPose(pose: String): Int = when (pose) {
        "happy" -> R.drawable.eno_bear_happy
        "listening" -> R.drawable.eno_bear_listening
        "thinking" -> R.drawable.eno_bear_thinking
        "sleepy" -> R.drawable.eno_bear_sleepy
        "celebrating" -> R.drawable.eno_bear_celebrating
        "reading" -> R.drawable.eno_bear_reading
        "exercising" -> R.drawable.eno_bear_exercising
        "encouraging" -> R.drawable.eno_bear_encouraging
        "relaxing" -> R.drawable.eno_bear_relaxing
        "sitting" -> R.drawable.eno_bear_sitting
        "neutral" -> R.drawable.eno_bear_neutral
        else -> R.drawable.eno_bear_waving
    }

    private fun getBitmap(resId: Int): Bitmap? {
        bitmapCache[resId]?.let { return it }
        val opts = BitmapFactory.Options().apply { inScaled = false }
        val bmp = BitmapFactory.decodeResource(resources, resId, opts) ?: return null
        bitmapCache[resId] = bmp
        return bmp
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        val now = SystemClock.uptimeMillis()
        val isPetted = now < pettedUntilMs
        val effectivePose = if (isPetted) "happy" else currentPose
        val bmp = getBitmap(drawableForPose(effectivePose)) ?: return

        val breath = sin(breathPhase).toFloat()
        val scaleY = 1f + breath * 0.025f
        val offsetY = -breath * (h * 0.022f) + gazeOffsetY * (h * 0.02f)
        val offsetX = gazeOffsetX * (w * 0.03f)
        val headTilt = tiltDeg + (if (currentAccent == Accent.CURIOUS) 7f else 0f)

        canvas.save()
        canvas.translate(offsetX, offsetY)
        canvas.rotate(headTilt, w * 0.5f, h * 0.85f)
        canvas.scale(1f, scaleY, w * 0.5f, h)

        val pad = w * 0.06f
        srcRect.set(0, 0, bmp.width, bmp.height)
        dstRect.set(pad, pad, w - pad, h - pad)
        canvas.drawBitmap(bmp, srcRect, dstRect, pixelPaint)

        // Subtle pixel blink overlay
        if (isBlinking) {
            val px = (w - 2 * pad) / 32f
            canvas.drawRect(pad + 10 * px, pad + 12 * px, pad + 13 * px, pad + 14 * px, blinkPaint)
            canvas.drawRect(pad + 19 * px, pad + 12 * px, pad + 22 * px, pad + 14 * px, blinkPaint)
        }
        canvas.restore()

        // Personality accent (matching ENO's expression guide)
        val accent = if (isPetted) currentAccent else if (currentAccent == Accent.PETTED) Accent.NONE else currentAccent
        val symbol = when (accent) {
            Accent.PETTED -> "♥"
            Accent.WAKING -> "!"
            Accent.CURIOUS -> "?"
            Accent.THINKING -> "••"
            Accent.HAPPY -> "✦"
            Accent.SLEEPY -> "z"
            Accent.NONE -> null
        }
        if (symbol != null) {
            badgePaint.color = if (accent == Accent.PETTED) {
                Color.parseColor("#E88CA5")
            } else {
                Color.parseColor("#E5B84E")
            }
            badgePaint.textSize = (w * 0.24f).coerceIn(18f, 40f)
            canvas.drawText(symbol, w - 2f, badgePaint.textSize * 0.88f, badgePaint)
        }
    }
}
