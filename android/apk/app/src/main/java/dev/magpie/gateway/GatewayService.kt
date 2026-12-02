package dev.magpie.gateway

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.os.Build
import android.os.IBinder
import java.io.File
import java.io.IOException

/**
 * 常驻网关服务。
 *
 * 干的事：
 *  1. 把打包进来的 Go 二进制（jniLibs/arm64-v8a/libmagpie.so）复制到
 *     filesDir/bin/magpie 并给执行位 —— 直接从 nativeLibraryDir 执行在某些
 *     ROM 上会因 noexec 挂载失败，复制一份是唯一稳的路径。
 *  2. 带 MAGPIE_DNS_SERVERS 启动 `magpie serve --web=...`。
 *     Android 没有 /etc/resolv.conf，Go 的纯解析器读到空就退到
 *     127.0.0.1:53 并让所有域名解析失败；这里把系统当前网络的 DNS
 *     逐条传进去，二进制的 android 构建会用它覆盖 net.DefaultResolver。
 *  3. 进程退出就按退避重启，日志写文件，供界面直接读。
 */
class GatewayService : Service() {

    companion object {
        const val CHANNEL_ID = "magpie_gateway"
        const val NOTIF_ID = 1001
        const val WEB_PORT = 3430
        const val GATEWAY_PORT = 3425

        /**
         * 网页登录口令。网关只监听 127.0.0.1，这个 key 挡的是同机其他
         * 应用直接读接口，不是挡网络。改动此处即可换口令，界面会跟着走。
         */
        const val WEB_KEY = "magpie-local-gateway-key-0001"

        @Volatile var running = false
            private set

        @Volatile var lastError: String? = null

        @Volatile var gatewayUp = false
            private set

        fun webUrl(): String = "http://127.0.0.1:$WEB_PORT/?k=$WEB_KEY"

        fun start(ctx: Context) {
            val i = Intent(ctx, GatewayService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ctx.startForegroundService(i)
            } else {
                ctx.startService(i)
            }
        }

        fun stop(ctx: Context) {
            ctx.stopService(Intent(ctx, GatewayService::class.java))
        }
    }

    private var worker: Thread? = null
    private var proc: Process? = null

