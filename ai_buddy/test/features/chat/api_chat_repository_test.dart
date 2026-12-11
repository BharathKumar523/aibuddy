import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_buddy/core/errors/app_exception.dart';
import 'package:ai_buddy/core/network/api_client.dart';
import 'package:ai_buddy/core/network/interceptors/auth_interceptor.dart';
import 'package:ai_buddy/core/network/sse/sse_client.dart';
import 'package:ai_buddy/core/network/sse/sse_event.dart';
import 'package:ai_buddy/features/chat/data/models/chat_message.dart';
import 'package:ai_buddy/features/chat/data/models/chat_stream_event.dart';
import 'package:ai_buddy/features/chat/data/repositories/api_chat_repository.dart';

import '../../helpers/fakes.dart';
import '../../helpers/stub_http_adapter.dart';

const conversationJson = <String, dynamic>{
  'id': 'c1',
  'title': 'Hello',
  'createdAt': '2026-11-11T10:00:00.000Z',
  'updatedAt': '2026-11-11T10:00:00.000Z',
  'lastMessageAt': '2026-11-11T10:00:05.000Z',
  'messageCount': 2,
};

Map<String, dynamic> messageJson(String id, String role, String content, {String status = 'completed'}) =>
    <String, dynamic>{
      'id': id,
      'conversationId': 'c1',
      'role': role,
      'content': content,
      'status': status,
      'createdAt': '2026-11-11T10:00:00.000Z',
      'updatedAt': '2026-11-11T10:00:00.000Z',
      'model': 'gpt-6-luna',
      'tokenUsage': {'prompt': 10, 'completion': 5, 'total': 15},
    };

String sseEvent(String name, Object data) => 'event: $name\ndata: ${jsonEncode(data)}\n\n';

Map<String, dynamic> ok(Object data) => <String, dynamic>{'success': true, 'data': data};

