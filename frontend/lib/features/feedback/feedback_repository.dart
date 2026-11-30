import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../auth/auth_models.dart';

/// What a piece of feedback is about.
enum FeedbackCategory {
  app('app', 'The app'),
  exercises('exercises', 'My exercises'),
  session('session', 'A session'),
  other('other', 'Something else');

  const FeedbackCategory(this.apiValue, this.label);

  final String apiValue;
  final String label;

  static FeedbackCategory parse(String value) =>
      values.firstWhere((c) => c.apiValue == value, orElse: () => other);
}

class FeedbackItem {
  const FeedbackItem({
    required this.id,
    required this.patient,
    required this.category,
    required this.message,
    required this.createdAt,
    required this.status,
    this.physiotherapist,
    this.rating,
    this.sessionId,
    this.sessionExercise,
    this.sessionStartedAt,
    this.response,
    this.respondedBy,
    this.respondedAt,
  });

  factory FeedbackItem.fromJson(Map<String, dynamic> json) {
    final session = json['session'] as Map<String, dynamic>?;
    PersonRef? person(String key) => json[key] == null
        ? null
        : PersonRef.fromJson(json[key] as Map<String, dynamic>);
    return FeedbackItem(
      id: json['id'] as String,
      patient: person('patient')!,
      physiotherapist: person('physiotherapist'),
      category: FeedbackCategory.parse(json['category'] as String),
      rating: json['rating'] as int?,
      message: json['message'] as String,
      sessionId: session?['id'] as String?,
      sessionExercise: session?['exercise_name'] as String?,
      sessionStartedAt: session == null
          ? null
          : DateTime.parse(session['started_at'] as String),
      createdAt: DateTime.parse(json['created_at'] as String),
      status: json['status'] as String,
      response: json['response'] as String?,
      respondedBy: person('responded_by'),
      respondedAt: json['responded_at'] == null
          ? null
          : DateTime.parse(json['responded_at'] as String),
    );
  }

  final String id;
  final PersonRef patient;
  final PersonRef? physiotherapist;
  final FeedbackCategory category;

  /// 1 to 5 stars, when the patient gave one.
  final int? rating;
  final String message;
  final String? sessionId;
  final String? sessionExercise;
  final DateTime? sessionStartedAt;
  final DateTime createdAt;

  /// open | resolved
  final String status;
  final String? response;
  final PersonRef? respondedBy;
  final DateTime? respondedAt;

  bool get isOpen => status == 'open';
}

final feedbackRepositoryProvider = Provider<FeedbackRepository>(
  (ref) => FeedbackRepository(ref.watch(apiClientProvider)),
);

/// Everything the signed-in patient has sent, newest first.
final myFeedbackProvider = FutureProvider.autoDispose<List<FeedbackItem>>(
  (ref) => ref.watch(feedbackRepositoryProvider).mine(),
);

/// Feedback staff can read, by state (open | resolved | all). [admin]
/// chooses the admin's list of everyone's feedback over a
/// physiotherapist's list of their own patients'.
final staffFeedbackProvider = FutureProvider.autoDispose
    .family<List<FeedbackItem>, ({bool admin, String state})>(
      (ref, query) => ref
          .watch(feedbackRepositoryProvider)
          .staffList(admin: query.admin, state: query.state),
    );

class FeedbackRepository {
  FeedbackRepository(this._api);

  final ApiClient _api;

  Future<List<FeedbackItem>> mine() async => [
    for (final item in await _api.get('/patient/feedback') as List<dynamic>)
      FeedbackItem.fromJson(item as Map<String, dynamic>),
  ];

  Future<FeedbackItem> submit({
    required FeedbackCategory category,
    required String message,
    int? rating,
    String? sessionId,
  }) async => FeedbackItem.fromJson(
    await _api.post(
          '/patient/feedback',
          body: {
            'category': category.apiValue,
            'message': message,
            'rating': ?rating,
            'session_id': ?sessionId,
          },
        )
        as Map<String, dynamic>,
  );

  Future<List<FeedbackItem>> staffList({
    required bool admin,
    String state = 'open',
  }) async => [
    for (final item
        in await _api.get('${_base(admin)}?state=$state') as List<dynamic>)
      FeedbackItem.fromJson(item as Map<String, dynamic>),
  ];

  /// Writes or replaces the answer; [resolve] false leaves it open.
  Future<FeedbackItem> respond({
    required bool admin,
    required String id,
    required String response,
    bool resolve = true,
  }) async => FeedbackItem.fromJson(
    await _api.post(
          '${_base(admin)}/$id/respond',
          body: {'response': response, 'resolve': resolve},
        )
        as Map<String, dynamic>,
  );

  static String _base(bool admin) =>
      admin ? '/admin/feedback' : '/physio/feedback';
}
