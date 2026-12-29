import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/common.dart';
import '../auth_controller.dart';
import '../validators.dart';
import 'auth_scaffold.dart';

/// A physiotherapist applying to join. The account is made at once but stays
/// pending: an admin checks the registration on the council's own website
/// before the physiotherapist can work with patients. The app never checks a
/// registration by itself, and this screen does not say it does.
class ApplyScreen extends ConsumerStatefulWidget {
  const ApplyScreen({super.key});

  /// The only council the API accepts so far (app/schemas.py COUNCILS).
  static const council = 'Allied Health Professionals Council (AHPC)';

  @override
  ConsumerState<ApplyScreen> createState() => _ApplyScreenState();
}

class _ApplyScreenState extends ConsumerState<ApplyScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _identifier = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _licence = TextEditingController();

  bool _busy = false;
  ApiException? _error;

  /// The last press found fields to correct. Said next to the button, where
  /// the patient is looking: a message under a field scrolled out of view, or
  /// at the top of a long form, otherwise looks like "nothing happened".
  bool _fieldsToFix = false;

  @override
  void dispose() {
    for (final controller in [
      _name,
      _identifier,
      _password,
      _confirm,
      _licence,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final valid = _formKey.currentState!.validate();
    setState(() {
      _fieldsToFix = !valid;
      _error = null;
      _busy = valid;
    });
    if (!valid) return;
    try {
      await ref
          .read(authControllerProvider.notifier)
          .apply(
            fullName: _name.text.trim(),
            identifier: _identifier.text.trim(),
            password: _password.text,
            licenceNumber: _licence.text.trim(),
          );
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final signInLink = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          'Already have an account?',
          style: text.bodySmall?.copyWith(color: AppColors.textMuted),
        ),
        TextButton(
          onPressed: () => context.go('/sign-in/physiotherapist'),
          child: const Text('Sign In'),
        ),
      ],
    );

    final form = AppCard(
      child: AutofillGroup(
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Apply to join as a physiotherapist',
                style: text.titleLarge,
              ),
              const SizedBox(height: 12),
              const InlineBanner(
                key: Key('apply-how-it-works'),
                tone: BannerTone.info,
                icon: Icons.verified_user_outlined,
                message:
                    'An admin checks your registration on the council\'s own '
                    'website. You can work with patients once it is approved.',
              ),
              const SizedBox(height: 20),
              LabeledField(
                label: 'Full name',
                helper: 'As it appears on your registration.',
                child: TextFormField(
                  key: const Key('apply-name'),
                  controller: _name,
                  textInputAction: TextInputAction.next,
                  textCapitalization: TextCapitalization.words,
                  autofillHints: const [AutofillHints.name],
                  validator: validateFullName,
                ),
              ),
              const SizedBox(height: 16),
              LabeledField(
                label: 'Email or mobile number',
                child: TextFormField(
                  key: const Key('apply-identifier'),
                  controller: _identifier,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.username],
                  validator: validateIdentifier,
                  decoration: const InputDecoration(
                    hintText: 'you@example.com',
                  ),
                ),
              ),
              const SizedBox(height: 16),
              LabeledField(
                label: 'Password',
                helper:
                    'At least 8 characters, including a letter and a number.',
                child: PasswordField(
                  fieldKey: const Key('apply-password'),
                  controller: _password,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.newPassword],
                  validator: validateNewPassword,
                ),
              ),
              const SizedBox(height: 16),
              LabeledField(
                label: 'Confirm password',
                child: PasswordField(
                  fieldKey: const Key('apply-confirm'),
                  controller: _confirm,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.newPassword],
                  validator: (value) => value == _password.text
                      ? null
                      : 'The passwords do not match.',
                ),
              ),
              const SizedBox(height: 16),
              LabeledField(
                label: 'Registration number',
                helper: 'Issued by the ${ApplyScreen.council}.',
                child: TextFormField(
                  key: const Key('apply-licence'),
                  controller: _licence,
                  textCapitalization: TextCapitalization.characters,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _submit(),
                  validator: validateRegistrationNumber,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.badge_outlined, size: 20),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              // Next to the button, so whatever went wrong is seen.
              if (_error != null) ...[
                InlineBanner(
                  key: const Key('apply-error'),
                  message: _error!.message,
                ),
                const SizedBox(height: 12),
              ] else if (_fieldsToFix) ...[
                const InlineBanner(
                  key: Key('apply-fix-fields'),
                  message:
                      'Some details need correcting: see the messages in red '
                      'above.',
                ),
                const SizedBox(height: 12),
              ],
              BusyButton(
                key: const Key('apply-submit'),
                label: 'Send Application',
                busy: _busy,
                onPressed: _submit,
              ),
              const SizedBox(height: 8),
              Center(child: signInLink),
            ],
          ),
        ),
      ),
    );

    return AuthScaffold(
      trailing: MediaQuery.sizeOf(context).width < 600 ? null : signInLink,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: form,
      ),
    );
  }
}
