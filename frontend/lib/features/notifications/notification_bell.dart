import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/alerts/desktop_alerts.dart';
import '../../core/api/api_exception.dart';
import '../../core/device/android_app.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../appointments/appointments_repository.dart';
import '../auth/auth_controller.dart';
import '../patient/patient_repository.dart';
import '../physio/physio_repository.dart';
import 'notifications_repository.dart';

/// How long the banner for newly arrived notifications stays (SCRUM-428).
const noticeBannerDuration = Duration(seconds: 6);

/// The server's kind for a patient's session that was paused for safety or
/// scored low (backend app/notifications.py).
const flaggedNoticeKind = 'session_flagged';

/// Where opening [notice] goes. A plan change opens the plan with the
/// exercise changed at that moment marked (SCRUM-429).
String? noticeLink(AppNotification notice) {
  final link = notice.link;
  if (notice.kind != 'plan_updated' || link != '/patient/plan') return link;
  return Uri(
    path: link,
    queryParameters: {'changed_at': notice.createdAt.toUtc().toIso8601String()},
  ).toString();
}

/// Bell with an unread count. Checks for new notifications once a minute, which
/// is how a plan change reaches a patient who already has the app open.
class NotificationBell extends ConsumerStatefulWidget {
  const NotificationBell({super.key});

  @override
  ConsumerState<NotificationBell> createState() => _NotificationBellState();
}

class _NotificationBellState extends ConsumerState<NotificationBell> {
  static const _refreshEvery = Duration(seconds: 60);

  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
      _refreshEvery,
      (_) => ref.invalidate(notificationsProvider),
    );
    // Clicking a desktop alert brings the app forward at what it is about.
    ref.read(desktopAlertsProvider).onOpen = (link) {
      if (link != null && mounted) context.go(link);
    };
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// A brief banner in the app for what has just arrived (SCRUM-428).
  void _banner(List<AppNotification> arrived) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final single = arrived.length == 1 ? arrived.single : null;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: const Key('notice-banner'),
          behavior: SnackBarBehavior.floating,
          duration: noticeBannerDuration,
          // Brief even with its View button; the bell keeps the notice.
          persist: false,
          content: Text(
            single == null
                ? '${arrived.length} new notifications'
                : '${single.title}: ${single.body}',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          action: SnackBarAction(
            key: const Key('notice-banner-open'),
            label: 'View',
            onPressed: () {
              final link = single == null ? null : noticeLink(single);
              if (link != null && mounted) {
                context.go(link);
              } else {
                _open();
              }
            },
          ),
        ),
      );
  }

  Future<void> _open() async {
    ref.invalidate(notificationsProvider);
    final link = await showDialog<String>(
      context: context,
      builder: (context) => const _NotificationsDialog(),
    );
    if (link != null && mounted) context.go(link);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(notificationsProvider, (previous, next) {
      final feed = next.valueOrNull;
      if (feed == null) return;
      // What this person's app already knew about, kept while the app is
      // open and not only while this bell is: the bell is not on screen
      // during a live session, so what arrived then is news afterwards
      // (SCRUM-428).
      final userId = ref.read(currentUserProvider)?.account.id ?? '';
      final known = ref.read(knownNoticesProvider(userId));
      ref.read(knownNoticesProvider(userId).notifier).state = {
        ...?known,
        for (final n in feed.items) n.id,
      };
      // What was already there when the app opened is not news.
      if (known == null) return;
      final arrived = [
        for (final n in feed.items)
          if (!known.contains(n.id)) n,
      ];
      // A newly arrived plan notice means the plan on screen may be out of
      // date.
      if (arrived.any(
        (n) => n.kind == 'plan_assigned' || n.kind == 'plan_updated',
      )) {
        ref.invalidate(patientPlanProvider);
      }
      // A newly flagged session: the queue and the dashboard count are out
      // of date (SCRUM-427).
      if (arrived.any((n) => n.kind == flaggedNoticeKind)) {
        ref.invalidate(flaggedSessionsProvider);
      }
      // A visit was asked for, answered or cancelled.
      if (arrived.any((n) => n.kind.startsWith('appointment_'))) {
        ref
          ..invalidate(patientAppointmentsProvider)
          ..invalidate(physioAppointmentsProvider);
      }
      final unreadArrived = [
        for (final n in arrived)
          if (n.isUnread) n,
      ];
      if (unreadArrived.isEmpty) return;
      // Anything new and unread is also shown by the device itself, so a
      // reminder or a flagged session is noticed from another tab.
      final alerts = ref.read(desktopAlertsProvider);
      for (final item in unreadArrived) {
        alerts.show(
          id: item.id,
          title: item.title,
          body: item.body,
          link: noticeLink(item),
        );
      }
      _banner(unreadArrived);
    });

    final unread =
        ref.watch(notificationsProvider).valueOrNull?.unreadCount ?? 0;
    return IconButton(
      key: const Key('notification-bell'),
      tooltip: unread == 0
          ? 'Notifications'
          : '$unread unread notification${unread == 1 ? '' : 's'}',
      onPressed: _open,
      icon: Badge(
        isLabelVisible: unread > 0,
        label: Text('$unread', key: const Key('notification-count')),
        backgroundColor: AppColors.severityRed,
        child: const Icon(Icons.notifications_none_rounded),
      ),
    );
  }
}

