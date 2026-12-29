import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../shell/page_widgets.dart';
import 'chat_repository.dart';

/// How often an open conversation looks for new messages.
const chatRefreshEvery = Duration(seconds: 10);

/// "Chat" for a patient: one conversation, with their physiotherapist.
class PatientChatPage extends ConsumerWidget {
  const PatientChatPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repository = ref.read(chatRepositoryProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageIntro(
          title: 'Chat',
          subtitle:
              'Message your physiotherapist. This is not for emergencies: '
              'if you are in severe pain, stop and get medical help.',
        ),
        ChatConversation(
          thread: patientThreadProvider,
          send: repository.patientSend,
          markRead: repository.patientMarkRead,
          noPartner:
              'You do not have a physiotherapist yet, so there is no one to '
              'message. Ask the clinic to assign one.',
        ),
      ],
    );
  }
}

/// "Chat" for a physiotherapist: their patients on one side, the chosen
/// conversation on the other. [initialPatientId] (from ?patient=) opens one.
class PhysioChatPage extends ConsumerStatefulWidget {
  const PhysioChatPage({super.key, this.initialPatientId});

  final String? initialPatientId;

  @override
  ConsumerState<PhysioChatPage> createState() => _PhysioChatPageState();
}

class _PhysioChatPageState extends ConsumerState<PhysioChatPage> {
  late String? _patientId = widget.initialPatientId;

  @override
  void didUpdateWidget(covariant PhysioChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A notification opened another conversation while this page was open.
    if (widget.initialPatientId != oldWidget.initialPatientId &&
        widget.initialPatientId != null) {
      _patientId = widget.initialPatientId;
    }
  }

