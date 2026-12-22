package local.eno.eno_mobile

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.view.Gravity
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

/**
 * In-app Xiaomi 2FA verification WebView that shares the exact deviceId cookie with
 * EnoXiaomiCloudClient so that once Xiaomi shows "OK" / verification complete, ENO
 * captures the verified cookies (passToken, cUserId, serviceToken) and finishes sign-in
 * automatically.
 */
class EnoXiaomiVerifyActivity : Activity() {

    companion object {
        const val EXTRA_URL = "verify_url"
        const val EXTRA_DEVICE_ID = "device_id"
        const val EXTRA_COOKIES = "cookies"
        const val RESULT_COOKIES = "result_cookies"
        const val RESULT_VERIFIED = "result_verified"
    }

    private var webView: WebView? = null
    private var finished = false

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val url = intent.getStringExtra(EXTRA_URL).orEmpty()
        val deviceId = intent.getStringExtra(EXTRA_DEVICE_ID).orEmpty()
        val initialCookies = intent.getStringExtra(EXTRA_COOKIES).orEmpty()

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#111413"))
        }

        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(24, 36, 24, 20)
            setBackgroundColor(Color.parseColor("#181D1B"))
        }

        val title = TextView(this).apply {
            text = "Xiaomi 2FA Verification"
            setTextColor(Color.WHITE)
            textSize = 16f
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }

        val doneBtn = Button(this).apply {
            text = "Done · Finish Login"
            setOnClickListener { finishWithCookies(verified = true) }
        }

        bar.addView(title)
        bar.addView(doneBtn)
        root.addView(bar)

        val cm = CookieManager.getInstance()
        cm.setAcceptCookie(true)
        if (deviceId.isNotBlank()) {
            cm.setCookie("https://account.xiaomi.com", "deviceId=$deviceId; Path=/; Domain=.xiaomi.com")
            cm.setCookie("https://account.xiaomi.com", "sdkVersion=3.9; Path=/; Domain=.xiaomi.com")
        }
        if (initialCookies.isNotBlank()) {
            for (pair in initialCookies.split(";")) {
                val p = pair.trim()
                if (p.contains("=")) {
                    cm.setCookie("https://account.xiaomi.com", "$p; Path=/; Domain=.xiaomi.com")
                }
            }
        }
        cm.flush()

        val wv = WebView(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f,
            )
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.databaseEnabled = true
            settings.useWideViewPort = true
            settings.loadWithOverviewMode = true
            cm.setAcceptThirdPartyCookies(this, true)

            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(
                    view: WebView?,
                    request: WebResourceRequest?
                ): Boolean {
                    val nextUrl = request?.url?.toString().orEmpty()
                    if (isCompletionUrl(nextUrl)) {
                        finishWithCookies(verified = true)
                        return true
                    }
                    return false
                }

                override fun onPageFinished(view: WebView?, pageUrl: String?) {
                    super.onPageFinished(view, pageUrl)
                    val u = pageUrl.orEmpty()
                    if (isCompletionUrl(u)) {
                        finishWithCookies(verified = true)
                    }
                }
            }
        }
        webView = wv
        root.addView(wv)
        setContentView(root)

        if (url.startsWith("http://") || url.startsWith("https://")) {
            wv.loadUrl(url)
        } else {
            finishWithCookies(verified = false)
        }
    }

    private fun isCompletionUrl(u: String): Boolean {
        if (u.isBlank()) return false
        return u.contains("hlth.io.mi.com/sts") ||
            u.contains("account.xiaomi.com/pass/serviceLogin") ||
            u.contains("identity/result/check") ||
            u.contains("account.xiaomi.com/fe/service/login/result")
    }

    private fun finishWithCookies(verified: Boolean) {
        if (finished) return
        finished = true
        val cm = CookieManager.getInstance()
        cm.flush()
        val accCookies = cm.getCookie("https://account.xiaomi.com").orEmpty()
        val hlthCookies = cm.getCookie("https://hlth.io.mi.com").orEmpty()
        val combined = listOf(accCookies, hlthCookies)
            .filter { it.isNotBlank() }
            .joinToString("; ")
        val data = Intent().apply {
            putExtra(RESULT_VERIFIED, verified)
            putExtra(RESULT_COOKIES, combined)
        }
        setResult(if (verified) RESULT_OK else RESULT_CANCELED, data)
        finish()
    }

    override fun onDestroy() {
        webView?.destroy()
        webView = null
        super.onDestroy()
    }
}
