import 'dart:convert';

import 'package:ai_buddy/core/network/api_client.dart';
import 'package:ai_buddy/core/network/api_endpoints.dart';
import 'package:ai_buddy/core/network/api_response.dart';
import 'package:ai_buddy/core/network/sse/sse_client.dart';
import 'package:ai_buddy/core/network/sse/sse_event.dart';
import 'package:ai_buddy/features/chat/data/models/chat_message.dart';
import 'package:ai_buddy/features/chat/data/models/chat_stream_event.dart';
import 'package:ai_buddy/features/chat/data/models/conversation.dart';
import 'package:ai_buddy/features/chat/data/repositories/chat_repository.dart';

/// [ChatRepository] backed by ai-buddy-api: REST for lists, Server-Sent
/// Events for streaming replies.
class ApiChatRepository implements ChatRepository {
  ApiChatRepository({required ApiClient api, required SseClient sse})
      : _api = api,
        _sse = sse;

  final ApiClient _api;
  final SseClient _sse;

  @override
  Future<List<Conversation>> listConversations() async {
    final response = await _api.get<List<Conversation>>(
      ApiEndpoints.conversations,
      parser: (json) => asJsonList(json).map(Conversation.fromJson).toList(),
    );
    return response.data;
  }

  @override
  Future<Conversation> createConversation() async {
    final response = await _api.post<Conversation>(
      ApiEndpoints.conversations,
      parser: (json) => Conversation.fromJson(asJsonMap(asJsonMap(json)['conversation'])),
    );
    return response.data;
  }

  @override
  Future<List<ChatMessage>> listMessages(String conversationId) async {
    final response = await _api.get<List<ChatMessage>>(
      ApiEndpoints.messages(conversationId),
      parser: (json) => asJsonList(json).map(ChatMessage.fromJson).toList(),
    );
    return response.data;
  }

  @override
  Stream<ChatStreamEvent> sendMessage({
    required String conversationId,
    required String content,
    required String clientMessageId,
  }) {
    return _stream(conversationId, <String, dynamic>{
      'content': content,
      'clientMessageId': clientMessageId,
    });
  }

  @override
  Stream<ChatStreamEvent> retryMessage({
    required String conversationId,
    required String messageId,
  }) {
    return _stream(conversationId, <String, dynamic>{'retryMessageId': messageId});
  }

  Stream<ChatStreamEvent> _stream(String conversationId, Map<String, dynamic> body) async* {
    final events = _sse.post(ApiEndpoints.messagesStream(conversationId), data: body);
    await for (final event in events) {
      final parsed = parseChatStreamEvent(event);
      if (parsed != null) yield parsed;
    }
  }
}

/// Maps one SSE event from the backend to a [ChatStreamEvent].
/// Unknown event names are ignored (returns null), for forward compatibility.
ChatStreamEvent? parseChatStreamEvent(SseEvent event) {
  Map<String, dynamic> payload() => asJsonMap(jsonDecode(event.data));

  switch (event.event) {
    case 'message_start':
      final data = payload();
      final user = data['userMessage'];
      return ChatStreamEvent.started(
        userMessage: user == null ? null : ChatMessage.fromJson(asJsonMap(user)),
        assistantMessageId: data['assistantMessageId'] as String,
      );
    case 'message_delta':
      final data = payload();
      return ChatStreamEvent.delta(
        messageId: data['messageId'] as String,
        text: data['delta'] as String,
      );
    case 'message_complete':
      final data = payload();
      final conversation = data['conversation'];
      return ChatStreamEvent.completed(
        message: ChatMessage.fromJson(asJsonMap(data['message'])),
        conversation: conversation == null ? null : Conversation.fromJson(asJsonMap(conversation)),
      );
    case 'error':
      final data = payload();
      return ChatStreamEvent.failed(
        error: MessageError(
          code: data['code'] as String? ?? 'UNKNOWN_ERROR',
          message: data['message'] as String? ?? 'Something went wrong. Please try again.',
        ),
        messageId: data['messageId'] as String?,
        retryable: data['retryable'] as bool? ?? true,
      );
    default:
      return null;
  }
}
