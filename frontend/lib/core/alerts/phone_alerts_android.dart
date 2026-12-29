import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'desktop_alerts.dart';

/// Notifications in the phone's own list: android/.../PhoneAlerts.kt, the
/// native twin of web/alert_bridge.js.
class AndroidAlerts implements DesktopAlerts {
  AndroidAlerts() {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'opened') await _followLink();
    });
    _readPermission();
    // It may have been changed in the phone's settings meanwhile.
    AppLifecycleListener(onResume: _readPermission);
  }

  static const channel = MethodChannel('physioai/alerts');

  AlertPermission _permission = AlertPermission.undecided;
  void Function(String? link)? _onOpen;

  /// As last read from the phone: when the app opened, came back to the
  /// front, or asked.
  @override
  AlertPermission get permission => _permission;

  Future<void> _readPermission() => _update('permission');

  Future<void> _update(String method) async {
    try {
      _permission = AlertPermission.fromBrowser(
        await channel.invokeMethod<String>(method) ?? '',
      );
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
  }

  @override
  Future<AlertPermission> request() async {
    await _update('request');
    return _permission;
  }

  @override
  void show({
    required String id,
    required String title,
    required String body,
    String? link,
  }) => channel.invokeMethod<void>('show', {
    'id': id,
    'title': title,
    'body': body,
    'link': link,
  }).ignore();

  @override
  set onOpen(void Function(String? link)? handler) {
    _onOpen = handler;
    // The app may have been opened by tapping a notification, before there
    // was anyone here to be told.
    if (handler != null) _followLink();
  }

  Future<void> _followLink() async {
    final open = _onOpen;
    if (open == null) return;
    try {
      final link = await channel.invokeMethod<String>('takeLink');
      if (link != null) open(link);
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
  }
}
