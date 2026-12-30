package com.epickle.player

import android.content.Context
import android.graphics.Bitmap
import android.net.ConnectivityManager
import android.net.ProxyInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.annotation.NonNull
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.URI
import java.net.URL
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.json.JSONArray
import org.json.JSONTokener

class MainActivity : FlutterActivity() {
    private val channelProxy = "epickle/system_proxy"
    private val channelBrowser = "epickle/browser_http"
    private val channelPrivacy = "privacy_browser/engine"
    private val channelStripchat = "epickle/stripchat_live_control"

    private val executor = Executors.newCachedThreadPool()
    // Image bursts and page fallbacks must not create an unbounded number
    // of threads or keep the proxy and privacy channels waiting behind them.
    private val browserExecutor = Executors.newFixedThreadPool(6)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val activeTasks = ConcurrentHashMap<String, HttpURLConnection>()
    private val activeRenderRequests = mutableMapOf<String, BrowserRenderRequest>()

    /// Get requests still queued on the executor. If the activity dies before
    /// they start, onDestroy answers them so the Dart side never hangs.
    private val pendingGetReplies = ConcurrentLinkedQueue<MethodChannel.Result>()
    private var stripchatView: StripchatLiveView? = null

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // Dio cannot see Android system proxy; WebView can. Expose it to Dart.
        MethodChannel(messenger, channelProxy).setMethodCallHandler { call, result ->
            when (call.method) {
                "getSystemProxy" -> {
            // ProxySelector.select() can block on PAC evaluation; never run
            // it on the channel (main) thread. The MethodChannel result is
            // thread-safe, so answering from the executor is fine.
            executor.execute {
                try {
                    result.success(readSystemProxy())
                } catch (_: Exception) {
                    result.success(emptyProxy())
                }
            }
        }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, channelBrowser).setMethodCallHandler { call, result ->
            if (browserExecutor.isShutdown) {
                result.error("http_cancelled", "Browser closed", null)
                return@setMethodCallHandler
            }
            val args = call.arguments as? Map<*, *>
            val rawUrl = args?.get("url") as? String
            if (rawUrl.isNullOrBlank()) {
                result.error("bad_args", "url required", null)
                return@setMethodCallHandler
            }
            val headers = (args["headers"] as? Map<*, *>)?.entries?.associate {
                it.key.toString() to it.value.toString()
            } ?: emptyMap()
            val timeoutMs = ((args["timeoutMs"] as? Int) ?: 10000).coerceAtLeast(1)
            when (call.method) {
                "get" -> submitBrowserGet(result, timeoutMs, "http_failed") { remaining ->
                    httpGet(rawUrl, headers, remaining)
                }
                "getBytes" -> {
                    val aesKey = args["aesKeyHex"] as? String
                    val aesIv = args["aesIvHex"] as? String
                    submitBrowserGet(result, timeoutMs, "native_http_failed") { remaining ->
                        httpGetBytes(rawUrl, headers, remaining, aesKey, aesIv)
                    }
                }
                "renderGet" -> {
                    val requestId = UUID.randomUUID().toString()
                    val request = BrowserRenderRequest(
                        activity = this,
                        rawUrl = rawUrl,
                        headers = headers,
                        timeoutMs = timeoutMs,
                    ) { response, errorCode, errorMessage ->
                        activeRenderRequests.remove(requestId)
                        if (response != null) {
                            result.success(response)
                        } else {
                            result.error(
                                errorCode ?: "browser_render_failed",
                                errorMessage ?: "Browser rendering failed",
                                null,
                            )
                        }
                    }
                    activeRenderRequests[requestId] = request
                    request.start()
                }
                else -> result.notImplemented()
            }
        }

        val stripchatCh = MethodChannel(messenger, channelStripchat)
        StripchatSkipBridge.channel = stripchatCh
        stripchatCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "setMuted" -> {
                    val muted = call.arguments as? Boolean ?: true
                    stripchatView?.setMuted(muted)
                    result.success(null)
                }
                "kickPlayback" -> {
                    stripchatView?.kickPlayback()
                    result.success(null)
                }
                "pauseLive" -> {
                    stripchatView?.pauseLive()
                    result.success(null)
                }
                "resumeLive" -> {
                    stripchatView?.resumeLive()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // Prefer highest refresh rate when available (120Hz etc.).
        preferHighRefreshRate()

        MethodChannel(messenger, channelPrivacy).setMethodCallHandler { call, result ->
            when (call.method) {
                "resetOnLaunch" -> {
                    // Never call clearApplicationUserData here: it kills this process.
                    val safe = ReplyOnce(result)
                    executor.execute {
                        try {
                            // History and likes live in Flutter's support directory.
                            val roots = listOf(filesDir, cacheDir, File(applicationInfo.dataDir, "app_flutter"))
                            for (root in roots) {
                                if (!root.exists()) continue
                                val contents = root.listFiles()
                                    ?: throw java.io.IOException("Cannot inspect local data")
                                contents.forEach {
                                    if (it.exists() && !it.deleteRecursively() && it.exists()) {
                                        throw java.io.IOException("Cannot clear local data")
                                    }
                                }
                            }
                            databaseList().forEach { deleteDatabase(it) }
                            mainHandler.post {
                                try {
                                    android.webkit.WebStorage.getInstance().deleteAllData()
                                    val cookies = CookieManager.getInstance()
                                    cookies.removeAllCookies {
                                        // This callback runs after the outer try block.
                                        try {
                                            cookies.flush()
                                            safe.success(null)
                                        } catch (_: Exception) {
                                            safe.error("reset_failed", "网页数据清理失败", null)
                                        }
                                    }
                                } catch (_: Exception) {
                                    safe.error("reset_failed", "网页数据清理失败", null)
                                }
                            }
                        } catch (_: Exception) {
                            mainHandler.post { safe.error("reset_failed", "本地数据清理失败", null) }
                        }
                    }
                }
                "nuclearWipe" -> {
                    cancelBrowserRequests()
                    // The OS stops this app and clears its own sandbox. Keep
                    // the manual fallback for devices that reject the request.
                    val accepted = try {
                        val manager = getSystemService(Context.ACTIVITY_SERVICE) as android.app.ActivityManager
                        manager.clearApplicationUserData()
                    } catch (_: Exception) { false }
                    if (accepted) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    // Recursive deletes over app_webview/cache/files plus a
                    // synchronous prefs commit can take seconds on slow
                    // storage — never block the platform (main) thread.
                    val safe = ReplyOnce(result)
                    executor.execute {
                        try {
                            wipeEverything()
                        } catch (_: Exception) {}
                        mainHandler.post { safe.success(null) }
                    }
                }
                "clearLaunchCache" -> {
                    // 与 iOS 的 clearLaunchCache 对齐:只清 WebView/缓存类
                    // 目录,保留 Cookies、Local Storage 与 shared_prefs。
                    // Dart 侧启动清理此前在 Android 一直收到
                    // notImplemented,WebView 缓存的启动清理静默失效。
                    val safe = ReplyOnce(result)
                    executor.execute {
                        try {
                            val webview = File(dataDir, "app_webview")
                            webview.listFiles()?.forEach { f ->
                                val name = f.name.lowercase()
                                if (name == "cache" ||
                                    name == "http cache" ||
                                    name == "code cache" ||
                                    name == "service worker" ||
                                    name == "grshadercache" ||
                                    name == "shadercache" ||
                                    name == "crashpad"
                                ) {
                                    try {
                                        f.deleteRecursively()
                                    } catch (_: Exception) {}
                                }
                            }
                            cacheDir.listFiles()?.forEach { f ->
                                try {
                                    f.deleteRecursively()
                                } catch (_: Exception) {}
                            }
                        } catch (_: Exception) {}
                        mainHandler.post { safe.success(null) }
                    }
                }
                "exitApp" -> {
                    result.success(null)
                    mainHandler.postDelayed({ finishAffinity() }, 200)
                }
                else -> result.notImplemented()
            }
        }

        flutterEngine.platformViewsController.registry.registerViewFactory(
            "epickle/stripchat_live",
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
                    // Point control channel at newest instance (Flutter disposes the old one).
                    stripchatView = null
                    val params = (args as? Map<*, *>)
                    val url = params?.get("url") as? String ?: "https://stripchat.com/"
                    val muted = params?.get("muted") as? Boolean ?: true
                    val stripchatMode = params?.get("stripchatMode") as? Boolean ?: true
                    var created: StripchatLiveView? = null
                    val playbackId = (params?.get("playbackId") as? Number)?.toInt() ?: viewId
                    val view = StripchatLiveView(context, url, muted, stripchatMode, playbackId) {
                        // Release the strong Activity-side reference once
                        // Flutter disposes the view; otherwise the destroyed
                        // view (and its WebView) is pinned until the
                        // activity dies. Identity check: a stale instance
                        // disposed late must not drop the NEWEST view's ref.
                        if (stripchatView === created) stripchatView = null
                    }
                    created = view
                    stripchatView = view
                    return view
                }
            }
        )
    }

    private fun preferHighRefreshRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            val display = windowManager.defaultDisplay
            val modes = display.supportedModes ?: return
            val best = modes.maxByOrNull { it.refreshRate } ?: return
            if (best.refreshRate < 59f) return
            val lp = window.attributes
            lp.preferredDisplayModeId = best.modeId
            window.attributes = lp
        } catch (_: Exception) {}
    }

    // ---------- System proxy (for Dio; WebView already follows it) ----------

    private fun emptyProxy(): Map<String, Any?> = mapOf(
        "host" to null, "port" to null, "type" to null, "source" to "none"
    )

    private fun readSystemProxy(): Map<String, Any?> {
        // 1) JVM props (rare on Android apps)
        val hostProp = System.getProperty("http.proxyHost")
            ?: System.getProperty("https.proxyHost")
        val portProp = System.getProperty("http.proxyPort")
            ?: System.getProperty("https.proxyPort")
        if (!hostProp.isNullOrBlank() && !portProp.isNullOrBlank()) {
            val port = portProp.toIntOrNull()
            if (port != null && port in 1..65535) {
                return mapOf(
                    "host" to hostProp, "port" to port,
                    "type" to "http", "source" to "system_property"
                )
            }
        }

        // 2) ConnectivityManager.defaultProxy (Clash/V2Ray 系统代理)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                val cm = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
                val proxy: ProxyInfo? = cm.defaultProxy
                if (proxy != null) {
                    val h = proxy.host
                    val p = proxy.port
                    if (!h.isNullOrBlank() && p in 1..65535) {
                        return mapOf(
                            "host" to h, "port" to p,
                            "type" to "http", "source" to "connectivity"
                        )
                    }
                }
            } catch (_: Exception) {}
        }

        // 3) ProxySelector fallback
        try {
            val list = ProxySelector.getDefault()?.select(URI("https://www.google.com"))
            if (list != null) {
                for (px in list) {
                    if (px.type() == Proxy.Type.HTTP || px.type() == Proxy.Type.SOCKS) {
                        val addr = px.address() as? InetSocketAddress ?: continue
                        val h = addr.hostString ?: continue
                        val p = addr.port
                        if (p in 1..65535) {
                            val t = if (px.type() == Proxy.Type.SOCKS) "socks5" else "http"
                            return mapOf(
                                "host" to h, "port" to p,
                                "type" to t, "source" to "proxy_selector"
                            )
                        }
                    }
                }
            }
        } catch (_: Exception) {}

        return emptyProxy()
    }

    // ---------- HTTP GET ----------

    private fun submitBrowserGet(
        result: MethodChannel.Result,
        timeoutMs: Int,
        errorCode: String,
        fetch: (Int) -> Any
    ) {
        val safe = ReplyOnce(result)
        val deadline = android.os.SystemClock.elapsedRealtime() + timeoutMs
        pendingGetReplies.add(safe)
        browserExecutor.execute {
            pendingGetReplies.remove(safe)
            val remaining = deadline - android.os.SystemClock.elapsedRealtime()
            if (remaining <= 0 || browserExecutor.isShutdown) {
                mainHandler.post { safe.error(errorCode, "Request expired", null) }
                return@execute
            }
            try {
                val payload = fetch(remaining.toInt())
                mainHandler.post { safe.success(payload) }
            } catch (_: Exception) {
                mainHandler.post { safe.error(errorCode, "Request failed", null) }
            }
        }
    }

    // This channel serves pages and covers only. A server accidentally
    // returning an entire video must not fill the application's heap.
    private fun readBrowserBody(input: java.io.InputStream): ByteArray = input.use { stream ->
        val maxBytes = 16 * 1024 * 1024
        val buffer = ByteArray(16 * 1024)
        val output = java.io.ByteArrayOutputStream()
        while (true) {
            val count = stream.read(buffer)
            if (count < 0) break
            if (output.size() + count > maxBytes) throw java.io.IOException("Response too large")
            output.write(buffer, 0, count)
        }
        output.toByteArray()
    }

    private fun httpGet(
        rawUrl: String, headers: Map<String, String>, timeoutMs: Int
    ): Map<String, Any?> {
        val id = UUID.randomUUID().toString()
        var conn: HttpURLConnection? = null
        try {
            val url = URL(rawUrl)
            conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = timeoutMs
                readTimeout = timeoutMs
                instanceFollowRedirects = true
                for ((k, v) in headers) setRequestProperty(k, v)
                if (headers.keys.none { it.equals("Cookie", ignoreCase = true) }) {
                    CookieManager.getInstance().getCookie(rawUrl)?.let {
                        setRequestProperty("Cookie", it)
                    }
                }
            }
            activeTasks[id] = conn
            if (browserExecutor.isShutdown) throw java.io.IOException("Browser closed")
            conn.connect()
            val code = conn.responseCode
            val stream = if (code >= 400) conn.errorStream else conn.inputStream
            val body = stream?.let { readBrowserBody(it).toString(Charsets.UTF_8) } ?: ""
            if (browserExecutor.isShutdown) throw java.io.IOException("Browser closed")
            val cookieManager = CookieManager.getInstance()
            conn.headerFields.entries
                .filter { it.key?.equals("Set-Cookie", ignoreCase = true) == true }
                .flatMap { it.value.orEmpty() }
                .forEach { cookieManager.setCookie(conn.url.toString(), it) }
            val cookies = parseCookieHeader(cookieManager.getCookie(conn.url.toString()))
            mainHandler.post {
                try {
                    cookieManager.flush()
                } catch (_: Exception) {}
            }
            return mapOf(
                "statusCode" to code,
                "body" to body,
                "finalUrl" to conn.url.toString(),
                "cookies" to cookies
            )
        } catch (e: Exception) {
            return mapOf(
                "statusCode" to 0,
                "body" to "",
                "finalUrl" to rawUrl,
                "cookies" to emptyMap<String, String>()
            )
        } finally {
            activeTasks.remove(id)
            conn?.disconnect()
        }
    }

    // ---------- Binary GET (covers/CDN images; mirrors iOS getBytes) ----------

    /// GET returning raw bytes. When [aesKey] and [aesIv] are 16-byte ASCII
    /// strings the body is decrypted (AES-128-CBC, no padding) before being
    /// returned — HuangGuo "images" are ciphertext until decrypted.
    private fun httpGetBytes(
        rawUrl: String,
        headers: Map<String, String>,
        timeoutMs: Int,
        aesKey: String?,
        aesIv: String?,
    ): ByteArray {
        val id = UUID.randomUUID().toString()
        var conn: HttpURLConnection? = null
        try {
            val url = URL(rawUrl)
            conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = timeoutMs
                readTimeout = timeoutMs
                instanceFollowRedirects = true
                for ((k, v) in headers) setRequestProperty(k, v)
                if (headers.keys.none { it.equals("Cookie", ignoreCase = true) }) {
                    CookieManager.getInstance().getCookie(rawUrl)?.let {
                        setRequestProperty("Cookie", it)
                    }
                }
            }
            activeTasks[id] = conn
            if (browserExecutor.isShutdown) throw java.io.IOException("Browser closed")
            conn.connect()
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IllegalStateException("HTTP $code")
            }
            val body = readBrowserBody(conn.inputStream)
            if (body.isEmpty()) return body
            val keyBytes = aesKey?.toByteArray(Charsets.UTF_8)
            val ivBytes = aesIv?.toByteArray(Charsets.UTF_8)
            if (keyBytes != null && ivBytes != null &&
                keyBytes.size == 16 && ivBytes.size == 16
            ) {
                return aesDecryptCbcNoPadding(body, keyBytes, ivBytes)
                    ?: throw IllegalStateException(
                        "Image decoding failed"
                    )
            }
            return body
        } finally {
            activeTasks.remove(id)
            conn?.disconnect()
        }
    }

    private fun aesDecryptCbcNoPadding(
        data: ByteArray,
        key: ByteArray,
        iv: ByteArray,
    ): ByteArray? {
        try {
            if (data.isEmpty() || data.size % 16 != 0) return null
            val cipher = Cipher.getInstance("AES/CBC/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
            return cipher.doFinal(data)
        } catch (_: Exception) {
            return null
        }
    }

    // ---------- Privacy Wipe ----------

    private fun wipeEverything() {
        try {
            CookieManager.getInstance().removeAllCookies(null)
            CookieManager.getInstance().flush()
        } catch (_: Exception) {}
        // Clear the live instance too. A later preferences commit must not
        // recreate the old values after deleting the XML files.
        try {
            getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .edit().clear().commit()
        } catch (_: Exception) {}
        val dataDir = applicationInfo.dataDir
        File(dataDir, "app_webview").deleteRecursively()
        File(dataDir, "cache").deleteRecursively()
        File(dataDir, "files").deleteRecursively()
        File(dataDir, "shared_prefs").listFiles()?.forEach { it.delete() }
        cacheDir.deleteRecursively()
        databaseList().forEach { deleteDatabase(it) }
        File(dataDir, "app_flutter").deleteRecursively()
        File(dataDir, "no_backup").deleteRecursively()
    }

    private fun cancelBrowserRequests() {
        browserExecutor.shutdownNow()
        activeRenderRequests.values.toList().forEach { it.cancel() }
        activeRenderRequests.clear()
        activeTasks.values.forEach { try { it.disconnect() } catch (_: Exception) {} }
        activeTasks.clear()
        // Queued-but-unstarted get/getBytes tasks would never run after
        // shutdownNow — answer them so the Dart side cannot hang forever.
        while (true) {
            val pending = pendingGetReplies.poll() ?: break
            mainHandler.post {
                try {
                    pending.error("http_failed", "Activity destroyed", null)
                } catch (_: Exception) {}
            }
        }
    }

    override fun onDestroy() {
        cancelBrowserRequests()
        executor.shutdownNow()
        super.onDestroy()
    }
}

