import 'dart:convert';

/// One Server-Sent Event: `event:` name plus its (possibly multi-line) data.
class SseEvent {
  const SseEvent({required this.event, required this.data, this.id});

  /// Defaults to "message" when the server sends no `event:` line.
  final String event;
  final String data;
  final String? id;

  @override
  bool operator ==(Object other) =>
      other is SseEvent && other.event == event && other.data == data && other.id == id;

  @override
  int get hashCode => Object.hash(event, data, id);

  @override
  String toString() => 'SseEvent($event, $data)';
}

/// Decodes a `text/event-stream` byte stream into [SseEvent]s, following the
/// WHATWG format:
///
/// * lines are `field: value`; one space after the colon is optional
/// * several `data:` lines are joined with "\n"
/// * a blank line dispatches the event
/// * lines starting with ":" are comments (the server's heartbeat pings)
/// * `\n`, `\r\n` and `\r` line endings all work, and UTF-8 characters split
///   across network chunks are decoded correctly
///
/// Cancelling the returned stream cancels the byte stream.
Stream<SseEvent> decodeSse(Stream<List<int>> bytes) async* {
  String? event;
  String? id;
  final data = <String>[];

  await for (final line in const LineSplitter().bind(utf8.decoder.bind(bytes))) {
    if (line.isEmpty) {
      if (data.isNotEmpty) {
        yield SseEvent(event: event ?? 'message', data: data.join('\n'), id: id);
      }
      event = null;
      data.clear();
      continue;
    }
    if (line.startsWith(':')) continue;

    final colon = line.indexOf(':');
    final field = colon == -1 ? line : line.substring(0, colon);
    var value = colon == -1 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);

    switch (field) {
      case 'event':
        event = value;
      case 'data':
        data.add(value);
      case 'id':
        id = value;
      default:
        break; // `retry:` and unknown fields are ignored.
    }
  }
}
