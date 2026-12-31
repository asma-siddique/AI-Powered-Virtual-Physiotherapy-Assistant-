package pk.edu.pu.fcit.physioai

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * Connects the app to what it needs from the phone: the camera and pose
 * tracking, the spoken coach, files and notifications. On the web the same
 * four come from the bridges in frontend/web.
 */
class MainActivity : FlutterActivity() {
    private var camera: PoseCamera? = null
    private var coach: SpokenCoach? = null
    private var files: DeviceFiles? = null
    private var alerts: PhoneAlerts? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        camera = PoseCamera(this, messenger).also {
            flutterEngine.platformViewsController.registry
                .registerViewFactory(PoseCamera.VIEW_TYPE, it)
        }
        flutterEngine.platformViewsController.registry
            .registerViewFactory(GuideFigureFactory.VIEW_TYPE, GuideFigureFactory(messenger))
        coach = SpokenCoach(applicationContext, messenger)
        files = DeviceFiles(this, messenger)
        alerts = PhoneAlerts(this, messenger).also { it.opened(intent) }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        camera?.dispose()
        coach?.dispose()
        files?.dispose()
        alerts?.dispose()
        camera = null
        coach = null
        files = null
        alerts = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        when (requestCode) {
            PoseCamera.PERMISSION_REQUEST -> camera?.permissionAnswered()
            PhoneAlerts.PERMISSION_REQUEST -> alerts?.permissionAnswered()
        }
    }

    @Deprecated("Deprecated in Java")
    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (files?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        alerts?.opened(intent)
    }
}