  @override
  Widget build(BuildContext context) {
    final conversations = ref.watch(conversationsProvider);
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageIntro(
          title: 'Chat',
          subtitle: 'Conversations with the patients assigned to you.',
        ),
        AsyncSection(
          value: conversations,
          onRetry: () => ref.invalidate(conversationsProvider),
          builder: (rows) {
            if (rows.isEmpty) {
              return const AppCard(
                child: EmptyState(
                  icon: Icons.chat_bubble_outline_rounded,
                  message:
                      'No patients yet.\nOnce a patient is assigned to you, '
                      'you can message them here.',
                ),
              );
            }
            final known = rows.any((row) => row.patient.id == _patientId);
            final selected = known ? _patientId : null;
            final list = _ConversationList(
              rows: rows,
              selected: selected,
              onSelect: (id) {
                setState(() => _patientId = id);
                context.go('/physio/chat?patient=$id');
              },
            );
            final repository = ref.read(chatRepositoryProvider);
            final thread = selected == null
                ? const AppCard(
                    child: EmptyState(
                      icon: Icons.forum_outlined,
                      message: 'Choose a patient to see your conversation.',
                    ),
                  )
                : ChatConversation(
                    key: ValueKey('thread-$selected'),
                    thread: physioThreadProvider(selected),
                    send: (body) => repository.physioSend(selected, body),
                    markRead: () async {
                      await repository.physioMarkRead(selected);
                      ref.invalidate(conversationsProvider);
                    },
                  );
            if (!wide) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [list, const SizedBox(height: 16), thread],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 320, child: list),
                const SizedBox(width: 16),
                Expanded(child: thread),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _ConversationList extends StatelessWidget {
  const _ConversationList({
    required this.rows,
    required this.selected,
    required this.onSelect,
  });

  final List<Conversation> rows;
  final String? selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return AppCard(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        children: [
          for (final row in rows)
            ListTile(
              key: Key('conversation-${row.patient.id}'),
              selected: row.patient.id == selected,
              selectedTileColor: AppColors.primaryTint,
              onTap: () => onSelect(row.patient.id),
              leading: CircleAvatar(
                backgroundColor: AppColors.navy,
                child: Text(
                  initialsOf(row.patient.fullName),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              title: Text(
                row.patient.fullName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: row.unread > 0
                      ? FontWeight.w700
                      : FontWeight.w500,
                ),
              ),
              subtitle: Text(
                row.lastMessage == null
                    ? 'No messages yet'
                    : '${row.lastMessage!.mine ? 'You: ' : ''}'
                          '${row.lastMessage!.body}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall?.copyWith(color: AppColors.textMuted),
              ),
              trailing: row.unread > 0
                  ? Container(
                      key: Key('unread-${row.patient.id}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(100),
                      ),
                      child: Text(
                        '${row.unread}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    )
                  : null,
            ),
        ],
      ),
    );
  }
}

/// One conversation: its messages, oldest at the top, and a box to write
/// in. It looks for new messages every [chatRefreshEvery] while it is open,
/// and marks what the other person sent as read.
class ChatConversation extends ConsumerStatefulWidget {
  const ChatConversation({
    super.key,
    required this.thread,
    required this.send,
    required this.markRead,
    this.noPartner = 'There is no one to message.',
  });

  final AutoDisposeFutureProvider<ChatThread> thread;
  final Future<ChatMessage> Function(String body) send;
  final Future<void> Function() markRead;

  /// Shown when there is nobody on the other side.
  final String noPartner;

  @override
  ConsumerState<ChatConversation> createState() => _ChatConversationState();
}

class _ChatConversationState extends ConsumerState<ChatConversation> {
  final _composer = TextEditingController();
  Timer? _timer;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
      chatRefreshEvery,
      (_) => ref.invalidate(widget.thread),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _composer.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final body = _composer.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.send(body);
      _composer.clear();
      ref.invalidate(widget.thread);
    } on ApiException catch (error) {
      setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Whenever messages from the other person arrive unread, they are now read.
    ref.listen(widget.thread, (_, next) {
      if ((next.valueOrNull?.unread ?? 0) > 0) {
        widget.markRead().catchError((Object _) {});
      }
    });
    final thread = ref.watch(widget.thread);
    return AppCard(
      key: const Key('chat-conversation'),
      child: AsyncSection(
        value: thread,
        onRetry: () => ref.invalidate(widget.thread),
        builder: (thread) {
          if (thread.withPerson == null) {
            return EmptyState(
              key: const Key('chat-no-partner'),
              icon: Icons.person_off_outlined,
              message: widget.noPartner,
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                thread.withPerson!.fullName,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const Divider(height: 24),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 460),
                child: thread.messages.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: 32),
                        child: Text(
                          'No messages yet. Say hello.',
                          key: Key('chat-empty'),
                          textAlign: TextAlign.center,
                          style: TextStyle(color: AppColors.textMuted),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        // Newest at the bottom, where the eye starts.
                        reverse: true,
                        itemCount: thread.messages.length,
                        itemBuilder: (context, i) => _Bubble(
                          message:
                              thread.messages[thread.messages.length - 1 - i],
                        ),
                      ),
              ),
              const SizedBox(height: 16),
              if (_error != null) ...[
                InlineBanner(message: _error!),
                const SizedBox(height: 8),
              ],
              if (thread.canSend)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('chat-input'),
                        controller: _composer,
                        minLines: 1,
                        maxLines: 4,
                        maxLength: maxMessageLength,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _send(),
                        decoration: const InputDecoration(
                          hintText: 'Write a message',
                          counterText: '',
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      key: const Key('chat-send'),
                      onPressed: _sending ? null : _send,
                      icon: const Icon(Icons.send_rounded, size: 18),
                      label: const Text('Send'),
                    ),
                  ],
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final mine = message.mine;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Container(
          key: Key('message-${message.id}'),
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: mine ? AppColors.primary : AppColors.surfaceAlt,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: mine
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              Text(
                message.body,
                style: TextStyle(color: mine ? Colors.white : AppColors.text),
              ),
              const SizedBox(height: 4),
              Text(
                '${formatDateTime(message.createdAt)}'
                '${mine && message.readAt != null ? '  ·  Read' : ''}',
                style: TextStyle(
                  fontSize: 11,
                  color: mine ? Colors.white70 : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "SM" for Sarah Malik; "?" when there is no name.
String initialsOf(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
  if (parts.isEmpty) return '?';
  return parts.take(2).map((p) => p[0].toUpperCase()).join();
}
