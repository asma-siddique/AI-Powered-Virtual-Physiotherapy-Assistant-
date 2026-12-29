import 'android_app_io.dart'
    if (dart.library.js_interop) 'android_app_web.dart'
    as platform;

/// True in the installed Android app; false in a browser (on a phone too), on
/// iOS and in the tests. Only for what differs between them, such as whether
/// it is the browser or the phone that asks about the camera.
bool get isAndroidApp => platform.isAndroidApp;
