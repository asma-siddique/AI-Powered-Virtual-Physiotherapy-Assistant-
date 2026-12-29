import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/alerts/desktop_alerts.dart';
import '../../core/api/api_exception.dart';
import '../../core/device/android_app.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/ui_components.dart';
import '../auth/auth_controller.dart';
import '../shell/page_widgets.dart';
import 'notification_preferences.dart';

/// Which notifications the signed-in person gets, in the app and as device
/// alerts (SCRUM-424). Each switch saves on its own and says how that went;
/// a failed save puts the switch back to what is really stored (SCRUM-425).
class NotificationSettingsPage extends ConsumerStatefulWidget {
  const NotificationSettingsPage({super.key});

  @override
  ConsumerState<NotificationSettingsPage> createState() =>
      _NotificationSettingsPageState();
}

class _NotificationSettingsPageState
    extends ConsumerState<NotificationSettingsPage> {
  /// What the server holds after a save in this visit, by kind.
  final _stored = <String, ChannelChoice>{};

  /// What a switch shows while its save is under way.
  final _pending = <String, ChannelChoice>{};
  final _saved = <String>{};
  final _errors = <String, String>{};

  Future<void> _save(NotificationKind kind, ChannelChoice next) async {
    setState(() {
      _pending[kind.key] = next;
      _saved.remove(kind.key);
      _errors.remove(kind.key);
    });
    try {
      final stored = await ref
          .read(notificationPreferencesRepositoryProvider)
          .save(kind.key, next);
      if (!mounted) return;
      setState(() {
        _stored[kind.key] = stored;
        _pending.remove(kind.key);
        _saved.add(kind.key);
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        // Back to what is really stored.
        _pending.remove(kind.key);
        _errors[kind.key] = 'Not saved: ${error.message}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    if (user == null) return const SizedBox.shrink();
    final kinds = kindsFor(user.account.role);
    final preferences = ref.watch(notificationPreferencesProvider);
    final unavailable =
        preferences.error is ApiException &&
        (preferences.error! as ApiException).statusCode == 404;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageIntro(
          title: 'Notification settings',
          subtitle: 'Choose what you are told about, and where.',
        ),
        const _DeviceAlerts(),
        const SizedBox(height: 16),
        if (unavailable)
          const AppCard(
            child: EmptyState(
              key: Key('preferences-unavailable'),
              icon: Icons.notifications_none_rounded,
              message:
                  'Notification settings are not available yet. Until '
                  'they are, you get every notification.',
            ),
          )
        else
          AsyncSection(
            value: preferences,
            onRetry: () => ref.invalidate(notificationPreferencesProvider),
            builder: (loaded) => AppCard(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (index, kind) in kinds.indexed) ...[
                    if (index > 0) const Divider(height: 1),
                    _KindRow(
                      kind: kind,
                      choice:
                          _pending[kind.key] ??
                          _stored[kind.key] ??
                          loaded[kind.key] ??
                          const ChannelChoice(),
                      saving: _pending.containsKey(kind.key),
                      saved: _saved.contains(kind.key),
                      error: _errors[kind.key],
                      onChanged: (next) => _save(kind, next),
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Whether this device will show alerts, and what to do when it will not.
class _DeviceAlerts extends ConsumerStatefulWidget {
  const _DeviceAlerts();

  @override
  ConsumerState<_DeviceAlerts> createState() => _DeviceAlertsState();
}

class _DeviceAlertsState extends ConsumerState<_DeviceAlerts> {
  bool _asking = false;

  Future<void> _ask() async {
    setState(() => _asking = true);
    await ref.read(desktopAlertsProvider).request();
    if (mounted) setState(() => _asking = false);
  }

  @override
  Widget build(BuildContext context) {
    final permission = ref.watch(desktopAlertsProvider).permission;
    return switch (permission) {
      AlertPermission.granted => const SizedBox.shrink(),
      AlertPermission.denied => InlineBanner(
        key: const Key('push-refused'),
        tone: BannerTone.warning,
        icon: Icons.notifications_off_outlined,
        message: isAndroidApp
            ? 'Your phone is blocking alerts from PhysioAI, so device alerts '
                  'cannot appear. To get them, allow notifications in your phone\'s '
                  'Settings > Apps > PhysioAI, then come back. Everything still '
                  'appears in the app.'
            : 'This browser is blocking alerts from PhysioAI, so device alerts '
                  'cannot appear. To get them, allow notifications for this site '
                  'in your browser\'s settings, then come back. Everything still '
                  'appears in the app.',
      ),
      AlertPermission.undecided => Column(
        key: const Key('push-ask'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InlineBanner(
            tone: BannerTone.info,
            message: isAndroidApp
                ? 'Device alerts need your permission first. Your phone will '
                      'ask you.'
                : 'Device alerts need your permission first. Your browser will '
                      'ask you.',
          ),
          const SizedBox(height: 8),
          SecondaryButton(
            key: const Key('push-allow'),
            label: _asking ? 'Asking…' : 'Allow device alerts',
            icon: Icons.notifications_active_outlined,
            onPressed: _asking ? null : _ask,
          ),
        ],
      ),
      AlertPermission.unsupported => const InlineBanner(
        key: Key('push-unsupported'),
        tone: BannerTone.info,
        message:
            'This device cannot show alerts from the app. Everything still '
            'appears in the app.',
      ),
    };
  }
}

class _KindRow extends StatelessWidget {
  const _KindRow({
    required this.kind,
    required this.choice,
    required this.saving,
    required this.saved,
    required this.error,
    required this.onChanged,
  });

  final NotificationKind kind;
  final ChannelChoice choice;
  final bool saving;
  final bool saved;
  final String? error;
  final ValueChanged<ChannelChoice> onChanged;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final locked = kind.security;
    // Security notices are always on, whatever is stored.
    final shown = locked ? const ChannelChoice() : choice;
    final enabled = !locked && !saving;
    Widget toggle(
      String label,
      String suffix,
      bool value,
      ValueChanged<bool> set,
    ) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Switch(
          key: Key('pref-${kind.key}-$suffix'),
          value: value,
          onChanged: enabled ? set : null,
        ),
        Text(label, style: text.bodyMedium),
      ],
    );
    return Padding(
      key: Key('pref-${kind.key}'),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(kind.title, style: text.titleSmall)),
              if (locked)
                Pill.neutral(
                  'Always on',
                  key: Key('locked-${kind.key}'),
                  icon: Icons.lock_outline_rounded,
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            locked
                ? '${kind.description} Always sent, so you know straight '
                      'away if someone else may be using your account.'
                : kind.description,
            style: text.bodySmall?.copyWith(color: AppColors.textMuted),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 16,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Semantics(
                label: '${kind.title}: in the app',
                child: toggle(
                  'In the app',
                  'in-app',
                  shown.inApp,
                  (v) => onChanged(choice.copyWith(inApp: v)),
                ),
              ),
              Semantics(
                label: '${kind.title}: device alert',
                child: toggle(
                  'Device alert',
                  'push',
                  shown.push,
                  (v) => onChanged(choice.copyWith(push: v)),
                ),
              ),
              if (saving || saved || error != null)
                Text(
                  saving ? 'Saving…' : error ?? 'Saved',
                  key: Key('pref-${kind.key}-status'),
                  style: text.bodySmall?.copyWith(
                    color: error != null
                        ? AppColors.severityRed
                        : AppColors.textMuted,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