class _NotificationsDialog extends ConsumerStatefulWidget {
  const _NotificationsDialog();

  @override
  ConsumerState<_NotificationsDialog> createState() =>
      _NotificationsDialogState();
}

class _NotificationsDialogState extends ConsumerState<_NotificationsDialog> {
  String? _error;

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      ref.invalidate(notificationsProvider);
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  Future<void> _openItem(AppNotification item) async {
    final repository = ref.read(notificationsRepositoryProvider);
    if (item.isUnread) await _run(() => repository.markRead(item.id));
    // Close with the destination; the bell does the navigating.
    final link = noticeLink(item);
    if (mounted && link != null) Navigator.of(context).pop(link);
  }

  /// Whether this device may show alerts, and the way to turn them on.
  Widget _desktopAlerts(TextTheme text) {
    final alerts = ref.read(desktopAlertsProvider);
    final muted = text.bodySmall?.copyWith(color: AppColors.textMuted);
    return switch (alerts.permission) {
      AlertPermission.unsupported => const SizedBox.shrink(),
      AlertPermission.granted => Text(
        isAndroidApp
            ? 'Phone alerts are on while PhysioAI is running.'
            : 'Desktop alerts are on while PhysioAI is open.',
        key: const Key('desktop-alerts-on'),
        style: muted,
      ),
      AlertPermission.denied => Text(
        isAndroidApp
            ? 'Phone alerts are blocked. Allow notifications for PhysioAI in '
                  'your phone\'s settings to turn them on.'
            : 'Desktop alerts are blocked. Allow notifications for this site in '
                  'your browser to turn them on.',
        key: const Key('desktop-alerts-blocked'),
        style: muted,
      ),
      AlertPermission.undecided => Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const Key('enable-desktop-alerts'),
          onPressed: () async {
            await alerts.request();
            if (mounted) setState(() {});
          },
          icon: const Icon(Icons.notifications_active_outlined, size: 18),
          label: Text(
            isAndroidApp ? 'Turn on phone alerts' : 'Turn on desktop alerts',
          ),
        ),
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final feed = ref.watch(notificationsProvider);
    final text = Theme.of(context).textTheme;
    final unread = feed.valueOrNull?.unreadCount ?? 0;

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 560),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('Notifications', style: text.titleLarge),
                  ),
                  if (unread > 0)
                    TextButton(
                      key: const Key('notifications-read-all'),
                      onPressed: () => _run(
                        ref.read(notificationsRepositoryProvider).markAllRead,
                      ),
                      child: const Text('Mark all as read'),
                    ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                InlineBanner(message: _error!),
              ],
              _desktopAlerts(text),
              const SizedBox(height: 8),
              Flexible(
                child: feed.when(
                  skipLoadingOnRefresh: true,
                  loading: () => const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                  error: (error, _) => InlineBanner(
                    message: error is ApiException
                        ? error.message
                        : 'Could not load your notifications.',
                  ),
                  data: (feed) => feed.items.isEmpty
                      ? const EmptyState(
                          icon: Icons.notifications_none_rounded,
                          message: 'You have no notifications.',
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: feed.items.length,
                          separatorBuilder: (_, _) => const Divider(
                            height: 1,
                            color: AppColors.divider,
                          ),
                          itemBuilder: (context, index) => _NotificationTile(
                            item: feed.items[index],
                            onTap: () => _openItem(feed.items[index]),
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({required this.item, required this.onTap});

  final AppNotification item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: Key('notification-${item.id}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 10),
              child: Icon(
                Icons.circle,
                size: 8,
                color: item.isUnread ? AppColors.primary : Colors.transparent,
                semanticLabel: item.isUnread ? 'Unread' : null,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: item.isUnread
                          ? FontWeight.w600
                          : FontWeight.w500,
                    ),
                  ),
                  if (item.kind == flaggedNoticeKind) ...[
                    const SizedBox(height: 4),
                    Row(
                      key: Key('notification-${item.id}-flagged'),
                      mainAxisSize: MainAxisSize.min,
                      children: const [
                        Icon(
                          Icons.flag_rounded,
                          size: 16,
                          color: AppColors.severityRed,
                        ),
                        SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            'Flagged session: needs your review',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.severityRed,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 2),
                  Text(
                    item.body,
                    style: const TextStyle(
                      fontSize: 14,
                      height: 1.4,
                      color: AppColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    formatDateTime(item.createdAt),
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            if (item.link != null)
              const Padding(
                padding: EdgeInsets.only(top: 4, left: 8),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: AppColors.textMuted,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
