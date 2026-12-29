package local.eno.eno_mobile

import android.animation.ValueAnimator
import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.text.TextUtils
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import android.view.animation.OvershootInterpolator
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.hypot
import kotlin.math.sin

/**
 * Interactive ENO Live Alert Bear Playground with persistent card + pull-down return!
 *
 * - Keeps the expanded Live Alert card visible in place when you tap to pet the bear!
 * - Tap the bear -> pets it right inside its obsidian box (hearts + bounce + rotating line).
 * - Tap & hold and drag the bear -> ONLY THEN does the card retract up into the punch-hole,
 *   leaving ONLY the wiggling ENO bear in your hand across your wallpaper.
 * - Drop the bear elsewhere -> it lands, pops a speech bubble, speaks a rotating cheeky-polite
 *   line ("Oi, I was just doing my job! Let me be in peace."), then flies up to the punch-hole,
 *   PULLS the Live Alert card back down, and hops right back into its obsidian box!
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
    private var cardRetracted = false
    private var returningHome = false

    private fun dp(v: Float): Float = v * resources.displayMetrics.density
    private fun dpInt(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private inner class PixelBearView : View(this) {
        private val bitmaps = mutableMapOf<String, Bitmap>()
        private val pixelPaint = Paint().apply {
            isFilterBitmap = false
            isDither = false
        }
        private val particlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = dp(16f)
            typeface = Typeface.DEFAULT_BOLD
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
            val pad = dpInt(6)
            val dst = Rect(pad, pad + dpInt(4), width - pad, height - pad + dpInt(2))
            canvas.drawBitmap(bmp, Rect(0, 0, bmp.width, bmp.height), dst, pixelPaint)
            if (particle.isNotEmpty()) {
                particlePaint.color = particleColor
                canvas.drawText(particle, width * 0.25f, dp(16f), particlePaint)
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

        // 1. Live Alert Expanded Card (stays visible while petting; retracts ONLY when dragging!)
        val cardBg = GradientDrawable().apply {
            setColor(Color.parseColor("#F21A1A1C"))
            cornerRadius = dp(28f)
            setStroke(dpInt(1), Color.parseColor("#33FFFFFF"))
        }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBg
            setPadding(dpInt(18), dpInt(18), dpInt(18), dpInt(16))
            elevation = dp(10f)
            isClickable = true
        }

        val topRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.TOP
        }

        // Empty obsidian bear slot inside the card — the interactive bear sits right inside it!
        val boxSize = dpInt(56)
        val bearBoxSlot = FrameLayout(this).apply {
            layoutParams = LinearLayout.LayoutParams(boxSize, boxSize).apply {
                topMargin = dpInt(10)
                marginEnd = dpInt(14)
            }
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#0E0D0B"))
                cornerRadius = dp(14f)
                setStroke(dpInt(1), Color.parseColor("#3D3526"))
            }
        }
        topRow.addView(bearBoxSlot)

        val textCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val titleTv = TextView(this).apply {
            text = "eno."
            setTextColor(Color.WHITE)
            textSize = 20f
            typeface = Typeface.DEFAULT_BOLD
        }
        val bodyTv = TextView(this).apply {
            text = EnoLiveAlertManager.getCurrentBody()
            setTextColor(Color.parseColor("#D8D8DC"))
            textSize = 14.5f
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            setPadding(0, dpInt(3), 0, dpInt(4))
        }
        val subTv = TextView(this).apply {
            text = EnoLiveAlertManager.getCurrentSubText(this@EnoLiveBearPlayActivity)
            setTextColor(Color.parseColor("#9A9AA2"))
            textSize = 13.5f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        textCol.addView(titleTv)
        textCol.addView(bodyTv)
        textCol.addView(subTv)
        topRow.addView(textCol)

        val badgeIcon = ImageView(this).apply {
            val sz = dpInt(24)
            layoutParams = LinearLayout.LayoutParams(sz, sz).apply {
                marginStart = dpInt(10)
                topMargin = dpInt(2)
            }
            setImageResource(R.drawable.ic_eno_stat)
        }
        topRow.addView(badgeIcon)
        card.addView(topRow)

        // Bottom 3 action pills matching the ColorOS Live Alert card
        val actionsRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                topMargin = dpInt(16)
            }
        }
        fun makeActionPill(label: String, onClick: () -> Unit): TextView {
            return TextView(this).apply {
                text = label
                setTextColor(Color.WHITE)
                textSize = 14f
                typeface = Typeface.DEFAULT_BOLD
                gravity = Gravity.CENTER
                background = GradientDrawable().apply {
                    setColor(Color.parseColor("#2E2E32"))
                    cornerRadius = dp(20f)
                }
                setPadding(dpInt(8), dpInt(10), dpInt(8), dpInt(10))
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                    marginStart = dpInt(4)
                    marginEnd = dpInt(4)
                }
                setOnClickListener { onClick() }
            }
        }
        actionsRow.addView(makeActionPill("Talk") {
            EnoLiveAlertVoiceService.startListening(this)
            finishNoAnim()
        })
        actionsRow.addView(makeActionPill("Type") {
            startActivity(Intent(this, EnoLiveTypeActivity::class.java))
            finishNoAnim()
        })
        actionsRow.addView(makeActionPill("Hide") {
            EnoLiveAlertManager.dismissCapsuleOnly(this)
            finishNoAnim()
        })
        card.addView(actionsRow)

        val cardTopMargin = dpInt(46)
        val cardSideMargin = dpInt(16)
        val cardLp = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.TOP,
        ).apply {
            topMargin = cardTopMargin
            marginStart = cardSideMargin
            marginEnd = cardSideMargin
        }
        root.addView(card, cardLp)

        // 2. Interactive floating Pixel Bear sitting right on top of `bearBoxSlot`
        val bear = PixelBearView().apply {
            layoutParams = FrameLayout.LayoutParams(boxSize, boxSize)
            elevation = dp(16f)
            pose = "happy"
            particle = "✦"
            particleColor = Color.parseColor("#E5B84E")
        }
        root.addView(bear)

        // 3. Speech bubble (only shown while dragging / dropped outside the card!)
        val bubbleBg = GradientDrawable().apply {
            setColor(Color.parseColor("#F50E0D0B"))
            cornerRadius = dp(18f)
            setStroke(dpInt(1), Color.parseColor("#4D4230"))
        }
        val bubble = TextView(this).apply {
            setTextColor(Color.parseColor("#F7F3EA"))
            textSize = 13.5f
            background = bubbleBg
            setPadding(dpInt(14), dpInt(8), dpInt(14), dpInt(8))
            maxWidth = dpInt(260)
            elevation = dp(18f)
            visibility = View.GONE
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        root.addView(bubble)

        var homeX = dp(34f)
        var homeY = dp(74f)

        fun syncBearToBoxSlot() {
            val slotLoc = IntArray(2)
            val rootLoc = IntArray(2)
            bearBoxSlot.getLocationInWindow(slotLoc)
            root.getLocationInWindow(rootLoc)
            homeX = (slotLoc[0] - rootLoc[0]).toFloat()
            homeY = (slotLoc[1] - rootLoc[1]).toFloat()
            if (!cardRetracted && !returningHome) {
                bear.x = homeX
                bear.y = homeY
            }
        }

        fun positionBubbleNearBear() {
            val screenW = resources.displayMetrics.widthPixels.toFloat()
            val screenH = resources.displayMetrics.heightPixels.toFloat()
            bubble.measure(
                View.MeasureSpec.makeMeasureSpec(dpInt(260), View.MeasureSpec.AT_MOST),
                View.MeasureSpec.makeMeasureSpec(dpInt(120), View.MeasureSpec.AT_MOST),
            )
            val bw = bubble.measuredWidth.toFloat()
            val bh = bubble.measuredHeight.toFloat()
            val targetX = (bear.x + boxSize * 0.5f - bw * 0.5f)
                .coerceIn(dp(14f), (screenW - bw - dp(14f)).coerceAtLeast(dp(14f)))
            val aboveY = bear.y - bh - dp(10f)
            val belowY = bear.y + boxSize + dp(10f)
            bubble.x = targetX
            bubble.y = if (aboveY >= dp(54f)) aboveY else belowY.coerceAtMost(screenH - bh - dp(24f))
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

        fun scheduleAutoClose(delayMs: Long) {
            autoCloseRunnable?.let { handler.removeCallbacks(it) }
            val r = Runnable { finishNoAnim() }
            autoCloseRunnable = r
            handler.postDelayed(r, delayMs)
        }

        fun retractCardIntoPunchHole() {
            if (cardRetracted) return
            cardRetracted = true
            card.pivotX = card.width * 0.5f
            card.pivotY = 0f
            card.animate()
                .translationY(-dp(28f))
                .scaleX(0.36f)
                .scaleY(0.18f)
                .alpha(0f)
                .setDuration(230L)
                .setInterpolator(DecelerateInterpolator())
                .start()
        }

        /**
         * Grand finale: bear hops up to the punch-hole capsule, GRABS & PULLS the
         * Live Alert card back down, and hops straight back inside its obsidian box!
         */
        fun pullCardBackDownAndReturnHome() {
            if (returningHome) return
            returningHome = true
            bubble.animate().alpha(0f).setDuration(160L).withEndAction {
                bubble.visibility = View.GONE
                bubble.alpha = 1f
            }.start()

            val screenW = resources.displayMetrics.widthPixels.toFloat()
            val topPullX = screenW * 0.5f - boxSize * 0.5f
            val topPullY = dp(18f)

            bear.pose = "waving"
            bear.particle = "▼"
            bear.particleColor = Color.parseColor("#E5B84E")

            // Step 1: Bear zooms up to the top punch-hole capsule to grab it
            bear.animate()
                .x(topPullX)
                .y(topPullY)
                .scaleX(1.05f)
                .scaleY(1.05f)
                .rotation(0f)
                .setDuration(300L)
                .setInterpolator(DecelerateInterpolator())
                .withEndAction {
                    haptic(18L)
                    // Step 2: Bear tugs the Live Alert card down from the punch-hole!
                    card.pivotX = card.width * 0.5f
                    card.pivotY = 0f
                    card.animate()
                        .translationY(0f)
                        .scaleX(1f)
                        .scaleY(1f)
                        .alpha(1f)
                        .setDuration(340L)
                        .setInterpolator(OvershootInterpolator(1.15f))
                        .start()

                    bear.animate()
                        .y(homeY + dp(8f))
                        .setDuration(320L)
                        .setInterpolator(OvershootInterpolator(1.15f))
                        .withEndAction {
                            // Step 3: Bear hops right back into its obsidian box with a cozy bounce!
                            bear.pose = "happy"
                            bear.particle = "✦"
                            bear.animate()
                                .x(homeX)
                                .y(homeY)
                                .scaleX(1.14f)
                                .scaleY(0.86f)
                                .setDuration(220L)
                                .withEndAction {
                                    bear.animate()
                                        .scaleX(1f)
                                        .scaleY(1f)
                                        .setInterpolator(OvershootInterpolator(2.0f))
                                        .setDuration(200L)
                                        .withEndAction {
                                            cardRetracted = false
                                            returningHome = false
                                            // Pause briefly inside its box, then hand back seamlessly to ColorOS Live Alert
                                            scheduleAutoClose(900L)
                                        }
                                        .start()
                                }
                                .start()
                        }
                        .start()
                }
                .start()
        }

        fun triggerPetInPlace() {
            haptic(22L)
            val line = PET_LINES[petIndex % PET_LINES.size]
            petIndex++
            bear.pose = "hearts"
            bear.particle = "♥"
            bear.particleColor = Color.parseColor("#F08A9D")
            bodyTv.text = line

            bear.animate()
                .scaleX(1.18f)
                .scaleY(0.84f)
                .setDuration(105L)
                .withEndAction {
                    bear.animate()
                        .scaleX(1f)
                        .scaleY(1f)
                        .setInterpolator(OvershootInterpolator(2.4f))
                        .setDuration(250L)
                        .start()
                }
                .start()

            EnoLiveAlertVoiceService.speakBearReaction(this, line, pose = "hearts")
            scheduleAutoClose(4200L)
        }

        fun triggerDropOutsideReaction() {
            haptic(35L)
            val line = DROP_LINES[dropIndex % DROP_LINES.size]
            dropIndex++
            bear.pose = "exercising"
            bear.particle = "!"
            bear.particleColor = Color.parseColor("#E5B84E")
            bodyTv.text = line
            bubble.text = line
            bubble.visibility = View.VISIBLE
            positionBubbleNearBear()

            bear.animate()
                .rotation(0f)
                .scaleX(1.22f)
                .scaleY(0.78f)
                .setDuration(120L)
                .withEndAction {
                    bear.animate()
                        .scaleX(1f)
                        .scaleY(1f)
                        .setInterpolator(OvershootInterpolator(2.2f))
                        .setDuration(260L)
                        .start()
                }
                .start()

            EnoLiveAlertVoiceService.speakBearReaction(this, line, pose = "exercising")
            autoCloseRunnable?.let { handler.removeCallbacks(it) }
            val returnTask = Runnable { pullCardBackDownAndReturnHome() }
            autoCloseRunnable = returnTask
            handler.postDelayed(returnTask, 2300L)
        }

        val touchSlop = ViewConfiguration.get(this).scaledTouchSlop.toFloat()
        var downRawX = 0f
        var downRawY = 0f
        var startBearX = 0f
        var startBearY = 0f
        var holdingBear = false
        var draggedOut = false
        var longPressRunnable: Runnable? = null

        bear.setOnTouchListener { _, ev ->
            if (returningHome) return@setOnTouchListener true
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    autoCloseRunnable?.let { handler.removeCallbacks(it) }
                    downRawX = ev.rawX
                    downRawY = ev.rawY
                    startBearX = bear.x
                    startBearY = bear.y
                    holdingBear = false
                    draggedOut = false

                    val lpTask = Runnable {
                        holdingBear = true
                        haptic(28L)
                        bear.pose = "waving"
                        bear.particle = "~"
                        bear.particleColor = Color.parseColor("#E5B84E")
                        bear.animate().scaleX(1.16f).scaleY(1.16f).setDuration(120L).start()
                        wiggleAnimator?.cancel()
                        wiggleAnimator = ValueAnimator.ofFloat(0f, (Math.PI * 2).toFloat()).apply {
                            duration = 400L
                            repeatCount = ValueAnimator.INFINITE
                            addUpdateListener { a ->
                                val v = a.animatedValue as Float
                                bear.rotation = (sin(v.toDouble()) * 11.0).toFloat()
                            }
                            start()
                        }
                    }
                    longPressRunnable = lpTask
                    handler.postDelayed(lpTask, 240L)
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = ev.rawX - downRawX
                    val dy = ev.rawY - downRawY
                    val dist = hypot(dx.toDouble(), dy.toDouble())
                    if (!holdingBear && dist > touchSlop * 2.4) {
                        longPressRunnable?.let { handler.removeCallbacks(it) }
                        longPressRunnable = null
                        holdingBear = true
                        haptic(25L)
                        bear.pose = "waving"
                        bear.particle = "~"
                        bear.particleColor = Color.parseColor("#E5B84E")
                        bear.animate().scaleX(1.18f).scaleY(1.18f).setDuration(110L).start()
                    }
                    if (holdingBear) {
                        if (!draggedOut && dist > dp(22f)) {
                            draggedOut = true
                            // Retract card ONLY once the user actually drags the bear out!
                            retractCardIntoPunchHole()
                            bubble.text = "Whoa — hey! Put me down!"
                            bubble.visibility = View.VISIBLE
                        }
                        val maxX = (resources.displayMetrics.widthPixels - boxSize).toFloat()
                        val maxY = (resources.displayMetrics.heightPixels - boxSize).toFloat()
                        bear.x = (startBearX + dx).coerceIn(0f, maxX)
                        bear.y = (startBearY + dy).coerceIn(dp(24f), maxY)
                        if (draggedOut) positionBubbleNearBear()
                    }
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    longPressRunnable?.let { handler.removeCallbacks(it) }
                    longPressRunnable = null
                    wiggleAnimator?.cancel()
                    wiggleAnimator = null
                    if (draggedOut) {
                        holdingBear = false
                        draggedOut = false
                        triggerDropOutsideReaction()
                    } else {
                        holdingBear = false
                        bear.animate().rotation(0f).scaleX(1f).scaleY(1f).setDuration(130L).start()
                        triggerPetInPlace()
                    }
                    true
                }
                else -> false
            }
        }

        // Tapping outside the card closes cleanly back to the Native Live Alert
        root.setOnClickListener {
            if (!returningHome) finishNoAnim()
        }

        setContentView(root)
        bearBoxSlot.post {
            syncBearToBoxSlot()
            // Immediate welcoming pet reaction on first tap of the Live Alert card!
            triggerPetInPlace()
        }
    }

    private fun finishNoAnim() {
        autoCloseRunnable?.let { handler.removeCallbacks(it) }
        wiggleAnimator?.cancel()
        finish()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }

    override fun onDestroy() {
        autoCloseRunnable?.let { handler.removeCallbacks(it) }
        wiggleAnimator?.cancel()
        super.onDestroy()
    }
}
