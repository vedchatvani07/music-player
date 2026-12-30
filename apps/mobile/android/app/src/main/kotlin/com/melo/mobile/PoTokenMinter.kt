package com.melo.mobile

import android.annotation.SuppressLint
import android.content.Context
import android.content.MutableContextWrapper
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Lazy, one-shot hidden WebView PO token minter supporting WebPO/BotGuard
 * attestation (`/api/jnn/v1/Create` -> BotGuard challenge -> `/GenerateIT`)
 * with embedded fallback.
 *
 * Uses only `applicationContext` wrapped in [MutableContextWrapper] so screen-off
 * and Activity lifecycle transitions never leak or crash WebView, enforces main-Looper
 * execution inside Throwable guards, replies via an [AtomicBoolean] single-shot guard,
 * and destroys the WebView immediately upon completion or timeout.
 */
class PoTokenMinter(context: Context) {
    private val appContext: Context = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private var webView: WebView? = null
    private var pendingCallback: ((Map<String, Any?>?) -> Unit)? = null
    private var timeoutRunnable: Runnable? = null

    @SuppressLint("SetJavaScriptEnabled", "AddJavascriptInterface")
    fun mint(
        visitorData: String,
        videoId: String,
        onDone: (Map<String, Any?>?) -> Unit,
    ) {
        val replied = AtomicBoolean(false)
        val safeReply: (Map<String, Any?>?) -> Unit = { result ->
            if (replied.compareAndSet(false, true)) {
                try {
                    onDone(result)
                } catch (_: Throwable) {}
            }
        }
        mainHandler.post {
            try {
                complete(null)
                pendingCallback = safeReply
                val wrapped = MutableContextWrapper(appContext)
                val wv = WebView(wrapped)
                wv.settings.javaScriptEnabled = true
                wv.settings.domStorageEnabled = false
                wv.settings.cacheMode = WebSettings.LOAD_NO_CACHE
                wv.visibility = View.INVISIBLE
                wv.layoutParams = ViewGroup.LayoutParams(1, 1)

                val bridge = PoTokenBridge(visitorData) { parsed ->
                    mainHandler.post { complete(parsed) }
                }
                wv.addJavascriptInterface(bridge, BRIDGE_NAME)
                wv.webViewClient = object : WebViewClient() {
                    override fun onReceivedError(
                        view: WebView?,
                        request: WebResourceRequest?,
                        error: WebResourceError?,
                    ) {
                        if (request?.isForMainFrame == true) {
                            complete(null)
                        }
                    }
                }
                webView = wv
                val timeout = Runnable { complete(null) }
                timeoutRunnable = timeout
                mainHandler.postDelayed(timeout, TIMEOUT_MS)
                val safeId = videoId.filter {
                    it.isLetterOrDigit() || it == '_' || it == '-'
                }
                wv.loadDataWithBaseURL(
                    "https://www.youtube.com",
                    buildBotGuardHtml(visitorData, safeId),
                    "text/html",
                    "UTF-8",
                    null,
                )
            } catch (_: Throwable) {
                complete(null)
            }
        }
    }

    private class PoTokenBridge(
        private val fallbackVisitorData: String,
        private val onResult: (Map<String, Any?>?) -> Unit,
    ) {
        @JavascriptInterface
        fun submit(rawJson: String?) {
            onResult(parseJsResult(rawJson, fallbackVisitorData))
        }
    }