/// Guarantees the platform-channel reply fires at most once, no matter how
/// many teardown paths race to answer the same call.
private class ReplyOnce(private val origin: MethodChannel.Result) : MethodChannel.Result {
    private val done = AtomicBoolean(false)
    private fun once(block: () -> Unit) {
        if (done.compareAndSet(false, true)) block()
    }

    override fun success(result: Any?) = once { origin.success(result) }
    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) =
        once { origin.error(errorCode, errorMessage, errorDetails) }

    override fun notImplemented() = once { origin.notImplemented() }
}

private fun parseCookieHeader(header: String?): Map<String, String> {
    if (header.isNullOrBlank()) return emptyMap()
    return header.split(';').mapNotNull { part ->
        val index = part.indexOf('=')
        if (index <= 0) return@mapNotNull null
        val name = part.substring(0, index).trim()
        if (name.isEmpty()) return@mapNotNull null
        name to part.substring(index + 1).trim()
    }.toMap()
}

private class BrowserRenderRequest(
    private val activity: MainActivity,
    private val rawUrl: String,
    private val headers: Map<String, String>,
    timeoutMs: Int,
    private val completion: (Map<String, Any?>?, String?, String?) -> Unit,
) {
    private val handler = Handler(Looper.getMainLooper())
    private val deadlineMs = System.currentTimeMillis() + timeoutMs.coerceAtLeast(1000)
    private var webView: WebView? = null
    private var completed = false
    private var statusCode = 200
    private val timeout = Runnable {
        finishError("browser_render_timeout", "Browser rendering timed out")
    }

    fun start() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            handler.post { start() }
            return
        }
        if (completed || activity.isFinishing || activity.isDestroyed) {
            finishError("browser_render_cancelled", "Activity is unavailable")
            return
        }

        val view = WebView(activity)
        webView = view
        view.alpha = 0.01f
        view.isClickable = false
        view.settings.javaScriptEnabled = true
        view.settings.domStorageEnabled = true
        headers.entries.firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
            ?.value?.let { view.settings.userAgentString = it }
        view.webViewClient = object : WebViewClient() {
            override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
                statusCode = 200
            }

            override fun onReceivedHttpError(
                view: WebView?,
                request: WebResourceRequest?,
                errorResponse: WebResourceResponse?,
            ) {
                if (request?.isForMainFrame == true) {
                    statusCode = errorResponse?.statusCode ?: statusCode
                }
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: WebResourceError?,
            ) {
                if (request?.isForMainFrame == true) {
                    finishError(
                        "browser_render_failed",
                        error?.description?.toString() ?: "Page load failed",
                    )
                }
            }

            @Deprecated("Deprecated in Java")
            override fun onReceivedError(
                view: WebView?, errorCode: Int, description: String?, failingUrl: String?,
            ) {
                // The deprecated overload also fires for subresource/ad errors;
                // only a failure of the main document itself should abort the
                // render (matches the modern main-frame-gated overload).
                val current = view?.url
                if (current == null || failingUrl == null || current == failingUrl) {
                    finishError(
                        "browser_render_failed",
                        description ?: "Page load failed ($errorCode)",
                    )
                }
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                handler.postDelayed({ collectHtml() }, 800)
            }
        }

        val container = activity.window.decorView as? ViewGroup
        container?.addView(view, ViewGroup.LayoutParams(2, 2))
        val requestHeaders = headers.filterKeys {
            !it.equals("User-Agent", ignoreCase = true)
        }
        view.loadUrl(rawUrl, requestHeaders)
        handler.postDelayed(timeout, (deadlineMs - System.currentTimeMillis()).coerceAtLeast(1000))
    }

    fun cancel() {
        finishError("browser_render_cancelled", "Browser rendering cancelled")
    }

    private fun collectHtml() {
        val view = webView ?: return
        if (completed) return
        val script = """
            (() => JSON.stringify({
              html: document.documentElement ? document.documentElement.outerHTML : '',
              resources: Array.from(new Set([
                ...performance.getEntriesByType('resource').map(entry => entry.name),
                ...Array.from(document.querySelectorAll('video, source, iframe'))
                  .flatMap(node => [node.src, node.currentSrc]).filter(Boolean)
              ])).slice(0, 400),
              href: location.href
            }))()
        """.trimIndent()
        view.evaluateJavascript(script) { encoded ->
            if (completed) return@evaluateJavascript
            try {
                val jsonText = JSONTokener(encoded).nextValue() as? String
                    ?: throw IllegalStateException("Missing rendered document")
                val rendered = org.json.JSONObject(jsonText)
                var html = rendered.optString("html")
                val resources = rendered.optJSONArray("resources") ?: JSONArray()
                if (resources.length() > 0) {
                    val tags = buildString {
                        append("\n<!-- Android WebView resource URLs -->\n")
                        for (index in 0 until resources.length()) {
                            val safe = resources.optString(index)
                                .replace("\"", "%22")
                                .replace("<", "%3C")
                            append("<source src=\"").append(safe).append("\">\n")
                        }
                    }
                    html += tags
                }
                val lower = html.lowercase()
                val challengePending = lower.contains("just a moment") ||
                    lower.contains("cf-chl-") ||
                    lower.contains("checking your browser") ||
                    lower.contains("challenge-platform")
                if (challengePending && deadlineMs - System.currentTimeMillis() > 1200) {
                    handler.postDelayed({ collectHtml() }, 1000)
                    return@evaluateJavascript
                }
                val finalUrl = rendered.optString("href").ifBlank { view.url ?: rawUrl }
                finish(
                    mapOf(
                        "statusCode" to statusCode,
                        "body" to html,
                        "finalUrl" to finalUrl,
                        "cookies" to parseCookieHeader(
                            CookieManager.getInstance().getCookie(finalUrl),
                        ),
                    ),
                )
            } catch (error: Exception) {
                finishError(
                    "browser_render_javascript",
                    error.message ?: "Unable to collect rendered document",
                )
            }
        }
    }

    private fun finish(response: Map<String, Any?>) {
        if (completed) return
        completed = true
        cleanup()
        completion(response, null, null)
    }

    private fun finishError(code: String, message: String) {
        if (completed) return
        completed = true
        cleanup()
        completion(null, code, message)
    }

    private fun cleanup() {
        handler.removeCallbacks(timeout)
        webView?.let { view ->
            view.stopLoading()
            view.webViewClient = WebViewClient()
            (view.parent as? ViewGroup)?.removeView(view)
            view.destroy()
        }
        webView = null
    }
}

