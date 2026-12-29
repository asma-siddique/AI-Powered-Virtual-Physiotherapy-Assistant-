package pk.edu.pu.fcit.physioai

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.concurrent.Executors

/**
 * Files in and out of the app on Android: saving one the app has made (a PDF
 * report) where the person chooses, and reading a text file they pick. Both
 * go through Android's own file screens, so the app needs no permission to
 * see anything else on the phone.
 *
 * The Dart side is lib/core/files/device_files_android.dart.
 */
class DeviceFiles(private val activity: FlutterActivity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private companion object {
        const val TAG = "PhysioAI files"
        const val SAVE = 7311
        const val PICK = 7312

        // The largest file the app reads into memory.
        const val MAX_PICKED_BYTES = 12 * 1024 * 1024
    }

    private val channel = MethodChannel(messenger, "physioai/files")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var answer: MethodChannel.Result? = null
    private var toSave: ByteArray? = null

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "save" -> {
                val bytes = call.argument<ByteArray>("bytes")
                if (bytes == null) {
                    result.error("failed", "Nothing to save.", null)
                    return
                }
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType(call.argument<String>("mimeType") ?: "application/octet-stream")
                    .putExtra(Intent.EXTRA_TITLE, call.argument<String>("filename"))
                if (ask(intent, SAVE, result)) toSave = bytes
            }
            "pick" -> ask(
                Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    // Phones disagree about what kind of file a .json is, so
                    // every file is offered; the app checks what it reads.
                    .setType("*/*"),
                PICK,
                result,
            )
            else -> result.notImplemented()
        }
    }

    @Suppress("DEPRECATION")
    private fun ask(intent: Intent, code: Int, result: MethodChannel.Result): Boolean {
        if (answer != null) {
            result.error("busy", "Another file screen is already open.", null)
            return false
        }
        return try {
            activity.startActivityForResult(intent, code)
            answer = result
            true
        } catch (ignored: ActivityNotFoundException) {
            result.error("unsupported", "This phone has no file screen.", null)
            false
        }
    }

    /** True when the answer was for one of the screens opened here. */
    fun onActivityResult(code: Int, outcome: Int, data: Intent?): Boolean {
        if (code != SAVE && code != PICK) return false
        val result = answer ?: return true
        val bytes = toSave
        answer = null
        toSave = null
        val chosen = if (outcome == Activity.RESULT_OK) data?.data else null
        if (chosen == null) {
            // Closed without choosing.
            result.success(if (code == SAVE) false else null)
            return true
        }
        worker.execute {
            try {
                val done: Any = if (code == SAVE) save(chosen, bytes) else read(chosen)
                main.post { result.success(done) }
            } catch (error: Exception) {
                Log.e(TAG, "the file could not be handled", error)
                main.post { result.error("failed", error.message, null) }
            }
        }
        return true
    }

    private fun save(to: Uri, bytes: ByteArray?): Boolean {
        val out = activity.contentResolver.openOutputStream(to)
            ?: throw IOException("The chosen place cannot be written to.")
        out.use { it.write(bytes ?: ByteArray(0)) }
        return true
    }

    /** The file's name and text; text null when it is too large to read. */
    private fun read(from: Uri): Map<String, String?> {
        val name = activity.contentResolver
            .query(from, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
            ?: "file"
        val kept = ByteArrayOutputStream()
        val input = activity.contentResolver.openInputStream(from)
            ?: throw IOException("The chosen file cannot be read.")
        input.use {
            val part = ByteArray(64 * 1024)
            while (true) {
                val count = it.read(part)
                if (count < 0) break
                kept.write(part, 0, count)
                if (kept.size() > MAX_PICKED_BYTES) {
                    return mapOf("name" to name, "text" to null)
                }
            }
        }
        return mapOf("name" to name, "text" to kept.toString("UTF-8"))
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        worker.shutdown()
        answer = null
        toSave = null
    }
}
