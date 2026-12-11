import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import 'package:ai_buddy/core/errors/app_exception.dart';
import 'package:ai_buddy/core/errors/error_mapper.dart';
import 'package:ai_buddy/core/network/sse/sse_event.dart';

/// Opens Server-Sent Event streams over the app's Dio instance, so requests
/// get the same base URL, auth header and logging as every other call.
///
/// Uses POST with a JSON body (most SSE packages only support GET).
/// Cancelling the stream subscription cancels the HTTP request, which tells
/// the server to stop generating.
class SseClient {
  SseClient(this._dio, {required void Function() onUnauthorized})
      : _onUnauthorized = onUnauthorized;

  final Dio _dio;
  final void Function() _onUnauthorized;

  /// Max silence between chunks. The server pings every 15 s.
  static const Duration idleTimeout = Duration(seconds: 60);

  /// POSTs [data] to [path] and streams the events of the response.
  ///
  /// A non-200 response (validation error, 404, 409, 429, …) surfaces as an
  /// [AppException] error on the stream, with the server's message.
  Stream<SseEvent> post(String path, {Object? data}) {
    final cancelToken = CancelToken();
    StreamSubscription<SseEvent>? subscription;
    late final StreamController<SseEvent> controller;

    Future<void> fail(Object error, StackTrace stackTrace) async {
      if (controller.isClosed) return;
      controller.addError(ErrorMapper.map(error, stackTrace), stackTrace);
      await controller.close();
    }

    Future<void> start() async {
      try {
        final response = await _dio.post<ResponseBody>(
          path,
          data: data,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            receiveTimeout: idleTimeout,
            headers: <String, dynamic>{'Accept': 'text/event-stream'},
            // Read error bodies ourselves; they arrive as a stream too.
            validateStatus: (_) => true,
          ),
        );

        final body = response.data;
        final status = response.statusCode ?? 0;
        if (body == null) {
          throw const UnknownException(message: 'The server sent an empty response.');
        }
        if (status != 200) {
          throw await _errorFromBody(status, body, response.headers);
        }
        // The app may have cancelled while the request was in flight.
        if (cancelToken.isCancelled || controller.isClosed) return;

        subscription = decodeSse(body.stream).listen(
          controller.add,
          onError: (Object error, StackTrace stackTrace) => unawaited(fail(error, stackTrace)),
          onDone: () => unawaited(controller.close()),
        );
      } on Object catch (error, stackTrace) {
        await fail(error, stackTrace);
      }
    }

    controller = StreamController<SseEvent>(
      onListen: () => unawaited(start()),
      onCancel: () async {
        cancelToken.cancel('Stream cancelled by the app');
        await subscription?.cancel();
      },
    );
    return controller.stream;
  }

  Future<AppException> _errorFromBody(int status, ResponseBody body, Headers headers) async {
    Object? decoded;
    try {
      decoded = jsonDecode(await utf8.decodeStream(body.stream));
    } on Object {
      decoded = null; // Not JSON (e.g. a proxy's HTML error page).
    }
    if (status == 401) _onUnauthorized();
    return ErrorMapper.fromResponse(statusCode: status, data: decoded, headers: headers);
  }
}
