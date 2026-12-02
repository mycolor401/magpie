package dev.magpie.gateway

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/**
 * 外壳只有一屏：启动网关服务，等端口通，然后把 magpie 自己的网页界面
 * 装进 WebView。界面本身全在二进制里，这里不重复实现任何功能。
 */
class MainActivity : Activity() {

    private lateinit var web: WebView
    private lateinit var overlay: LinearLayout
    private lateinit var status: TextView

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val root = FrameLayout(this)

        web = WebView(this).apply {
            layoutParams = FrameLayout.LayoutParams(-1, -1)
            setBackgroundColor(Color.parseColor("#101014"))
            settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                databaseEnabled = true
                useWideViewPort = true
                loadWithOverviewMode = true
                cacheMode = WebSettings.LOAD_DEFAULT
                // 页面和网关同源（都在 127.0.0.1），混合内容不必限制
                mixedContentMode = WebSettings.MIXED_CONTENT_ALWAYS_ALLOW
            }
            setDownloadListener { url, _, _, _, _ ->
                runCatching { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
            }
        }
        root.addView(web)

        overlay = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.parseColor("#101014"))
            layoutParams = FrameLayout.LayoutParams(-1, -1)
        }
        val title = TextView(this).apply {
            text = getString(R.string.app_name)
            setTextColor(Color.WHITE)
            textSize = 20f
        }
        status = TextView(this).apply {
            setTextColor(Color.parseColor("#9AA0A6"))
            textSize = 13f
            gravity = Gravity.CENTER
            setPadding(48, 24, 48, 24)
        }
        val retry = Button(this).apply {
            text = "重试"
            setOnClickListener { connect() }
        }
        overlay.addView(title)
        overlay.addView(status)
        overlay.addView(retry)
        root.addView(overlay)

        setContentView(root)

        web.webViewClient = object : WebViewClient() {
            override fun onPageFinished(view: WebView?, url: String?) {
                overlay.visibility = View.GONE
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: WebResourceError?
            ) {
                // 只关心主文档失败；子资源失败不该挡住界面
                if (request?.isForMainFrame == true) {
                    showOverlay("页面加载失败：" + (error?.description ?: "未知"))
                }
            }
        }

        GatewayService.start(this)
        connect()
    }

    /** 轮询端口，通了再 loadUrl —— 直接加载会在服务还没起来时白屏。 */
    private fun connect() {
        overlay.visibility = View.VISIBLE
        web.visibility = View.INVISIBLE
        status.text = "正在启动网关…"

        Thread({
            val ok = waitPort(GatewayService.WEB_PORT, 25_000)
            runOnUiThread {
                if (ok) {
                    web.visibility = View.VISIBLE
                    web.loadUrl(GatewayService.webUrl())
                } else {
                    showOverlay(
                        "网关没有在 25 秒内就绪。\n" +
                            (GatewayService.lastError ?: "可查看日志：应用目录 / magpie.log")
                    )
                }
            }
        }, "magpie-connect").start()
    }

    private fun showOverlay(msg: String) {
        overlay.visibility = View.VISIBLE
        status.text = msg
    }

    private fun waitPort(port: Int, timeoutMs: Long): Boolean {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            try {
                java.net.Socket().use { s ->
                    s.connect(java.net.InetSocketAddress("127.0.0.1", port), 300)
                    return true
                }
            } catch (_: Exception) {
                try {
                    Thread.sleep(250)
                } catch (_: InterruptedException) {
                    return false
                }
            }
        }
        return false
    }

    override fun onBackPressed() {
        if (web.canGoBack()) {
            web.goBack()
        } else {
            @Suppress("DEPRECATION")
            super.onBackPressed()
        }
    }

    override fun onDestroy() {
        runCatching { web.destroy() }
        super.onDestroy()
    }
}
