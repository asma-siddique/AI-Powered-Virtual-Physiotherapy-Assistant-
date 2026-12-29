import '../device/android_app.dart';
import 'desktop_alerts.dart';
import 'phone_alerts_android.dart';

DesktopAlerts createDesktopAlerts() =>
    isAndroidApp ? AndroidAlerts() : _NoAlerts();

/// Neither a browser nor Android: there are no alerts yet.
class _NoAlerts implements DesktopAlerts {
  @override
  AlertPermission get permission => AlertPermission.unsupported;

  @override
  Future<AlertPermission> request() async => AlertPermission.unsupported;

  @override
  void show({
    required String id,
    required String title,
    required String body,
    String? link,
  }) {}

  @override
  set onOpen(void Function(String? link)? handler) {}
}