    @Volatile private var stopping = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startForeground(NOTIF_ID, buildNotification("正在启动…"))
        if (worker == null) {
            stopping = false
            worker = Thread({ loop() }, "magpie-supervisor").apply {
                isDaemon = true
                start()
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        stopping = true
        proc?.let { runCatching { it.destroy() } }
        worker?.let { runCatching { it.join(3000) } }
        proc?.let { runCatching { it.destroyForcibly() } }
        worker = null
        running = false
        gatewayUp = false
        super.onDestroy()
    }

    // ---------------------------------------------------------------- 主循环

    private fun loop() {
        var backoff = 1000L
        while (!stopping) {
            try {
                val bin = ensureBinary()
                if (bin == null) {
                    lastError = "二进制缺失：安装包里没有 arm64 的 libmagpie.so"
                    notify("启动失败：缺少二进制")
                    sleep(10_000)
                    continue
                }

                val pb = ProcessBuilder(
                    bin.absolutePath,
                    "serve",
                    "--web=127.0.0.1:$WEB_PORT"
                )
                pb.directory(filesDir)
                pb.redirectErrorStream(true)
                val env = pb.environment()
                env["HOME"] = filesDir.absolutePath
                env["TMPDIR"] = cacheDir.absolutePath
                env["MAGPIE_WEB_KEY"] = WEB_KEY
                val dns = collectDnsServers()
                if (dns.isNotEmpty()) env["MAGPIE_DNS_SERVERS"] = dns

                val p = pb.start()
                proc = p
                running = true
                lastError = null
                notify("网关运行中 · 127.0.0.1:$GATEWAY_PORT")

                val code = pumpLogsAndWait(p)

                running = false
                gatewayUp = false
                proc = null
                if (stopping) break

                lastError = "网关进程退出（code=$code），${backoff / 1000}s 后重启"
                notify("已退出，正在重启…")
                sleep(backoff)
                backoff = (backoff * 2).coerceAtMost(30_000L)
            } catch (e: Throwable) {
                running = false
                gatewayUp = false
                proc = null
                if (stopping) break
                lastError = "启动异常：${e.message ?: e.javaClass.simpleName}"
                notify("启动异常，正在重试…")
                sleep(backoff)
                backoff = (backoff * 2).coerceAtMost(30_000L)
            }
        }
    }

    /** 把子进程输出写进日志文件，同时探测端口就绪；返回退出码。 */
    private fun pumpLogsAndWait(p: Process): Int {
        val log = File(filesDir, "magpie.log")
        rotateIfBig(log)
        val portProbe = Thread({
            gatewayUp = waitForPort(GATEWAY_PORT, 20_000)
        }, "magpie-port-probe").apply { isDaemon = true; start() }

        try {
            log.appendText("\n===== ${stamp()} 启动 =====\n")
            p.inputStream.bufferedReader().useLines { lines ->
                lines.forEach { line ->
                    runCatching { log.appendText(line + "\n") }
                }
            }
        } catch (_: Throwable) {
            // 进程被杀时读流会抛，属于正常收尾
        }
        runCatching { portProbe.join(1000) }
        return runCatching { p.waitFor() }.getOrDefault(-1)
    }

    // ------------------------------------------------------------ 二进制准备

    private fun ensureBinary(): File? {
        val dir = File(filesDir, "bin").apply { mkdirs() }
        val dest = File(dir, "magpie")

        val src = File(applicationInfo.nativeLibraryDir, "libmagpie.so")
        if (!src.exists()) return null

        // 大小一致就认为已就位，避免每次开机都搬 93MB
        if (!dest.exists() || dest.length() != src.length()) {
            val tmp = File(dir, "magpie.tmp")
            runCatching { tmp.delete() }
            src.inputStream().use { input ->
                tmp.outputStream().use { output -> input.copyTo(output, 1 shl 16) }
            }
            if (dest.exists()) runCatching { dest.delete() }
            if (!tmp.renameTo(dest)) {
                tmp.copyTo(dest, overwrite = true)
                runCatching { tmp.delete() }
            }
        }
        dest.setReadable(true, true)
        dest.setWritable(true, true)
        dest.setExecutable(true, false)
        return dest
    }

    // ------------------------------------------------------------------- DNS

    /**
     * 收集当前所有网络（含 VPN）的 DNS，物理网在前时先试它。
     * VPN 开着时 Clash 的 fake-ip 也在列表里，谁先答上就用谁 ——
     * 全部失败才轮到末尾两个公共 DNS 兜底。
     */
    private fun collectDnsServers(): String {
        val out = LinkedHashSet<String>()
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val active = cm.activeNetwork
            if (active != null) {
                cm.getLinkProperties(active)?.dnsServers?.forEach { a ->
                    a.hostAddress?.let { if (it.isNotBlank()) out.add(it) }
                }
            }
            @Suppress("DEPRECATION")
            for (n in cm.allNetworks) {
                cm.getLinkProperties(n)?.dnsServers?.forEach { a ->
                    a.hostAddress?.let { if (it.isNotBlank()) out.add(it) }
                }
            }
        } catch (_: Throwable) {
            // 取不到就交给二进制自己的兜底
        }
        out.add("223.5.5.5")
        out.add("119.29.29.29")
        return out.joinToString(",")
    }

    // ------------------------------------------------------------- 工具方法

    private fun waitForPort(port: Int, timeoutMs: Long): Boolean {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline && !stopping) {
            try {
                java.net.Socket().use { s ->
                    s.connect(java.net.InetSocketAddress("127.0.0.1", port), 300)
                    return true
                }
            } catch (_: IOException) {
                sleep(250)
            }
        }
        return false
    }

    private fun rotateIfBig(f: File) {
        if (f.exists() && f.length() > 2L * 1024 * 1024) {
            runCatching { File(filesDir, "magpie.log.1").delete() }
            runCatching { f.renameTo(File(filesDir, "magpie.log.1")) }
        }
    }

    private fun stamp(): String =
        java.text.SimpleDateFormat("MM-dd HH:mm:ss", java.util.Locale.US)
            .format(java.util.Date())

    private fun sleep(ms: Long) {
        try {
            Thread.sleep(ms)
        } catch (_: InterruptedException) {
        }
    }

    // -------------------------------------------------------------- 通知

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = NotificationChannel(
                CHANNEL_ID,
                getString(R.string.notif_channel),
                NotificationManager.IMPORTANCE_LOW
            )
            ch.setShowBadge(false)
            val nm = getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(ch)
        }
    }

    private fun buildNotification(text: String): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return b
            .setContentTitle(getString(R.string.app_name))
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_upload_done)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    private fun notify(text: String) {
        runCatching {
            val nm = getSystemService(NotificationManager::class.java)
            nm.notify(NOTIF_ID, buildNotification(text))
        }
    }
}
