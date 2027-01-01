package pk.edu.pu.fcit.physioai

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.View
import android.webkit.ConsoleMessage
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.util.zip.GZIPInputStream
import org.json.JSONObject

/**
 * The 3D figure of the exercise guides on Android. It is drawn by the very
 * file the web app uses (assets/guide/figure.js), in the phone's own web
 * view. That view sees only the files packed in the app: whatever else it
 * asks for is answered here with "not found" and never reaches the internet.
 *
 * The Dart side is lib/features/guide/guide_figure_android.dart.
 */
class GuideFigureFactory(
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    companion object {
        const val VIEW_TYPE = "physioai/guide-figure"
    }

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        GuideFigureView(context, MethodChannel(messenger, "$VIEW_TYPE/$viewId"))
}

private class GuideFigureView(
    private val context: Context,
    private val channel: MethodChannel,
) : PlatformView, MethodChannel.MethodCallHandler {

    private companion object {
        const val TAG = "PhysioAI guide"

        // ".invalid" can never be a real address, and https lets the page
        // use everything a web page may.
        const val HOST = "guide.physioai.invalid"
        const val PAGE = "android_page.html"
        val BACKGROUND = Color.rgb(0x04, 0x07, 0x0b)
        val FILE_NAME = Regex("[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)+")
    }

    private val main = Handler(Looper.getMainLooper())
    private val frame = FrameLayout(context).apply { setBackgroundColor(BACKGROUND) }
    private var web: WebView? = null
    private var closed = false

    // What to show, as JSON for the page, and whether to hold still. Kept
    // here as well, because they may change before the page has loaded.
    @Volatile private var scene = "{}"
    @Volatile private var paused = false

    init {
        channel.setMethodCallHandler(this)
    }

    override fun getView(): View = frame

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> {
                scene = call.argument<String>("scene").orEmpty()
                result.success(null)
                try {
                    start(call.argument<String>("exercise").orEmpty())
                } catch (error: Exception) {
                    // A phone without a web view, or while it is being updated.
                    fail("no web view: ${error.message}")
                }
            }
            "show" -> {
                scene = call.arguments as String
                tell("show(JSON.parse(${JSONObject.quote(scene)}))")
                result.success(null)
            }
            "play" -> {
                paused = call.arguments != true
                tell("play(${!paused})")
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Before the page is ready this does nothing: it asks for both itself. */
    private fun tell(what: String) {
        web?.evaluateJavascript("window.guideFigure && window.guideFigure.$what", null)
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun start(exercise: String) {
        if (closed || web != null) return
        val view = WebView(context)
        web = view
        view.setBackgroundColor(BACKGROUND)
        view.isVerticalScrollBarEnabled = false
        view.isHorizontalScrollBarEnabled = false
        view.settings.apply {
            javaScriptEnabled = true
            allowFileAccess = false
            allowContentAccess = false
        }
        view.addJavascriptInterface(Page(exercise), "GuideHost")
        view.webViewClient = PackedFilesOnly()
        view.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(message: ConsoleMessage): Boolean {
                Log.i(TAG, "${message.message()} (${message.sourceId()}:${message.lineNumber()})")
                return true
            }
        }
        frame.addView(view)
        view.loadUrl("https://$HOST/$PAGE")
    }

    private fun fail(reason: String) {
        Log.w(TAG, "No figure: $reason")
        if (closed) return
        release()
        channel.invokeMethod("failed", reason)
    }

    private fun release() {
        val view = web ?: return
        web = null
        frame.removeView(view)
        view.destroy()
    }

    override fun dispose() {
        closed = true
        channel.setMethodCallHandler(null)
        release()
    }

    /** What the page may ask and say. It is called on a thread of its own. */
    private inner class Page(private val exercise: String) {
        @JavascriptInterface
        fun exercise(): String = exercise

        @JavascriptInterface
        fun scene(): String = this@GuideFigureView.scene

        @JavascriptInterface
        fun paused(): Boolean = this@GuideFigureView.paused

        @JavascriptInterface
        fun ready(moving: Boolean) = say("ready", moving)

        @JavascriptInterface
        fun round(id: String) = say("round", id)

        @JavascriptInterface
        fun failed(reason: String) {
            main.post { fail(reason) }
        }

        private fun say(what: String, value: Any) {
            main.post { if (!closed && web != null) channel.invokeMethod(what, value) }
        }
    }

    private inner class PackedFilesOnly : WebViewClient() {
        // Called on a thread of its own.
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
            val name = request.url.path.orEmpty().removePrefix("/")
            if (request.url.host != HOST || !FILE_NAME.matches(name)) return notFound()
            return try {
                val key = FlutterInjector.instance().flutterLoader()
                    .getLookupKeyForAsset("assets/guide/$name")
                val packed = context.assets.open(key)
                // Unpacked here: an older web view cannot do it by itself.
                val file: InputStream =
                    if (name == "body.bin") GZIPInputStream(packed) else packed
                WebResourceResponse(typeOf(name), "utf-8", file)
            } catch (ignored: IOException) {
                notFound()
            }
        }

        // The page never leads anywhere else.
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true

        // The phone ran out of memory, for example. Without this answer
        // Android would close the whole app.
        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            fail("the web view stopped")
            return true
        }

        private fun typeOf(name: String) = when (name.substringAfterLast('.')) {
            "html" -> "text/html"
            "js" -> "text/javascript"
            else -> "application/octet-stream"
        }

        private fun notFound() = WebResourceResponse(
            "text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)),
        )
    }
}
