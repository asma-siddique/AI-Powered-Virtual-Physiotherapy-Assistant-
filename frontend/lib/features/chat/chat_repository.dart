import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../auth/auth_models.dart';

/// The longest message the server accepts (backend app/chat_schemas.py).
const maxMessageLength = 2000;

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.sender,
    required this.mine,
    required this.body,
    required this.createdAt,
    this.readAt,
  });

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
    id: json['id'] as String,
    sender: PersonRef.fromJson(json['sender'] as Map<String, dynamic>),
    mine: json['mine'] as bool,
    body: json['body'] as String,
    createdAt: DateTime.parse(json['created_at'] as String),
    readAt: json['read_at'] == null
        ? null
        : DateTime.parse(json['read_at'] as String),
  );

  final String id;
  final PersonRef sender;

  /// Whether the person looking wrote it.
  final bool mine;
  final String body;
  final DateTime createdAt;

  /// When the other person opened the conversation after it arrived.
  final DateTime? readAt;
}

/// One conversation, oldest message first.
class ChatThread {
  const ChatThread({
    required this.withPerson,
    required this.messages,
    required this.unread,
    required this.canSend,
  });

  factory ChatThread.fromJson(Map<String, dynamic> json) => ChatThread(
    withPerson: json['with_person'] == null
        ? null
        : PersonRef.fromJson(json['with_person'] as Map<String, dynamic>),
    messages: [
      for (final item in json['messages'] as List<dynamic>)
        ChatMessage.fromJson(item as Map<String, dynamic>),
    ],
    unread: json['unread'] as int,
    canSend: json['can_send'] as bool,
  );

  /// The other person; none for a patient without a physiotherapist.
  final PersonRef? withPerson;
  final List<ChatMessage> messages;
  final int unread;
  final bool canSend;
}

/// A physiotherapist's conversation with one of their patients.
class Conversation {
  const Conversation({
    required this.patient,
    required this.unread,
    this.lastMessage,
  });

  factory Conversation.fromJson(Map<String, dynamic> json) => Conversation(
    patient: PersonRef.fromJson(json['patient'] as Map<String, dynamic>),
    lastMessage: json['last_message'] == null
        ? null
        : ChatMessage.fromJson(json['last_message'] as Map<String, dynamic>),
    unread: json['unread'] as int,
  );

  final PersonRef patient;
  final ChatMessage? lastMessage;
  final int unread;
}

final chatRepositoryProvider = Provider<ChatRepository>(
  (ref) => ChatRepository(ref.watch(apiClientProvider)),
);

/// A patient's conversation with their physiotherapist.
final patientThreadProvider = FutureProvider.autoDispose<ChatThread>(
  (ref) => ref.watch(chatRepositoryProvider).patientThread(),
);

/// Every patient a physiotherapist has now, the latest conversation first.
final conversationsProvider = FutureProvider.autoDispose<List<Conversation>>(
  (ref) => ref.watch(chatRepositoryProvider).conversations(),
);

/// A physiotherapist's conversation with one patient.
final physioThreadProvider = FutureProvider.autoDispose
    .family<ChatThread, String>(
      (ref, patientId) =>
          ref.watch(chatRepositoryProvider).physioThread(patientId),
    );

class ChatRepository {
  ChatRepository(this._api);

  final ApiClient _api;

  Future<ChatThread> patientThread() async => ChatThread.fromJson(
    await _api.get('/patient/messages') as Map<String, dynamic>,
  );

  Future<ChatMessage> patientSend(String body) async => ChatMessage.fromJson(
    await _api.post('/patient/messages', body: {'body': body})
        as Map<String, dynamic>,
  );

  Future<void> patientMarkRead() => _api.post('/patient/messages/read');

  Future<List<Conversation>> conversations() async => [
    for (final item in await _api.get('/physio/conversations') as List<dynamic>)
      Conversation.fromJson(item as Map<String, dynamic>),
  ];

  Future<ChatThread> physioThread(String patientId) async =>
      ChatThread.fromJson(
        await _api.get('/physio/patients/$patientId/messages')
            as Map<String, dynamic>,
      );

  Future<ChatMessage> physioSend(String patientId, String body) async =>
      ChatMessage.fromJson(
        await _api.post(
              '/physio/patients/$patientId/messages',
              body: {'body': body},
            )
            as Map<String, dynamic>,
      );

  Future<void> physioMarkRead(String patientId) =>
      _api.post('/physio/patients/$patientId/messages/read');
}