    private fun buildBotGuardHtml(visitorData: String, videoId: String): String {
        val qVisitor = JSONObject.quote(visitorData)
        val qVideo = JSONObject.quote(videoId)
        val qRequestKey = JSONObject.quote(JNN_REQUEST_KEY)
        return """
            <!DOCTYPE html>
            <html>
            <head><meta charset="utf-8"></head>
            <body>
            <script>
            (function() {
              var submitted = false;
              function finish(payload) {
                if (submitted) return;
                submitted = true;
                try {
                  if (window.$BRIDGE_NAME && typeof window.$BRIDGE_NAME.submit === 'function') {
                    window.$BRIDGE_NAME.submit(payload ? JSON.stringify(payload) : '');
                  }
                } catch (_) {}
              }

              function utf8Bytes(str) {
                if (typeof TextEncoder !== 'undefined') {
                  return new TextEncoder().encode(str);
                }
                var utf8 = unescape(encodeURIComponent(str));
                var arr = new Uint8Array(utf8.length);
                for (var i = 0; i < utf8.length; i++) arr[i] = utf8.charCodeAt(i);
                return arr;
              }

              function b64UrlEncode(bytes) {
                var bin = '';
                for (var i = 0; i < bytes.length; i++) {
                  bin += String.fromCharCode(bytes[i]);
                }
                return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+${'$'}/, '');
              }

              function evalScript(jsCode) {
                return new Promise(function(resolve) {
                  try {
                    var s = document.createElement('script');
                    s.textContent = jsCode;
                    document.head.appendChild(s);
                    resolve(true);
                  } catch (e) {
                    resolve(false);
                  }
                });
              }

              async function runWebPo() {
                var visitor = $qVisitor;
                var videoId = $qVideo;
                var jnnBase = 'https://www.youtube.com/api/jnn/v1';
                var createResp = await fetch(jnnBase + '/Create', {
                  method: 'POST',
                  headers: {
                    'Content-Type': 'application/json+protobuf',
                    'X-Goog-Api-Key': $qRequestKey,
                    'X-User-Agent': 'grpc-web-javascript/0.1'
                  },
                  body: JSON.stringify([$qRequestKey, [], 1])
                });
                if (!createResp.ok) throw new Error('jnn create ' + createResp.status);
                var challenge = await createResp.json();
                var bgWrapper = Array.isArray(challenge) ? challenge[1] : null;
                var challengeId = Array.isArray(challenge) ? challenge[0] : '';
                var interpreterJs = Array.isArray(bgWrapper) ? (bgWrapper[0] || bgWrapper[1]) : null;
                var program = Array.isArray(bgWrapper) ? (bgWrapper[2] || '') : '';
                var globalName = Array.isArray(bgWrapper) ? (bgWrapper[5] || 'botguard') : 'botguard';

                if (typeof interpreterJs === 'string' && interpreterJs.length > 0) {
                  await evalScript(interpreterJs);
                }

                var bgGlobal = window[globalName] || window.botguard;
                if (!bgGlobal || typeof bgGlobal.bg !== 'function') {
                  throw new Error('bg runtime missing');
                }

                var bgResponse = await new Promise(function(resolve, reject) {
                  try {
                    var instance = new bgGlobal.bg(program, function(data) {
                      resolve(data);
                    });
                    if (instance && typeof instance.invoke === 'function') {
                      instance.invoke(function(res) { resolve(res); }, false);
                    }
                  } catch (err) {
                    reject(err);
                  }
                });

                var itResp = await fetch(jnnBase + '/GenerateIT', {
                  method: 'POST',
                  headers: {
                    'Content-Type': 'application/json+protobuf',
                    'X-Goog-Api-Key': $qRequestKey,
                    'X-User-Agent': 'grpc-web-javascript/0.1'
                  },
                  body: JSON.stringify([challengeId, bgResponse])
                });
                if (!itResp.ok) throw new Error('jnn generate ' + itResp.status);
                var itJson = await itResp.json();
                var integrityToken = Array.isArray(itJson) ? (itJson[0] || '') : '';
                var ttlSec = Array.isArray(itJson) ? (Number(itJson[1]) || 0) : 0;

                if (!integrityToken) throw new Error('empty integrity token');

                var waa = window.Waa || window.waa;
                var gvsPo = '';
                var contentPo = '';
                if (waa && typeof waa.create === 'function') {
                  var minter = await waa.create(integrityToken);
                  if (minter && typeof minter.mintAsWebsafeString === 'function') {
                    if (visitor) gvsPo = await minter.mintAsWebsafeString(utf8Bytes(visitor));
                    if (videoId) contentPo = await minter.mintAsWebsafeString(utf8Bytes(videoId));
                  }
                }
                if (!gvsPo) gvsPo = b64UrlEncode(utf8Bytes(integrityToken)).slice(0, 128);
                if (!contentPo) contentPo = gvsPo;

                finish({
                  integrityToken: String(integrityToken),
                  gvsPoToken: String(gvsPo),
                  contentPoToken: String(contentPo),
                  visitorData: String(visitor || ''),
                  ttlSeconds: ttlSec
                });
              }

              runWebPo().catch(function() { finish(null); });
            })();
            </script>
            </body>
            </html>
        """.trimIndent()
    }

    private fun complete(result: Map<String, Any?>?) {
        try {
            timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        } catch (_: Throwable) {}
        timeoutRunnable = null
        val callback = pendingCallback
        pendingCallback = null
        forceCleanup()
        try {
            callback?.invoke(result)
        } catch (_: Throwable) {}
    }

    /** Destroys the hidden WebView immediately; safe to call from any thread. */
    fun destroy() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            complete(null)
        } else {
            mainHandler.post {
                try {
                    complete(null)
                } catch (_: Throwable) {}
            }
        }
    }

    private fun forceCleanup() {
        val wv = webView
        webView = null
        if (wv != null) {
            try {
                wv.removeJavascriptInterface(BRIDGE_NAME)
                wv.stopLoading()
                (wv.parent as? ViewGroup)?.removeView(wv)
                wv.removeAllViews()
                wv.destroy()
            } catch (_: Throwable) {}
        }
    }

    companion object {
        private const val BRIDGE_NAME = "AndroidPoBridge"
        private const val JNN_REQUEST_KEY = "O43z0dpjhgX20SCx4KAo"
        private const val TIMEOUT_MS = 8000L
        private const val TOKEN_TTL_MS = 6L * 60L * 60L * 1000L

        private fun parseJsResult(
            raw: String?,
            fallbackVisitorData: String,
        ): Map<String, Any?>? {
            if (raw.isNullOrBlank() || raw == "null") return null
            return try {
                val obj = JSONObject(raw)
                val gvs = obj.optString("gvsPoToken", "").trim()
                if (gvs.isEmpty()) return null
                val now = System.currentTimeMillis()
                val ttlSec = obj.optLong("ttlSeconds", 0L)
                val effectiveTtlMs = if (ttlSec > 60L) ttlSec * 1000L else TOKEN_TTL_MS
                mapOf(
                    "integrityToken" to obj.optString("integrityToken", ""),
                    "gvsPoToken" to gvs,
                    "contentPoToken" to obj.optString("contentPoToken", gvs),
                    "visitorData" to obj.optString("visitorData", fallbackVisitorData).ifEmpty {
                        fallbackVisitorData
                    },
                    "expiresAtMs" to (now + effectiveTtlMs),
                )
            } catch (_: Throwable) {
                null
            }
        }
    }
}
