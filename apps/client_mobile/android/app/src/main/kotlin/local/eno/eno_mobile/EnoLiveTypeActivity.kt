package local.eno.eno_mobile

import android.app.Activity
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.KeyEvent
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView

/**
 * Ultra-fast native Kotlin bottom typing pill for the Native Live Alert capsule.
 *
 * ColorOS 16 hides RemoteInput actions on PROMOTED_ONGOING Live Alert cards, so
 * tapping "Type" opens this lightweight (<40ms, zero Flutter) obsidian input bar
 * right above the keyboard over your current app without dimming the screen.
 * Hitting Send immediately hands the text to [EnoLiveAlertVoiceService] and closes,
 * so ColorOS brings the Native Live Alert capsule straight back for Thinking -> Speaking!
 */
class EnoLiveTypeActivity : Activity() {

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        window.addFlags(WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL)
        window.setGravity(Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL)
        window.setLayout(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        window.setBackgroundDrawableResource(android.R.color.transparent)
        window.setSoftInputMode(
            WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE or
                WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE,
        )
        setFinishOnTouchOutside(true)

        val outer = FrameLayout(this).apply {
            setPadding(dp(12), dp(8), dp(12), dp(16))
            setOnClickListener { closeCleanly() }
        }
        // Android 15/16 edge-to-edge requires explicit IME + navigation bar inset padding
        // so the typing pill sits cleanly right ABOVE the software keyboard.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            outer.setOnApplyWindowInsetsListener { v, insets ->
                val imeBottom = insets.getInsets(android.view.WindowInsets.Type.ime()).bottom
                val navBottom = insets.getInsets(android.view.WindowInsets.Type.navigationBars()).bottom
                val bottomPad = maxOf(imeBottom, navBottom) + dp(12)
                v.setPadding(dp(12), dp(8), dp(12), bottomPad)
                insets
            }
        }

        val pillBg = GradientDrawable().apply {
            setColor(Color.parseColor("#F50E0D0B"))
            cornerRadius = dp(28).toFloat()
            setStroke(dp(1), Color.parseColor("#4D4230"))
        }

        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = pillBg
            setPadding(dp(12), dp(8), dp(10), dp(8))
            isClickable = true
            elevation = dp(10).toFloat()
        }

        // Crisp ENO pixel bear avatar
        val bearImg = ImageView(this).apply {
            val sz = dp(34)
            layoutParams = LinearLayout.LayoutParams(sz, sz).apply {
                marginEnd = dp(10)
            }
            scaleType = ImageView.ScaleType.FIT_CENTER
            try {
                assets.open("flutter_assets/assets/bear/happy.png").use { stream ->
                    val bmp = BitmapFactory.decodeStream(stream)
                    if (bmp != null) setImageBitmap(bmp)
                }
            } catch (_: Throwable) {}
        }
        bar.addView(bearImg)

        val input = EditText(this).apply {
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            hint = "Ask ENO anything..."
            setHintTextColor(Color.parseColor("#8E877B"))
            setTextColor(Color.parseColor("#F7F3EA"))
            textSize = 15.5f
            background = null
            maxLines = 3
            inputType = InputType.TYPE_CLASS_TEXT or
                InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or
                InputType.TYPE_TEXT_FLAG_AUTO_CORRECT
            imeOptions = EditorInfo.IME_ACTION_SEND
            setPadding(dp(4), dp(6), dp(8), dp(6))
        }
        bar.addView(input)

        val sendBg = GradientDrawable().apply {
            setColor(Color.parseColor("#E5B84E"))
            cornerRadius = dp(20).toFloat()
        }
        val sendBtn = TextView(this).apply {
            text = "Send"
            setTextColor(Color.parseColor("#14110B"))
            textSize = 13.5f
            typeface = android.graphics.Typeface.DEFAULT_BOLD
            background = sendBg
            setPadding(dp(14), dp(8), dp(14), dp(8))
            gravity = Gravity.CENTER
        }
        bar.addView(sendBtn)

        fun submitNow() {
            val text = input.text?.toString()?.trim().orEmpty()
            if (text.isNotEmpty()) {
                EnoLiveAlertVoiceService.submitTypedQuestion(this, text)
            }
            closeCleanly()
        }

        sendBtn.setOnClickListener { submitNow() }
        input.setOnEditorActionListener { _, actionId, event ->
            if (actionId == EditorInfo.IME_ACTION_SEND ||
                (event != null && event.keyCode == KeyEvent.KEYCODE_ENTER && event.action == KeyEvent.ACTION_DOWN)
            ) {
                submitNow()
                true
            } else {
                false
            }
        }

        outer.addView(
            bar,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM,
            ),
        )
        setContentView(outer)

        input.requestFocus()
        input.postDelayed({
            try {
                val imm = getSystemService(InputMethodManager::class.java)
                imm?.showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
            } catch (_: Throwable) {}
        }, 60L)
    }

    private fun closeCleanly() {
        try {
            currentFocus?.let { v ->
                getSystemService(InputMethodManager::class.java)
                    ?.hideSoftInputFromWindow(v.windowToken, 0)
            }
        } catch (_: Throwable) {}
        finish()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }
}
