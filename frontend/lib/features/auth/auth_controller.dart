import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_exception.dart';
import 'auth_models.dart';
import 'auth_repository.dart';

sealed class AuthState {
  const AuthState();
}

/// Checking whether this device already holds a session.
class AuthLoading extends AuthState {
  const AuthLoading();
}

class SignedOut extends AuthState {
  const SignedOut({this.notice});

  /// Shown once on the sign-in screen, e.g. after an idle timeout.
  final String? notice;
}

class SignedIn extends AuthState {
  const SignedIn(this.user);

  final SessionUser user;
}

final authControllerProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

/// The signed-in user, or null while signed out (including the single frame
/// between signing out and the router leaving the signed-in pages).
final currentUserProvider = Provider<SessionUser?>((ref) {
  final state = ref.watch(authControllerProvider);
  return state is SignedIn ? state.user : null;
});

class AuthController extends Notifier<AuthState> {
  AuthRepository get _repository => ref.read(authRepositoryProvider);

  @override
  AuthState build() {
    ref.read(apiClientProvider).onSessionEnded = _onSessionEnded;
    Future.microtask(_restore);
    return const AuthLoading();
  }

  Future<void> _restore() async {
    try {
      final user = await _repository.restore();
      state = user == null ? const SignedOut() : SignedIn(user);
    } on ApiException {
      // Offline at start-up: ask for sign-in rather than guessing who this is.
      state = const SignedOut();
    }
  }

  /// Asks the server again who is signed in: how a physiotherapist waiting
  /// for approval finds out it has come. Throws [ApiException] when offline.
  Future<void> reload() async {
    if (state is! SignedIn) return;
    final user = await _repository.restore();
    state = user == null ? const SignedOut() : SignedIn(user);
  }

  void _onSessionEnded(ApiException reason) {
    if (state is! SignedIn) return;
    state = SignedOut(notice: reason.message);
  }

  /// Throws [ApiException] with a message ready to show on the form.
  Future<void> signIn({
    required String identifier,
    required String password,
    required UserRole role,
  }) async {
    state = SignedIn(
      await _repository.signIn(
        identifier: identifier,
        password: password,
        role: role,
      ),
    );
  }

  Future<void> register({
    required String fullName,
    required String identifier,
    required String password,
    required String inviteCode,
  }) async {
    state = SignedIn(
      await _repository.register(
        fullName: fullName,
        identifier: identifier,
        password: password,
        inviteCode: inviteCode,
      ),
    );
  }

  Future<void> apply({
    required String fullName,
    required String identifier,
    required String password,
    required String licenceNumber,
  }) async {
    state = SignedIn(
      await _repository.apply(
        fullName: fullName,
        identifier: identifier,
        password: password,
        licenceNumber: licenceNumber,
      ),
    );
  }

  /// Call once the server has recorded the patient's acknowledgment; the
  /// router then lets them into the rest of the app.
  void advisoryAcknowledged() {
    final current = state;
    if (current is SignedIn && current.user.needsAdvisory) {
      state = SignedIn(current.user.copyWith(advisoryAcknowledged: true));
    }
  }

  /// Call with what the server returned after a password change; a temporary
  /// password no longer holds the person on the "choose a password" screen.
  void passwordChanged(SessionUser user) {
    if (state is SignedIn) state = SignedIn(user);
  }

  Future<void> signOut() async {
    await _repository.signOut();
    state = const SignedOut();
  }
}
