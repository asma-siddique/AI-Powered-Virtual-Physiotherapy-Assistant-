import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/common.dart';
import '../auth_controller.dart';
import 'auth_scaffold.dart';

/// All a physiotherapist sees until an admin has approved their registration:
/// where it stands, and, once rejected, why. The API refuses every
/// physiotherapist feature meanwhile, so this page is not the safeguard,
/// only the explanation.
class AwaitingApprovalScreen extends ConsumerStatefulWidget {
  const AwaitingApprovalScreen({super.key});

  @override
  ConsumerState<AwaitingApprovalScreen> createState() =>
      _AwaitingApprovalScreenState();
}

class _AwaitingApprovalScreenState
    extends ConsumerState<AwaitingApprovalScreen> {
  bool _checking = false;
  bool _checked = false;
  String? _error;

  Future<void> _checkAgain() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      // Approved: the router opens the dashboard by itself.
      await ref.read(authControllerProvider.notifier).reload();
      if (mounted) setState(() => _checked = true);
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final muted = text.bodyMedium?.copyWith(color: AppColors.textMuted);
    final auth = ref.watch(authControllerProvider);
    final registration = auth is SignedIn ? auth.user.registration : null;
    final rejected = registration?.rejected ?? false;
    final number = registration?.licenceNumber;
    final council = registration?.councilName ?? 'the council';

    return AuthScaffold(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(
                rejected ? Icons.block_rounded : Icons.hourglass_top_rounded,
                size: 40,
                color: rejected ? AppColors.textMuted : AppColors.primary,
              ),
              const SizedBox(height: 16),
              Text(
                rejected
                    ? 'Your application was not approved'
                    : 'Your application is being checked',
                key: const Key('awaiting-title'),
                style: text.titleLarge,
              ),
              const SizedBox(height: 12),
              if (rejected) ...[
                InlineBanner(
                  key: const Key('rejection-reason'),
                  message:
                      'Reason: ${registration?.reviewNote ?? 'none given'}',
                ),
                const SizedBox(height: 12),
                Text(
                  'You cannot work with patients on PhysioAI with this '
                  'account. If you think this is a mistake, contact the '
                  'PhysioAI admin.',
                  style: muted,
                ),
              ] else ...[
                Text(
                  number == null
                      ? 'An admin is checking your registration with '
                            '$council. '
                      : 'An admin is looking up your registration $number '
                            'on the website of $council. ',
                  style: muted,
                ),
                const SizedBox(height: 8),
                Text(
                  'You will get a notification when it is approved, and '
                  'can then invite your patients.',
                  style: muted,
                ),
                if (_checked) ...[
                  const SizedBox(height: 12),
                  const InlineBanner(
                    key: Key('still-waiting'),
                    tone: BannerTone.info,
                    message: 'Not approved yet. Please check again later.',
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  InlineBanner(message: _error!),
                ],
                const SizedBox(height: 20),
                BusyButton(
                  key: const Key('check-approval'),
                  label: 'Check Again',
                  busy: _checking,
                  onPressed: _checkAgain,
                ),
              ],
              const SizedBox(height: 8),
              TextButton(
                key: const Key('awaiting-sign-out'),
                onPressed: () =>
                    ref.read(authControllerProvider.notifier).signOut(),
                child: const Text('Sign Out'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