void main() {
  late FakeTokenStorage storage;
  late int unauthorizedCalls;

  (ApiChatRepository, StubHttpAdapter) build(Map<String, (int, Object?)> routes) {
    final adapter = StubHttpAdapter(routes);
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test/api'))
      ..httpClientAdapter = adapter
      ..interceptors.add(AuthInterceptor(tokenStorage: storage, onUnauthorized: () {}));
    final repository = ApiChatRepository(
      api: ApiClient(dio),
      sse: SseClient(dio, onUnauthorized: () => unauthorizedCalls++),
    );
    return (repository, adapter);
  }

  setUp(() {
    storage = FakeTokenStorage(token: 'jwt-1');
    unauthorizedCalls = 0;
  });

  group('REST', () {
    test('lists conversations', () async {
      final (repository, _) = build({
        'GET /conversations': (200, ok([conversationJson])),
      });

      final conversations = await repository.listConversations();

      expect(conversations.single.title, 'Hello');
      expect(conversations.single.lastMessageAt, DateTime.utc(2026, 11, 11, 10, 0, 5));
    });

    test('creates a conversation', () async {
      final (repository, adapter) = build({
        'POST /conversations': (201, ok({'conversation': conversationJson})),
      });

      final conversation = await repository.createConversation();

      expect(conversation.id, 'c1');
      expect(adapter.requests.single.headers['Authorization'], 'Bearer jwt-1');
    });

    test('lists messages, ignoring fields the app does not use', () async {
      final (repository, _) = build({
        'GET /conversations/c1/messages': (
          200,
          ok([messageJson('m1', 'user', 'Hi'), messageJson('m2', 'assistant', 'Hello!')]),
        ),
      });

      final messages = await repository.listMessages('c1');

      expect(messages.map((m) => m.role), [MessageRole.user, MessageRole.assistant]);
      expect(messages.last.content, 'Hello!');
    });
  });

  group('streaming', () {
    test('maps every server event and sends the message body', () async {
      final body = [
        sseEvent('message_start', {
          'conversationId': 'c1',
          'userMessage': {...messageJson('m1', 'user', 'Hi'), 'clientMessageId': 'client-1'},
          'assistantMessageId': 'm2',
        }),
        ': ping\n\n',
        sseEvent('message_delta', {'messageId': 'm2', 'delta': 'Hel'}),
        sseEvent('message_delta', {'messageId': 'm2', 'delta': 'lo'}),
        sseEvent('some_future_event', {'x': 1}),
        sseEvent('message_complete', {
          'message': messageJson('m2', 'assistant', 'Hello'),
          'usage': {'prompt': 10, 'completion': 5, 'total': 15},
          'conversation': conversationJson,
        }),
      ].join();
      final (repository, adapter) = build({
        'POST /conversations/c1/messages/stream': (200, RawBody(body)),
      });

      final events = await repository
          .sendMessage(conversationId: 'c1', content: 'Hi', clientMessageId: 'client-1')
          .toList();

      expect(events, hasLength(4), reason: 'ping and unknown events are skipped');
      final started = events[0] as ChatStreamStarted;
      expect(started.userMessage?.clientMessageId, 'client-1');
      expect(started.assistantMessageId, 'm2');
      expect(events[1], const ChatStreamEvent.delta(messageId: 'm2', text: 'Hel'));
      expect(events[2], const ChatStreamEvent.delta(messageId: 'm2', text: 'lo'));
      final completed = events[3] as ChatStreamCompleted;
      expect(completed.message.content, 'Hello');
      expect(completed.conversation?.title, 'Hello');

      final request = adapter.requests.single;
      expect(request.data, {'content': 'Hi', 'clientMessageId': 'client-1'});
      expect(request.headers['Authorization'], 'Bearer jwt-1');
      expect(request.headers['Accept'], 'text/event-stream');
    });

    test('retry sends only the message id; an error event maps to failed', () async {
      final body = [
        sseEvent('message_start', {'conversationId': 'c1', 'userMessage': null, 'assistantMessageId': 'm2'}),
        sseEvent('error', {
          'code': 'AI_RATE_LIMITED',
          'message': 'The AI service is busy right now.',
          'messageId': 'm2',
          'retryable': true,
        }),
      ].join();
      final (repository, adapter) = build({
        'POST /conversations/c1/messages/stream': (200, RawBody(body)),
      });

      final events = await repository.retryMessage(conversationId: 'c1', messageId: 'm2').toList();

      expect((events.first as ChatStreamStarted).userMessage, isNull);
      final failed = events.last as ChatStreamFailed;
      expect(failed.error.code, 'AI_RATE_LIMITED');
      expect(failed.messageId, 'm2');
      expect(adapter.requests.single.data, {'retryMessageId': 'm2'});
    });

    test('a JSON error before streaming becomes an AppException', () async {
      final (repository, _) = build({
        'POST /conversations/c1/messages/stream': (
          409,
          {
            'success': false,
            'error': {'code': 'CONVERSATION_BUSY', 'message': 'A reply is already being generated.'},
          },
        ),
      });

      await expectLater(
        repository.sendMessage(conversationId: 'c1', content: 'Hi', clientMessageId: 'x'),
        emitsError(
          isA<ConflictException>()
              .having((e) => e.code, 'code', 'CONVERSATION_BUSY')
              .having((e) => e.message, 'message', 'A reply is already being generated.'),
        ),
      );
    });

    test('a 401 signs the user out', () async {
      final (repository, _) = build({
        'POST /conversations/c1/messages/stream': (
          401,
          {
            'success': false,
            'error': {'code': 'TOKEN_EXPIRED', 'message': 'Your session has expired.'},
          },
        ),
      });

      await expectLater(
        repository.sendMessage(conversationId: 'c1', content: 'Hi', clientMessageId: 'x'),
        emitsError(isA<UnauthorizedException>()),
      );
      expect(unauthorizedCalls, 1);
    });
  });

  test('parseChatStreamEvent ignores unknown event names', () {
    expect(parseChatStreamEvent(const SseEvent(event: 'whatever', data: '{}')), isNull);
  });
}
