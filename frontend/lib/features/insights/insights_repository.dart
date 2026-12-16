import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_exception.dart';

/// Answers from the big-data stores (backend app/routers/insights.py,
/// docs/big-data.md). They are switched off unless the server runs with
/// BIGDATA_ENABLED=true, so every screen that shows one also says plainly
/// when it is not available, and nothing else depends on them.
///
/// The answers are kept as decoded JSON: they are read-only figures shown
/// as they come, and each store's shape is documented next to its query.
typedef Json = Map<String, dynamic>;

/// Whether [error] means "the stores are off or down" rather than a fault.
bool isStoreUnavailable(Object error) =>
    error is ApiException &&
    (error.code == 'bigdata_disabled' || error.code == 'store_unavailable');

final insightsRepositoryProvider = Provider<InsightsRepository>(
  (ref) => InsightsRepository(ref.watch(apiClientProvider)),
);

/// The physiotherapist's patients exercising right now (Redis).
final liveSessionsProvider = FutureProvider.autoDispose<List<Json>>(
  (ref) => ref.watch(insightsRepositoryProvider).liveSessions(),
);

/// What the PySpark job last worked out for a patient (Redis).
final patientAnalyticsProvider = FutureProvider.autoDispose
    .family<Json, String>(
      (ref, patientId) =>
          ref.watch(insightsRepositoryProvider).analytics(patientId),
    );

/// Per exercise and per check over the last 90 days (MongoDB).
final patientBreakdownProvider = FutureProvider.autoDispose
    .family<Json, String>(
      (ref, patientId) =>
          ref.watch(insightsRepositoryProvider).breakdown(patientId),
    );

/// Exercises to consider (Neo4j).
final patientRecommendationsProvider = FutureProvider.autoDispose
    .family<Json, String>(
      (ref, patientId) =>
          ref.watch(insightsRepositoryProvider).recommendations(patientId),
    );

/// Reports exported for a patient (MinIO).
final reportArchiveProvider = FutureProvider.autoDispose
    .family<List<Json>, String>(
      (ref, patientId) =>
          ref.watch(insightsRepositoryProvider).reportArchive(patientId),
    );

/// Which checks the physiotherapist's patients struggle with (Neo4j).
final caseloadProvider = FutureProvider.autoDispose<List<Json>>(
  (ref) => ref.watch(insightsRepositoryProvider).caseload(),
);

/// The state of every store, for admins.
final storeStatusProvider = FutureProvider.autoDispose<Json>(
  (ref) => ref.watch(insightsRepositoryProvider).storeStatus(),
);

class InsightsRepository {
  InsightsRepository(this._api);

  final ApiClient _api;

  static List<Json> _list(Object? json) => [
    for (final item in json as List<dynamic>) item as Json,
  ];

  Future<List<Json>> liveSessions() async =>
      _list(await _api.get('/physio/live-sessions'));

  Future<Json> analytics(String patientId) async =>
      await _api.get('/physio/patients/$patientId/insights/analytics') as Json;

  Future<Json> breakdown(String patientId, {int days = 90}) async =>
      await _api.get(
            '/physio/patients/$patientId/insights/breakdown?days=$days',
          )
          as Json;

  Future<Json> recommendations(String patientId) async =>
      await _api.get('/physio/patients/$patientId/insights/recommendations')
          as Json;

  Future<List<Json>> reportArchive(String patientId) async =>
      _list(await _api.get('/physio/patients/$patientId/reports/archive'));

  Future<List<Json>> caseload() async =>
      _list(await _api.get('/physio/insights/caseload'));

  Future<Json> storeStatus() async =>
      await _api.get('/admin/bigdata/status') as Json;
}
