import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:ai_buddy/core/config/env.dart';
import 'package:ai_buddy/core/network/network_providers.dart';
import 'package:ai_buddy/core/session/session_view_model.dart';
import 'package:ai_buddy/features/chat/data/models/chat_message.dart';
import 'package:ai_buddy/features/chat/data/models/chat_stream_event.dart';
import 'package:ai_buddy/features/chat/data/models/conversation.dart';
import 'package:ai_buddy/features/chat/data/repositories/api_chat_repository.dart';
import 'package:ai_buddy/features/chat/data/repositories/mock_chat_repository.dart';

/// Conversations and messages.
///
/// Futures throw an `AppException` on failure. Streams report failures as a
/// [ChatStreamFailed] event (or a stream error). Cancelling the stream
/// subscription stops generation: it closes the HTTP connection, and the
/// server then stops the OpenAI request and saves the partial reply.
abstract interface class ChatRepository {
  /// The signed-in user's conversations, most recent first.
  Future<List<Conversation>> listConversations();

  Future<Conversation> createConversation();

  /// Messages of one conversation, oldest first.
  Future<List<ChatMessage>> listMessages(String conversationId);

  /// Sends a user message and streams the AI reply.
  Stream<ChatStreamEvent> sendMessage({
    required String conversationId,
    required String content,
    required String clientMessageId,
  });

  /// Generates a failed or stopped assistant message again, in place.
  Stream<ChatStreamEvent> retryMessage({
    required String conversationId,
    required String messageId,
  });
}

/// The backend (REST + Server-Sent Events), or the in-app mock when built
/// with `--dart-define=USE_MOCK_CHAT=true`.
final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  // Recreated when the signed-in user changes, so nothing carries over
  // between accounts.
  ref.watch(currentUserProvider.select((user) => user?.id));
  debugPrint('useMockChat : ${Env.useMockChat}');
  if (Env.useMockChat) return MockChatRepository();
  return ApiChatRepository(
    api: ref.watch(apiClientProvider),
    sse: ref.watch(sseClientProvider),
  );
}, name: 'chatRepositoryProvider');
