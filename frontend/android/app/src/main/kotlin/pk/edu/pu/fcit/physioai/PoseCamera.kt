package pk.edu.pu.fcit.physioai

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.util.Size
import android.view.Surface
import android.view.View
import android.view.WindowManager
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.google.mediapipe.framework.image.BitmapImageBuilder
import com.google.mediapipe.tasks.components.containers.NormalizedLandmark
import com.google.mediapipe.tasks.core.BaseOptions
import com.google.mediapipe.tasks.core.Delegate
import com.google.mediapipe.tasks.vision.core.RunningMode
import com.google.mediapipe.tasks.vision.poselandmarker.PoseLandmarker
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The camera and pose tracking on Android (SCRUM-169, SCRUM-170): what
 * web/pose_bridge.js is in the browser, with the same pose model and the same
 * numbers for each frame.
 *
 * Everything runs on the phone. The picture is shown to the patient and
 * handed to MediaPipe Pose Landmarker; only the 33 landmarks and the
 * picture's average brightness are passed on to the app. No picture is
 * stored or sent anywhere.
 *
 * The Dart side is lib/features/session/pose/pose_source_android.dart.
 */
class PoseCamera(
    private val activity: FlutterActivity,
    messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE),
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    companion object {
        const val VIEW_TYPE = "physioai/camera"
        const val PERMISSION_REQUEST = 7301
        private const val TAG = "PhysioAI pose"
        private const val MODEL = "pose_landmarker_lite.task"
        private const val LANDMARKS = 33

        // Brightness is cheap to estimate but not free: once every few
        // frames is enough.
        private const val BRIGHTNESS_EVERY = 6L

        // After this many failures in a row the tracker is built again.
        private const val FAILURES_BEFORE_REBUILD = 15

        // The camera hands over a picture about every 33 ms, a little early
        // or late. Without this much leeway a frame that is 1 ms early would
        // be dropped and the next one come 33 ms late.
        private const val GAP_LEEWAY_MS = 8.0
    }

    private val methods = MethodChannel(messenger, "physioai/pose")
    private val events = EventChannel(messenger, "physioai/pose/frames")
    private val main = Handler(Looper.getMainLooper())

    // Camera pictures and the tracker belong to this one thread.
    private val worker = Executors.newSingleThreadExecutor()

    // --- used on the main thread only ---
    private var sink: EventChannel.EventSink? = null
    private var starting: MethodChannel.Result? = null
    private var provider: ProcessCameraProvider? = null
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var screen: PreviewView? = null

    // --- read by the worker thread ---

    // Goes up with every start and stop, so a start that was overtaken by a
    // stop (the screen was left while the camera was still opening), and
    // pictures still arriving after a stop, are recognised and dropped.
    @Volatile private var generation = 0
    @Volatile private var mirrored = true
    @Volatile private var modeLevel = 0
    @Volatile private var detectWidth = 0
    @Volatile private var minGapMs = 0.0
    private val delivering = AtomicBoolean(false)

    // --- used on the worker thread only ---
    private var landmarker: PoseLandmarker? = null
    private var failures = 0
    private var frameCount = 0L
    private var brightness = 0f
    private var startedAt = 0L
    private var lastHandledAt = 0L
    private var lastTrackerTime = 0L
    private val probe = IntArray(32 * 24)

    private val displays =
        activity.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
    private val turned = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit
        override fun onDisplayRemoved(displayId: Int) = Unit
        override fun onDisplayChanged(displayId: Int) = followRotation()
    }

    init {
        methods.setMethodCallHandler(this)
        events.setStreamHandler(this)
        displays.registerDisplayListener(turned, main)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> start(result)
            "stop" -> {
                stop()
                result.success(null)
            }
            "setMode" -> {
                modeLevel = call.argument<Int>("level") ?: 0
                detectWidth = call.argument<Int>("detectWidth") ?: 0
                minGapMs = call.argument<Double>("minGapMs") ?: 0.0
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    // ---------------------------------------------------------------- start

    private fun start(result: MethodChannel.Result) {
        stop()
        starting = result
        if (!activity.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) {
            finishStart("no_camera")
        } else if (allowed()) {
            open()
        } else {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.CAMERA),
                PERMISSION_REQUEST,
            )
        }
    }

    private fun allowed() =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED

    /** The patient has answered Android's question about the camera. */
    fun permissionAnswered() {
        if (starting == null) return
        if (allowed()) open() else finishStart("permission_denied")
    }

    private fun open() {
        val mine = generation
        onWorker {
            // The pose model first: with no tracker there is no session.
            try {
                if (landmarker == null) landmarker = createLandmarker()
            } catch (error: Throwable) {
                Log.e(TAG, "the pose tracker could not be started", error)
                main.post { if (mine == generation) fail() }
                return@onWorker
            }
            frameCount = 0
            failures = 0
            lastHandledAt = 0
            startedAt = SystemClock.uptimeMillis()
            main.post { if (mine == generation) openCamera(mine) }
        }
    }

    private fun openCamera(mine: Int) {
        val coming = ProcessCameraProvider.getInstance(activity)
        coming.addListener({
            if (mine != generation) return@addListener
            try {
                bind(coming.get(), mine)
            } catch (error: Exception) {
                Log.e(TAG, "the camera could not be started", error)
                fail()
            }
        }, ContextCompat.getMainExecutor(activity))
    }

    private fun bind(cameras: ProcessCameraProvider, mine: Int) {
        val selector = when {
            cameras.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA) ->
                CameraSelector.DEFAULT_FRONT_CAMERA
            cameras.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA) ->
                CameraSelector.DEFAULT_BACK_CAMERA
            else -> {
                fail("no_camera")
                return
            }
        }
        // Android shows the front camera as a mirror and the back one as is.
        mirrored = selector == CameraSelector.DEFAULT_FRONT_CAMERA
        val rotation = rotation()
        // Both the same shape, so the skeleton lands on the body it is drawn
        // over.
        val shown = Preview.Builder()
            .setTargetRotation(rotation)
            .setResolutionSelector(
                ResolutionSelector.Builder()
                    .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
                    .build(),
            )
            .build()
        val tracked = ImageAnalysis.Builder()
            .setTargetRotation(rotation)
            .setResolutionSelector(
                ResolutionSelector.Builder()
                    .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
                    .setResolutionStrategy(
                        ResolutionStrategy(
                            Size(640, 480),
                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                        ),
                    )
                    .build(),
            )
            // A tracker that falls behind sees the newest picture, not a queue.
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_RGBA_8888)
            .setOutputImageRotationEnabled(true)
            .build()
        tracked.setAnalyzer(worker) { picture -> look(picture, mine) }

        cameras.unbindAll()
        cameras.bindToLifecycle(activity, selector, shown, tracked)
        provider = cameras
        preview = shown
        analysis = tracked
        screen?.let { shown.setSurfaceProvider(it.surfaceProvider) }
        // The patient stands back from the phone and does not touch it; it
        // must not go dark in the middle of a set.
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        // The start is answered by the first picture, which is what shows
        // the picture's shape.
    }

    private fun finishStart(outcome: String, aspect: Double? = null) {
        val waiting = starting ?: return
        starting = null
        waiting.success(mapOf("outcome" to outcome, "aspect" to aspect))
    }

    private fun fail(outcome: String = "failed") {
        finishStart(outcome)
        stop()
    }

    private fun stop() {
        generation += 1
        finishStart("cancelled")
        provider?.unbindAll()
        provider = null
        analysis?.clearAnalyzer()
        analysis = null
        preview = null
        modeLevel = 0
        detectWidth = 0
        minGapMs = 0.0
        activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    fun dispose() {
        stop()
        displays.unregisterDisplayListener(turned)
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        onWorker {
            landmarker?.close()
            landmarker = null
        }
        worker.shutdown()
    }

    /** Runs [work] on the tracker's thread, unless that has already ended. */
    private fun onWorker(work: () -> Unit) {
        try {
            worker.execute(work)
        } catch (ignored: RejectedExecutionException) {
            // The app is closing.
        }
    }

    // -------------------------------------------------------------- turning

    @Suppress("DEPRECATION")
    private fun rotation(): Int =
        activity.windowManager.defaultDisplay?.rotation ?: Surface.ROTATION_0

    /** The phone was turned: the next pictures are the right way up again. */
    private fun followRotation() {
        val now = rotation()
        preview?.targetRotation = now
        analysis?.targetRotation = now
    }

    // ------------------------------------------------------------- tracking

    private fun createLandmarker(): PoseLandmarker {
        val options = PoseLandmarker.PoseLandmarkerOptions.builder()
            .setBaseOptions(
                BaseOptions.builder()
                    .setModelAssetPath(MODEL)
                    // The processor on purpose: it works on every phone, and
                    // some phones' graphics drivers close the whole app.
                    .setDelegate(Delegate.CPU)
                    .build(),
            )
            .setRunningMode(RunningMode.VIDEO)
            .setNumPoses(1)
            .build()
        return PoseLandmarker.createFromOptions(activity.applicationContext, options)
    }

    /** Takes one camera picture, already turned the right way up. */
    private fun look(picture: ImageProxy, mine: Int) {
        try {
            if (mine != generation) return
            val now = SystemClock.uptimeMillis()
            if (lastHandledAt != 0L && now - lastHandledAt < minGapMs - GAP_LEEWAY_MS) return
            lastHandledAt = now
            handle(picture.toBitmap(), now, mine)
        } catch (error: Throwable) {
            // One bad picture must never stop the tracking for the session.
            Log.e(TAG, "a camera picture could not be handled", error)
        } finally {
            // Also hands the camera's memory back for the next picture.
            picture.close()
        }
    }

    private fun handle(bitmap: Bitmap, now: Long, mine: Int) {
        if (frameCount++ % BRIGHTNESS_EVERY == 0L) brightness = brightnessOf(bitmap)
        val level = modeLevel
        val before = SystemClock.elapsedRealtimeNanos()
        val body = detect(bitmap, now)
        val detectMs = (SystemClock.elapsedRealtimeNanos() - before) / 1_000_000f

        // The same numbers in the same order as web/pose_bridge.js:
        // brightness, time, [x, y, visibility] x 33 when someone was found,
        // then how long detection took and the mode it ran in.
        val found = body != null && body.size >= LANDMARKS
        val packed = FloatArray((if (found) 2 + LANDMARKS * 3 else 2) + 2)
        packed[0] = brightness
        // Since the start, not since the phone was switched on: this is a
        // small enough number to stay exact to the millisecond.
        packed[1] = (now - startedAt).toFloat()
        if (found) {
            for (i in 0 until LANDMARKS) {
                val point = body!![i]
                // The picture is shown mirrored, so its left edge is the
                // camera's right.
                packed[2 + i * 3] = if (mirrored) 1 - point.x() else point.x()
                packed[3 + i * 3] = point.y()
                packed[4 + i * 3] = point.visibility().orElse(0f)
            }
        }
        packed[packed.size - 2] = detectMs
        packed[packed.size - 1] = level.toFloat()
        deliver(packed, bitmap.width.toDouble() / bitmap.height, mine)
    }

    private fun deliver(packed: FloatArray, aspect: Double, mine: Int) {
        // While the app is still busy with the last frame, this one is
        // dropped rather than queued behind it.
        if (!delivering.compareAndSet(false, true)) return
        main.post {
            delivering.set(false)
            if (mine == generation) {
                finishStart("ok", aspect)
                sink?.success(listOf(packed, aspect))
            }
        }
    }

    private fun detect(bitmap: Bitmap, now: Long): List<NormalizedLandmark>? {
        val tracker = landmarker ?: return null
        // The tracker insists that time only ever goes forward.
        lastTrackerTime = max(lastTrackerTime + 1, now)
        return try {
            val seen = tracker.detectForVideo(
                BitmapImageBuilder(sizedForTracker(bitmap)).build(),
                lastTrackerTime,
            )
            failures = 0
            seen.landmarks().firstOrNull()
        } catch (error: RuntimeException) {
            failures += 1
            Log.e(TAG, "pose detection failed", error)
            if (failures >= FAILURES_BEFORE_REBUILD) rebuild()
            null
        }
    }

    private fun rebuild() {
        failures = 0
        try {
            landmarker?.close()
        } catch (error: RuntimeException) {
            Log.w(TAG, "the old tracker did not close", error)
        }
        landmarker = null
        try {
            landmarker = createLandmarker()
        } catch (error: RuntimeException) {
            Log.e(TAG, "the pose tracker could not be started again", error)
        }
    }

    /** What the tracker looks at: the picture, or a smaller copy (SCRUM-344). */
    private fun sizedForTracker(bitmap: Bitmap): Bitmap {
        val wanted = detectWidth
        if (wanted <= 0) return bitmap
        // The limit is for the longer side, so a phone held upright gets the
        // same amount of picture as one on its side.
        val scale = min(1f, wanted.toFloat() / max(bitmap.width, bitmap.height))
        if (scale == 1f) return bitmap
        return Bitmap.createScaledBitmap(
            bitmap,
            max(1, (bitmap.width * scale).roundToInt()),
            max(1, (bitmap.height * scale).roundToInt()),
            true,
        )
    }

    /** The picture's average brightness, 0 (black) to 1 (white). */
    private fun brightnessOf(bitmap: Bitmap): Float {
        val small = Bitmap.createScaledBitmap(bitmap, 32, 24, true)
        small.getPixels(probe, 0, 32, 0, 0, 32, 24)
        var total = 0.0
        for (pixel in probe) {
            total += 0.2126 * (pixel shr 16 and 0xFF) +
                0.7152 * (pixel shr 8 and 0xFF) +
                0.0722 * (pixel and 0xFF)
        }
        return (total / probe.size / 255).toFloat()
    }

    // -------------------------------------------------------------- picture

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        CameraPicture(context)

    /** The camera's picture inside the app's own screen. */
    private inner class CameraPicture(context: Context) : PlatformView {
        private val shown = PreviewView(context).apply {
            // Drawn like any other view, so the skeleton can go on top.
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
            scaleType = PreviewView.ScaleType.FILL_CENTER
        }

        init {
            screen = shown
            preview?.setSurfaceProvider(shown.surfaceProvider)
        }

        override fun getView(): View = shown

        override fun dispose() {
            // A newer picture may already have taken over.
            if (screen !== shown) return
            screen = null
            preview?.setSurfaceProvider(null)
        }
    }
}
