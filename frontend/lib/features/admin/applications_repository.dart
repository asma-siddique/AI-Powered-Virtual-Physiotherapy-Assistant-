import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../auth/auth_models.dart';

/// Where a physiotherapist's registration review stands.
enum ApplicationStatus {
  pending('pending', 'Waiting'),
  verified('verified', 'Approved'),
  rejected('rejected', 'Rejected');

  const ApplicationStatus(this.apiValue, this.label);

  final String apiValue;
  final String label;

  static ApplicationStatus fromApi(String value) =>
      values.firstWhere((s) => s.apiValue == value, orElse: () => pending);
}

/// A physiotherapist's registration as an admin reviews it. The admin checks
/// the number on the council's own website; the app only records the decision.
class PhysioApplication {
  const PhysioApplication({
    required this.accountId,
    required this.fullName,
    required this.status,
    required this.submittedAt,
    this.email,
    this.mobile,
    this.isActive = true,
    this.licenceNumber,
    this.council,
    this.councilName,
    this.reviewMethod,
    this.reviewedBy,
    this.reviewedAt,
    this.reviewNote,
  });

  factory PhysioApplication.fromJson(Map<String, dynamic> json) =>
      PhysioApplication(
        accountId: json['account_id'] as String,
        fullName: json['full_name'] as String,
        email: json['email'] as String?,
        mobile: json['mobile'] as String?,
        isActive: json['is_active'] as bool? ?? true,
        licenceNumber: json['licence_number'] as String?,
        council: json['council'] as String?,
        councilName: json['council_name'] as String?,
        status: ApplicationStatus.fromApi(json['status'] as String),
        submittedAt: DateTime.parse(json['submitted_at'] as String),
        reviewMethod: json['review_method'] as String?,
        reviewedBy: json['reviewed_by'] == null
            ? null
            : PersonRef.fromJson(json['reviewed_by'] as Map<String, dynamic>),
        reviewedAt: DateTime.tryParse(json['reviewed_at'] as String? ?? ''),
        reviewNote: json['review_note'] as String?,
      );

  final String accountId;
  final String fullName;
  final String? email;
  final String? mobile;
  final bool isActive;
  final String? licenceNumber;

  /// The council's short name ("AHPC") and its full name.
  final String? council;
  final String? councilName;
  final ApplicationStatus status;
  final DateTime submittedAt;

  /// "manual" when an admin checked it, "existing_account" for accounts made
  /// before onboarding, "seeded" for the demo account.
  final String? reviewMethod;
  final PersonRef? reviewedBy;
  final DateTime? reviewedAt;

  /// Why it was rejected, as the physiotherapist is told.
  final String? reviewNote;

  /// How to reach them: their email, or their mobile number.
  String get contact => email ?? mobile ?? '';
}

final applicationsRepositoryProvider = Provider<ApplicationsRepository>(
  (ref) => ApplicationsRepository(ref.watch(apiClientProvider)),
);

/// Applications in one state, or every state when null.
final physioApplicationsProvider = FutureProvider.autoDispose
    .family<List<PhysioApplication>, ApplicationStatus?>(
      (ref, status) =>
          ref.watch(applicationsRepositoryProvider).applications(status),
    );

class ApplicationsRepository {
  ApplicationsRepository(this._api);

  final ApiClient _api;

  static const _path = '/admin/physiotherapist-applications';

  PhysioApplication _one(dynamic json) =>
      PhysioApplication.fromJson(json as Map<String, dynamic>);

  /// Oldest first, as the queue is worked.
  Future<List<PhysioApplication>> applications(
    ApplicationStatus? status,
  ) async {
    final json =
        await _api.get('$_path?status=${status?.apiValue ?? 'all'}')
            as List<dynamic>;
    return [for (final item in json) _one(item)];
  }

  Future<PhysioApplication> verify(String accountId) async =>
      _one(await _api.post('$_path/$accountId/verify'));

  Future<PhysioApplication> reject(String accountId, String reason) async =>
      _one(
        await _api.post('$_path/$accountId/reject', body: {'reason': reason}),
      );
}