// ---------- Stripchat Live WebView (aligned with iOS loading UX) ----------

class StripchatLiveView(
    private val context: Context,
    private val roomUrl: String,
    private var muted: Boolean,
    private val isStripchat: Boolean,
    private val playbackId: Int,
    private val onDisposed: (() -> Unit)? = null
) : PlatformView {
    private val root = android.widget.FrameLayout(context)
    private val webView: WebView = WebView(context)
    private val handler = Handler(Looper.getMainLooper())
    private var videoRevealed = false
    private var disposed = false
    private var loadingStartedAt = 0L
    private var pageLoadedAt = 0L
    private var probeCount = 0
    private var failed = false
    private var probeInFlight = false
    private var errorRetries = 0
    private var livePaused = false
    // 连接超时自动切换只发一次的标记（每次房间加载随视图重建归零）。
    private var skipNotified = false
    private val tapDetector = GestureDetector(
        context,
        object : GestureDetector.SimpleOnGestureListener() {
            override fun onSingleTapConfirmed(e: MotionEvent): Boolean {
                toggleLivePlayback()
                return true
            }
        }
    )

    private val statusTick = object : Runnable {
        override fun run() {
            if (disposed || failed || videoRevealed || !isStripchat) return
            val elapsed = ((System.currentTimeMillis() - loadingStartedAt) / 1000).toInt()
            // 连接计时走到 6 秒仍未出画：不再等待提示，通知 Flutter 自动切
            // 下一个直播间（与跳过按钮同一 'skip' 通道；只发一次，若 Dart
            // 已切页，本平台视图随之销毁）。offline/私密/群组仍由
            // installVideoFocus 在 DOM 就绪后即时判出并走 onLiveFailed。
            if (elapsed >= 6 && !skipNotified) {
                skipNotified = true
                StripchatSkipBridge.channel?.invokeMethod("skip", playbackId)
            }
            if (elapsed >= 20) {
                showFailure("连接超时，请检查网络或换主播")
                return
            }
            if (pageLoadedAt > 0 &&
                System.currentTimeMillis() - pageLoadedAt >= 10_000
            ) {
                showFailure("未能捕获直播画面，主播可能离线或已下播，请上滑切换")
                return
            }
            handler.postDelayed(this, 1000)
        }
    }

    // During startup only, check for decodable video without rescanning the
    // entire room or collecting network statistics. Run the original room
    // validation on first focus, once a second and when a frame arrives.
    private val focusTick = object : Runnable {
        override fun run() {
            if (disposed || videoRevealed || failed) return
            if (!livePaused && !probeInFlight) {
                if (isStripchat && probeCount % 6 == 0) {
                    installVideoFocus()
                } else {
                    probeFrame()
                }
                probeCount++
            }
            if (isStripchat || probeCount < 60) {
                handler.postDelayed(this, if (isStripchat) 160L else 500L)
            }
        }
    }

    private fun probeFrame() {
        probeInFlight = true
        try {
            webView.evaluateJavascript(
                "Array.from(document.querySelectorAll('video')).some(v => " +
                    "v.readyState >= 2 && v.videoWidth > 0 && !v.paused && !v.ended)"
            ) { ready ->
                probeInFlight = false
                if (disposed || failed || videoRevealed || livePaused || ready != "true") return@evaluateJavascript
                if (isStripchat) installVideoFocus() else revealVideo()
            }
        } catch (_: Exception) {
            probeInFlight = false
        }
    }

    private fun startProbing() {
        if (disposed || videoRevealed || failed) return
        if (pageLoadedAt == 0L) pageLoadedAt = System.currentTimeMillis()
        probeCount = 0
        handler.removeCallbacks(focusTick)
        handler.post(focusTick)
    }

    init {
        root.setBackgroundColor(0xFF000000.toInt())
        root.layoutParams = android.widget.FrameLayout.LayoutParams(
            android.view.ViewGroup.LayoutParams.MATCH_PARENT,
            android.view.ViewGroup.LayoutParams.MATCH_PARENT
        )
        webView.layoutParams = android.widget.FrameLayout.LayoutParams(
            android.view.ViewGroup.LayoutParams.MATCH_PARENT,
            android.view.ViewGroup.LayoutParams.MATCH_PARENT
        )
        webView.setOnTouchListener { _, event ->
            if (!isStripchat || disposed) return@setOnTouchListener false
            tapDetector.onTouchEvent(event)
            true
        }
        setupWebView()
        // Flutter holds the cached cover over the WebView until a real frame.
        root.addView(webView)
        loadRoom(resetClock = true)
    }

    private fun setupWebView() {
        try {
            webView.settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                mediaPlaybackRequiresUserGesture = false
                // 直播房间只需要 <video> 和 JSON 数据；列表缩略图/封面图会
                // 争抢带宽并把 DOM 就绪往后拖，关掉后主文档更快过半、video
                // 捕获更早启动。
                loadsImagesAutomatically = false
                loadWithOverviewMode = true
                useWideViewPort = true
                mixedContentMode = android.webkit.WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                cacheMode = android.webkit.WebSettings.LOAD_DEFAULT
                // Avoid hardware decoder thrash on weak networks.
                // setLayerType software is too slow; keep hardware with crash guards.
            }
            webView.setBackgroundColor(0xFF000000.toInt())
            webView.isVerticalScrollBarEnabled = false
            webView.isHorizontalScrollBarEnabled = false
            CookieManager.getInstance().setAcceptCookie(true)
            CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true)
            webView.webChromeClient = object : android.webkit.WebChromeClient() {
                override fun onProgressChanged(view: WebView?, newProgress: Int) {
                    if (newProgress >= 35 && pageLoadedAt == 0L) startProbing()
                }
            }
            webView.webViewClient = object : WebViewClient() {
                override fun onPageFinished(v: WebView?, url: String?) {
                    if (url != "about:blank") startProbing()
                }

                override fun shouldOverrideUrlLoading(
                    v: WebView?, request: WebResourceRequest?
                ): Boolean {
                    if (!isStripchat || request == null) return false
                    // 主框架与 iframe 同一 host 白名单(与 iOS 一致):挡广告/
                    // 弹窗域,放过站方自己的播放 iframe。此前 iframe 一律
                    // 取消,会把直播画面所在的播放 iframe 一并杀掉。
                    val host = request.url.host?.lowercase() ?: return true
                    val allowed = host == "stripchat.com" ||
                        host.endsWith(".stripchat.com") ||
                        host.contains("stripchat") ||
                        host.contains("doppiocdn") ||
                        host.contains("stripcdn")
                    return !allowed
                }

                override fun onReceivedError(
                    v: WebView?, request: WebResourceRequest?,
                    error: android.webkit.WebResourceError?
                ) {
                    if (disposed || request?.isForMainFrame != true || !isStripchat) return
                    if (videoRevealed) return
                    // One soft retry, then fail UI — never loop forever (crash risk).
                    if (errorRetries < 1) {
                        errorRetries++
                        handler.postDelayed({
                            if (!disposed && !videoRevealed) loadRoom(resetClock = false)
                        }, 1500)
                    } else {
                        showFailure("网络连接失败，请检查网络后重试")
                    }
                }

                override fun onReceivedHttpError(
                    view: WebView?,
                    request: WebResourceRequest?,
                    errorResponse: android.webkit.WebResourceResponse?
                ) {
                    if (disposed || request?.isForMainFrame != true || !isStripchat) return
                    if (videoRevealed) return
                    val code = errorResponse?.statusCode ?: 0
                    if (code == 403 || code == 404 || code >= 500) {
                        showFailure("房间不可用 ($code)")
                    }
                }
            }
        } catch (_: Exception) {
            showFailure("直播组件初始化失败")
        }
    }

    private fun showFailure(message: String, playbackEnded: Boolean = false) {
        if (disposed || !isStripchat || failed || (videoRevealed && !playbackEnded)) return
        failed = true
        handler.removeCallbacks(statusTick)
        handler.removeCallbacks(focusTick)
        // Keep WebView hidden so site chrome never flashes on failure.
        webView.alpha = 0f
        try {
            webView.stopLoading()
            webView.loadUrl("about:blank")
        } catch (_: Exception) {}
        // 失败原因推给 Dart：重试/跳过按钮由 Flutter 渲染（原生浮层被
        // IgnorePointer 挡住收不到点击）。
        try {
            StripchatSkipBridge.channel?.invokeMethod(
                "onLiveFailed", mapOf("id" to playbackId, "message" to message)
            )
        } catch (_: Exception) {}
    }

    private fun revealVideo() {
        if (disposed || videoRevealed || failed || livePaused) return
        videoRevealed = true
        handler.removeCallbacks(statusTick)
        handler.removeCallbacks(focusTick)
        StripchatSkipBridge.channel?.invokeMethod("onVideoPlaying", playbackId)
    }

    private fun loadRoom(resetClock: Boolean) {
        if (disposed || failed) return
        try {
            handler.removeCallbacks(focusTick)
            handler.removeCallbacks(statusTick)
            if (isStripchat) {
                if (resetClock) {
                    loadingStartedAt = System.currentTimeMillis()
                    pageLoadedAt = 0L
                    errorRetries = 0
                    probeCount = 0
                }
                livePaused = false
            }
            webView.stopLoading()
            val extraHeaders = hashMapOf<String, String>()
            if (isStripchat) extraHeaders["Referer"] = "https://stripchat.com/"
            webView.loadUrl(roomUrl, extraHeaders)
            if (isStripchat) {
                handler.removeCallbacks(statusTick)
                handler.post(statusTick)
            }
        } catch (e: Exception) {
            showFailure("加载失败：${e.message ?: "unknown"}")
        }
    }

    private fun installVideoFocus() {
        if (disposed || !isStripchat || failed || videoRevealed || livePaused || probeInFlight) return
        val flag = if (muted) "true" else "false"
        // Hide non-video UI + promote largest video (same strategy as iOS).
        // 房间状态早判：initial state 里的 status 非 public（私密/群组/门票
        // 秀）或 offline 时，直播画面永远不会出现——立即失败并给出明确原因，
        // 让用户尽早"跳过"，而不是白等 15~35 秒超时。
        val script = """
            (function(){
              try {
                window.__epickleMuted=$flag;
                var roomStatus=null, roomOffline=false, roomPending=false;
                try {
                  var scripts=document.querySelectorAll('script');
                  for (var i=0;i<scripts.length;i++){
                    var t=scripts[i].textContent||'';
                    // 只认 viewCamBase.model 这个"房间对象"：页面里第一个
                    // isOnline 是主播个人资料状态，实测在线情侣房也会是
                    // false（Cutieecouple00），拿它判下播会误杀正常房间。
                    // 下播/删除房间的真实信号是 model=null（error 给出
                    // deleted/offline）、model.isLive=false 或 model.isOnline=false。
                    var vm=t.match(/"viewCamBase"\s*:\s*\{\s*"model"\s*:\s*(\{[\s\S]*?\}|null)\s*,\s*"broadcastSettings"/);
                    if(!vm) continue;
                    var model=vm[1];
                    if(model==='null'){
                      var em=t.match(/"error"\s*:\s*\{\s*"type"\s*:\s*"([^"]+)"/);
                      if(em && /deleted|offline|not.?found|blocked/i.test(em[1])){
                        roomOffline=true;
                      } else if(/"isRequestCompleted"\s*:\s*true/.test(t)){
                        roomOffline=true;
                      } else {
                        roomPending=true;
                      }
                      break;
                    }
                    var sm=model.match(/"status"\s*:\s*"([a-zA-Z]+)"/);
                    if(sm){roomStatus=sm[1].toLowerCase();}
                    var lm=model.match(/"isLive"\s*:\s*(true|false)/);
                    if(lm && lm[1]==='false'){roomOffline=true;}
                    var om=model.match(/"isOnline"\s*:\s*(true|false)/);
                    if(om && om[1]==='false'){roomOffline=true;}
                    break;
                  }
                } catch(e){}
                if (roomOffline) {
                  window.__epickleRoomStatus='offline';
                  return 'badroom:offline';
                }
                if (roomPending) return false;
                if (roomStatus && roomStatus!=='public') {
                  window.__epickleRoomStatus=roomStatus;
                  return 'badroom:'+roomStatus;
                }
                var viewport=document.querySelector('meta[name="viewport"]');
                if(!viewport){viewport=document.createElement('meta');viewport.name='viewport';document.head.appendChild(viewport)}
                viewport.content='width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover';
                if(!document.getElementById('__epickle_live_style')){
                  var s=document.createElement('style');s.id='__epickle_live_style';
                  s.textContent='html,body{margin:0!important;padding:0!important;width:100%!important;height:100%!important;overflow:hidden!important;background:#000!important}'+
                    'video{position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;object-fit:contain!important;background:#000!important;z-index:2147483647!important;visibility:visible!important}';
                  document.documentElement.appendChild(s);
                }
                var age=Array.from(document.querySelectorAll('button,a')).find(function(n){return /18|enter|agree|continue/i.test((n.textContent||'').trim())});
                if(age && !document.querySelector('video')) try{age.click()}catch(e){}
                var videos=Array.from(document.querySelectorAll('video'));
                if(!videos.length) return false;
                var ranked=videos.map(function(v){
                  var r=v.getBoundingClientRect();
                  var area=Math.max(0,r.width)*Math.max(0,r.height);
                  var active=(v.srcObject||v.currentSrc||v.src)?1e8:0;
                  var ready=v.readyState>=2 && v.videoWidth>0 && !v.ended;
                  var playing=ready && !v.paused;
                  // The room can replace a paused placeholder with a WebRTC
                  // element. Both fill the viewport after focus.
                  var stream=playing && v.srcObject && v.srcObject.active!==false;
                  return {v:v,score:(stream?4e8:0)+(playing?2e8:0)+active+(ready?1e7:0)+area};
                }).sort(function(a,b){return b.score-a.score});
                var video=ranked[0].v;
                var node=video;
                while(node){
                  if(node.dataset.epickleHidden==='1'){
                    node.style.removeProperty('display');
                    node.style.removeProperty('pointer-events');
                    delete node.dataset.epickleHidden;
                  }
                  var parent=node.parentElement;
                  if(parent) Array.from(parent.children).forEach(function(sib){
                    if(sib!==node && sib.dataset.epickleHidden!=='1'){
                      sib.style.setProperty('display','none','important');
                      sib.style.setProperty('pointer-events','none','important');
                      sib.dataset.epickleHidden='1';
                    }
                  });
                  node.style.setProperty('position','fixed','important');
                  node.style.setProperty('inset','0','important');
                  node.style.setProperty('width','100vw','important');
                  node.style.setProperty('height','100vh','important');
                  node.style.setProperty('z-index','2147483647','important');
                  node.style.setProperty('background','#000','important');
                  if(node===document.documentElement) break;
                  node=parent;
                }
                video.setAttribute('playsinline','');
                video.setAttribute('webkit-playsinline','');
                video.controls=false;
                video.muted=$flag;
                video.style.setProperty('object-fit','contain','important');
                window.scrollTo(0,0);
                if(video.paused && !window.__epicklePaused) video.play().catch(function(){});
                return video.readyState >= 2 && video.videoWidth > 0 && !video.paused && !video.ended;
              } catch(e) { return false; }
            })()
        """.trimIndent()
        probeInFlight = true
        try {
            webView.evaluateJavascript(script) { value ->
                probeInFlight = false
                if (disposed || videoRevealed || failed || livePaused) return@evaluateJavascript
                val raw = value?.trim()?.removeSurrounding("\"") ?: ""
                if (raw.startsWith("badroom:")) {
                    // 收费/非公开房间：直播画面永远出不来，明确报因并立刻
                    // 停止轮询（状态会写回 window.__epickleRoomStatus）。
                    handler.removeCallbacks(focusTick)
                    handler.removeCallbacks(statusTick)
                    val reason = raw.removePrefix("badroom:")
                    showFailure(
                        when {
                            reason.contains("private") -> "私密直播，无法观看，请跳过"
                            reason.contains("group") -> "群组/门票直播，无法免费观看，请跳过"
                            reason.contains("offline") -> "主播不在线或已下播，请上滑切换"
                            else -> "房间不可观看（$reason），请跳过"
                        }
                    )
                    return@evaluateJavascript
                }
                if (raw == "true") revealVideo()
            }
        } catch (_: Exception) {
            probeInFlight = false
            // Ignore JS failures on dead WebView.
        }
    }

    fun setMuted(value: Boolean) {
        muted = value
        if (disposed) return
        val flag = if (value) "true" else "false"
        try {
            webView.post {
                if (disposed) return@post
                try {
                    webView.evaluateJavascript(
                        "window.__epickleMuted=$flag;document.querySelectorAll('video').forEach(function(v){v.muted=$flag;if(!v.paused&&$flag===false)v.play().catch(function(){})})"
                    ) { _ -> }
                } catch (_: Exception) {}
            }
        } catch (_: Exception) {}
    }

    /** 看门狗连续"画面播不动"计数（下播/断流信号），3 次即报主播下播。 */
    private var stalledKicks = 0

    /** Soft recover: re-play video elements; if not revealed yet, re-run focus. */
    fun kickPlayback() {
        if (disposed || failed) return
        // 用户已手动暂停：看门狗的 kick 必须是 no-op。此前无守卫，暂停后
        // ≤12 秒必被这里的 v.play() 拉起 —— "已暂停"提示在但画面继续播。
        if (livePaused) return
        try {
            webView.post {
                if (disposed || livePaused) return@post
                try {
                    if (!videoRevealed && isStripchat) {
                        // Still loading — nudge focus / age-gate instead of no-op.
                        installVideoFocus()
                        return@post
                    }
                    webView.evaluateJavascript(
                        """(function(){
                          if(window.__epicklePaused){return 'paused';}
                          var st=null, off=false;
                          try{
                            var scripts=document.querySelectorAll('script');
                            for(var i=0;i<scripts.length;i++){
                              var t=scripts[i].textContent||'';
                              var vm=t.match(/"viewCamBase"\s*:\s*\{\s*"model"\s*:\s*(\{[\s\S]*?\}|null)\s*,\s*"broadcastSettings"/);
                              if(!vm)continue;
                              var md=vm[1];
                              if(md==='null'){off=true;break;}
                              var sm=md.match(/"status"\s*:\s*"([a-zA-Z]+)"/);
                              if(sm){st=sm[1].toLowerCase();}
                              var lm=md.match(/"isLive"\s*:\s*(true|false)/);
                              if(lm&&lm[1]==='false'){off=true;}
                              break;
                            }
                          }catch(e){}
                          if(off){return 'badroom:offline';}
                          if(st&&st!=='public'){return 'badroom:'+st;}
                          var vs=document.querySelectorAll('video');
                          var anyVideo=false; var playing=false;
                          vs.forEach(function(v){
                            anyVideo=true;
                            try{
                              if(v.paused||v.readyState<2||v.ended){
                                v.muted=!!window.__epickleMuted;
                                var p=v.play();
                                if(p&&p.catch)p.catch(function(){});
                              }
                              if(v.readyState>=2 && !v.paused && !v.ended){
                                playing=true;
                                try{ v.currentTime = v.currentTime; }catch(e){}
                              }
                            }catch(e){}
                          });
                          if(!anyVideo){return 'novideo';}
                          return playing?'ok':'stalled';
                        })()"""
                    ) { value ->
                        if (disposed || failed || livePaused) return@evaluateJavascript
                        val raw = value?.trim()?.removeSurrounding("\"") ?: ""
                        when {
                            raw.startsWith("badroom:") -> {
                                stalledKicks = 0
                                val reason = raw.removePrefix("badroom:")
                                showFailure(
                                    when {
                                        reason.contains("offline") -> "主播已下播，请上滑或点击跳过切换下一个"
                                        reason.contains("private") -> "直播已转为私密，无法继续观看，请切换下一个"
                                        reason.contains("group") -> "直播已转为群组/门票直播，请切换下一个"
                                        else -> "直播间已不可观看（$reason），请切换下一个"
                                    }, playbackEnded = true
                                )
                            }
                            raw == "stalled" || raw == "novideo" -> {
                                stalledKicks++
                                if (stalledKicks >= 3) {
                                    stalledKicks = 0
                                    showFailure("主播可能已下播或断流，请切换下一个", playbackEnded = true)
                                }
                            }
                            else -> stalledKicks = 0
                        }
                    }
                } catch (_: Exception) {}
            }
        } catch (_: Exception) {}
    }

    fun pauseLive() {
        if (disposed) return
        livePaused = true
        try {
            // 先执行 JS 暂停，再冻结 WebView：反序（onPause→evaluate）会让
            // JS 队列挂起，暂停命令直到 onResume 才执行，表现为"点了暂停
            // 画面还在播"。回调里再 onPause，确保视频真的停了。
            webView.evaluateJavascript(
                "window.__epicklePaused=true;document.querySelectorAll('video').forEach(function(v){try{v.pause()}catch(e){}});true"
            ) { _ ->
                if (disposed || !livePaused) return@evaluateJavascript
                try { webView.onPause() } catch (_: Exception) {}
            }
        } catch (_: Exception) {}
    }

    fun resumeLive() {
        if (disposed) return
        livePaused = false
        try {
            webView.onResume()
            webView.evaluateJavascript(
                "window.__epicklePaused=false;"
            ) { _ -> }
            kickPlayback()
        } catch (_: Exception) {}
    }

    private fun toggleLivePlayback() {
        if (disposed || !isStripchat) return
        if (livePaused) {
            resumeLive()
        } else {
            pauseLive()
        }
    }

    override fun getView(): android.view.View = root

    override fun dispose() {
        if (disposed) return
        disposed = true
        handler.removeCallbacksAndMessages(null)
        // Let the factory (MainActivity) drop its strong reference.
        onDisposed?.invoke()
        try {
            webView.stopLoading()
            webView.loadUrl("about:blank")
            webView.onPause()
            webView.removeAllViews()
            webView.webChromeClient = null
            webView.webViewClient = WebViewClient()
            handler.post {
                try { webView.destroy() } catch (_: Exception) {}
            }
        } catch (_: Exception) {}
    }
}

/** Native room events are delivered on the shared platform channel. */
object StripchatSkipBridge {
    @Volatile var channel: MethodChannel? = null
}
