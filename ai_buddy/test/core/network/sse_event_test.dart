import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:ai_buddy/core/network/sse/sse_event.dart';

Stream<List<int>> chunks(List<String> parts) =>
    Stream<List<int>>.fromIterable(parts.map(utf8.encode));

void main() {
  test('decodes named events and their data', () async {
    final events = await decodeSse(
      chunks(['event: message_delta\ndata: {"delta":"Hi"}\n\n', 'event: done\ndata: {}\n\n']),
    ).toList();

    expect(events, const [
      SseEvent(event: 'message_delta', data: '{"delta":"Hi"}'),
      SseEvent(event: 'done', data: '{}'),
    ]);
  });

  test('handles events split across network chunks, even mid-line', () async {
    final events = await decodeSse(
      chunks(['eve', 'nt: a\nda', 'ta: hel', 'lo\n', '\n']),
    ).toList();

    expect(events, const [SseEvent(event: 'a', data: 'hello')]);
  });

  test('decodes UTF-8 characters split between chunks', () async {
    final bytes = utf8.encode('data: café ☕\n\n');
    // Split inside the multi-byte "é".
    final splitAt = bytes.indexOf(0xC3) + 1;
    final stream = Stream<List<int>>.fromIterable([
      bytes.sublist(0, splitAt),
      bytes.sublist(splitAt),
    ]);

    final events = await decodeSse(stream).toList();

    expect(events.single.data, 'café ☕');
  });

  test('ignores comments (heartbeats) and joins multi-line data', () async {
    final events = await decodeSse(
      chunks([': ping\n\n', 'data: line one\ndata: line two\n\n']),
    ).toList();

    expect(events, const [SseEvent(event: 'message', data: 'line one\nline two')]);
  });

  test('supports CRLF line endings, ids and a missing space after the colon', () async {
    final events = await decodeSse(chunks(['id: 7\r\nevent:x\r\ndata:y\r\n\r\n'])).toList();

    expect(events, const [SseEvent(event: 'x', data: 'y', id: '7')]);
  });

  test('skips events without data and an unterminated final event', () async {
    final events = await decodeSse(chunks(['event: empty\n\n', 'data: never finished'])).toList();

    expect(events, isEmpty);
  });
}
