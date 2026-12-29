package pk.edu.pu.fcit.physioai

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Notifications in the phone's own list, shown when something new arrives
 * while the app is running. What web/alert_bridge.js is in the browser: they
 * are not push messages, so nothing arrives while the app is closed.
 *
 * The Dart side is lib/core/alerts/phone_alerts_android.dart.
 */
class PhoneAlerts(private val activity: FlutterActivity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    companion object {
        const val PERMISSION_REQUEST = 7302
        private const val CHANNEL = "physioai_updates"
        private const val LINK = "pk.edu.pu.fcit.physioai.LINK"
        private const val ASKED = "alerts_asked"
    }

    private val channel = MethodChannel(messenger, "physioai/alerts")
    private val memory = activity.getSharedPreferences("physioai", Context.MODE_PRIVATE)
    private var asking: MethodChannel.Result? = null

    // Where a tapped notification leads, until the app asks for it.
    private var pendingLink: String? = null

    init {
        channel.setMethodCallHandler(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            activity.getSystemService(NotificationManager::class.java)
                .createNotificationChannel(
                    NotificationChannel(
                        CHANNEL,
                        "Reminders and updates",
                        NotificationManager.IMPORTANCE_DEFAULT,
                    ),
                )
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "permission" -> result.success(permission())
            "request" -> request(result)
            "show" -> {
                show(
                    call.argument<String>("id") ?: "",
                    call.argument<String>("title") ?: "",
                    call.argument<String>("body") ?: "",
                    call.argument<String>("link"),
                )
                result.success(null)
            }
            "takeLink" -> {
                result.success(pendingLink)
                pendingLink = null
            }
            else -> result.notImplemented()
        }
    }

    private fun allowed() = NotificationManagerCompat.from(activity).areNotificationsEnabled()

    /** "granted", "denied" or "default" (can still be asked), as in a browser. */
    private fun permission(): String = when {
        allowed() -> "granted"
        // Before Android 13 there is no question to ask, only a setting.
        Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU -> "denied"
        !memory.getBoolean(ASKED, false) -> "default"
        ActivityCompat.shouldShowRequestPermissionRationale(
            activity,
            Manifest.permission.POST_NOTIFICATIONS,
        ) -> "default"
        else -> "denied"
    }

    private fun request(result: MethodChannel.Result) {
        if (permission() != "default" || asking != null ||
            Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU
        ) {
            result.success(permission())
            return
        }
        asking = result
        memory.edit().putBoolean(ASKED, true).apply()
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            PERMISSION_REQUEST,
        )
    }

    fun permissionAnswered() {
        asking?.success(permission())
        asking = null
    }

    // Asked for in [allowed]; the check is not visible to lint from here.
    @SuppressLint("MissingPermission")
    private fun show(id: String, title: String, body: String, link: String?) {
        if (!allowed()) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.POST_NOTIFICATIONS,
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val open = Intent(activity, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            .putExtra(LINK, link)
        val tapped = PendingIntent.getActivity(
            activity,
            id.hashCode(),
            open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        NotificationManagerCompat.from(activity).notify(
            // The id makes the same notification replace itself rather than
            // appear twice.
            id.hashCode(),
            NotificationCompat.Builder(activity, CHANNEL)
                .setSmallIcon(R.drawable.ic_stat_physioai)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                // Health details stay off a locked screen.
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setContentIntent(tapped)
                .build(),
        )
    }

    /** The app was opened by [intent], perhaps from one of its notifications. */
    fun opened(intent: Intent?) {
        val link = intent?.getStringExtra(LINK) ?: return
        // Read once: turning the phone must not follow the link again.
        intent.removeExtra(LINK)
        // Opened again from the list of recent apps, long after the tap.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        // Only ever a page of this app.
        if (!link.startsWith("/")) return
        pendingLink = link
        channel.invokeMethod("opened", null)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        asking = null
    }
}
