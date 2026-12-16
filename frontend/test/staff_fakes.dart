// In-memory stand-ins for the chat, feedback and big-data insights
// repositories, used by pumpApp (auth_flow_test.dart) for every test.
import 'package:physioai/core/api/api_exception.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/chat/chat_repository.dart';
import 'package:physioai/features/feedback/feedback_repository.dart';
import 'package:physioai/features/insights/insights_repository.dart';

const sarahRef = PersonRef(
  id: 'id-physiotherapist',
  fullName: 'Dr. Sarah Malik',
);

class FakeChatRepository implements ChatRepository {
  /// The patient's physiotherapist; null for a patient without one.
  PersonRef? physiotherapist = sarahRef;

  /// The patient's own conversation, oldest first.
  final patientMessages = <ChatMessage>[];

  /// The physiotherapist's patients, and each conversation, oldest first.
  final patients = <PersonRef>[];
  final threads = <String, List<ChatMessage>>{};

  int patientReads = 0;
  final physioReads = <String>[];
  ApiException? sendFailure;
  var _next = 0;

  ChatMessage message(String body, {required bool mine, PersonRef? from}) =>
      ChatMessage(
        id: 'm-${_next++}',
        sender: from ?? sarahRef,
        mine: mine,
        body: body,
        createdAt: DateTime(2026, 11, 29, 10, _next),
      );

  int _unread(List<ChatMessage> messages) =>
      messages.where((m) => !m.mine && m.readAt == null).length;

  List<ChatMessage> _read(List<ChatMessage> messages) => [
    for (final m in messages)
      m.mine || m.readAt != null
          ? m
          : ChatMessage(
              id: m.id,
              sender: m.sender,
              mine: m.mine,
              body: m.body,
              createdAt: m.createdAt,
              readAt: DateTime(2026, 11, 29, 12),
            ),
  ];

  @override
  Future<ChatThread> patientThread() async => ChatThread(
    withPerson: physiotherapist,
    messages: physiotherapist == null ? const [] : List.of(patientMessages),
    unread: _unread(patientMessages),
    canSend: physiotherapist != null,
  );

  @override
  Future<ChatMessage> patientSend(String body) async {
    if (sendFailure case final failure?) throw failure;
    final sent = message(
      body,
      mine: true,
      from: const PersonRef(id: 'id-patient', fullName: 'Jane'),
    );
    patientMessages.add(sent);
    return sent;
  }

  @override
  Future<void> patientMarkRead() async {
    patientReads++;
    final read = _read(patientMessages);
    patientMessages
      ..clear()
      ..addAll(read);
  }

  @override
  Future<List<Conversation>> conversations() async => [
    for (final patient in patients)
      Conversation(
        patient: patient,
        lastMessage: (threads[patient.id] ?? const []).lastOrNull,
        unread: _unread(threads[patient.id] ?? const []),
      ),
  ];

  @override
  Future<ChatThread> physioThread(String patientId) async {
    final patient = patients.firstWhere((p) => p.id == patientId);
    final messages = threads[patientId] ?? const <ChatMessage>[];
    return ChatThread(
      withPerson: patient,
      messages: List.of(messages),
      unread: _unread(messages),
      canSend: true,
    );
  }

  @override
  Future<ChatMessage> physioSend(String patientId, String body) async {
    if (sendFailure case final failure?) throw failure;
    final sent = message(body, mine: true);
    (threads[patientId] ??= []).add(sent);
    return sent;
  }

  @override
  Future<void> physioMarkRead(String patientId) async {
    physioReads.add(patientId);
    threads[patientId] = _read(threads[patientId] ?? const []);
  }
}

class FakeFeedbackRepository implements FeedbackRepository {
  /// Everything the server holds, newest first.
  final items = <FeedbackItem>[];
  final submitted =
      <
        ({
          FeedbackCategory category,
          String message,
          int? rating,
          String? sessionId,
        })
      >[];
  final responses =
      <({bool admin, String id, String response, bool resolve})>[];
  var _next = 0;

  @override
  Future<List<FeedbackItem>> mine() async => List.of(items);

  @override
  Future<FeedbackItem> submit({
    required FeedbackCategory category,
    required String message,
    int? rating,
    String? sessionId,
  }) async {
    submitted.add((
      category: category,
      message: message,
      rating: rating,
      sessionId: sessionId,
    ));
    final item = feedback(
      'f-${_next++}',
      message,
      category: category,
      rating: rating,
    );
    items.insert(0, item);
    return item;
  }

  @override
  Future<List<FeedbackItem>> staffList({
    required bool admin,
    String state = 'open',
  }) async => [
    for (final item in items)
      if (state == 'all' || item.status == state) item,
  ];

  @override
  Future<FeedbackItem> respond({
    required bool admin,
    required String id,
    required String response,
    bool resolve = true,
  }) async {
    responses.add((admin: admin, id: id, response: response, resolve: resolve));
    final index = items.indexWhere((item) => item.id == id);
    final old = items[index];
    final answered = FeedbackItem(
      id: old.id,
      patient: old.patient,
      physiotherapist: old.physiotherapist,
      category: old.category,
      rating: old.rating,
      message: old.message,
      createdAt: old.createdAt,
      status: resolve ? 'resolved' : 'open',
      response: response,
      respondedBy: sarahRef,
      respondedAt: DateTime(2026, 11, 29, 12),
    );
    items[index] = answered;
    return answered;
  }
}

FeedbackItem feedback(
  String id,
  String message, {
  FeedbackCategory category = FeedbackCategory.app,
  int? rating,
  String status = 'open',
  String? response,
  String patientName = 'Jane Cooper',
}) => FeedbackItem(
  id: id,
  patient: PersonRef(id: 'patient-jane', fullName: patientName),
  physiotherapist: sarahRef,
  category: category,
  rating: rating,
  message: message,
  createdAt: DateTime(2026, 11, 28, 9),
  status: status,
  response: response,
  respondedBy: response == null ? null : sarahRef,
);

/// The big-data stores: switched off unless a test fills in an answer.
class FakeInsightsRepository implements InsightsRepository {
  static const off = ApiException(
    code: 'bigdata_disabled',
    message: 'The big-data stores are switched off (BIGDATA_ENABLED).',
    statusCode: 503,
  );

  Json? analyticsAnswer;
  Json? breakdownAnswer;
  Json? recommendationsAnswer;
  List<Json>? archiveAnswer;
  Json status = {'enabled': false, 'stores': <Json>[], 'today': null};

  T _or<T>(T? answer) => answer ?? (throw off);

  @override
  Future<List<Json>> liveSessions() async => throw off;

  @override
  Future<Json> analytics(String patientId) async => _or(analyticsAnswer);

  @override
  Future<Json> breakdown(String patientId, {int days = 90}) async =>
      _or(breakdownAnswer);

  @override
  Future<Json> recommendations(String patientId) async =>
      _or(recommendationsAnswer);

  @override
  Future<List<Json>> reportArchive(String patientId) async =>
      _or(archiveAnswer);

  @override
  Future<List<Json>> caseload() async => throw off;

  @override
  Future<Json> storeStatus() async => status;
}
