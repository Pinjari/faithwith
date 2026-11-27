import 'dart:convert';
import 'dart:typed_data';

import 'package:christian_companion_app/core/reply_feedback.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('chat stream reads fragmented UTF-8 events and uses a single authenticated request', () async {
    final dio = WorkerApi.createClient();
    final api = WorkerApi(dio, () async => 'test-id-token');
    final stages = <ChatStage>[];
    const turnId = '6b6c1289-e79a-4543-a459-674b7a06a119';
    const completion = {
      'reply': 'A quiet café.',
      'conversationId': 'session',
      'crisis': false,
      'citations': [],
    };
    var calls = 0;
    final bytes = utf8.encode(
      'event: status\ndata: {"stage":"preparing"}\n\n'
      'event: status\ndata: {"stage":"generating"}\n\n'
      ': keep-alive\n\n'
      'event: status\ndata: {"stage":"generating"}\n\n'
      'event: complete\ndata: ${jsonEncode(completion)}\n\n',
    );
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          calls++;
          expect(request.headers['Authorization'], 'Bearer test-id-token');
          expect(request.headers['Accept'], 'text/event-stream');
          expect(request.headers['X-Client-Turn-Id'], turnId);
          const headers = {
            'content-type': ['text/event-stream; charset=utf-8'],
          };
          handler.resolve(
            Response<ResponseBody>(
              requestOptions: request,
              statusCode: 200,
              headers: Headers.fromMap(headers),
              data: ResponseBody(
                Stream.fromIterable(
                  bytes.map((byte) => Uint8List.fromList([byte])),
                ),
                200,
                headers: headers,
              ),
            ),
          );
        },
      ),
    );
    final result = await api.streamChat(
      'Hello',
      clientTurnId: turnId,
      cancelToken: CancelToken(),
      onStage: stages.add,
    );
    expect(result, completion);
    expect(stages, [ChatStage.preparing, ChatStage.generating]);
    expect(calls, 1);
  });

  test('chat stream treats terminal failures and truncation as errors, and accepts legacy JSON in place', () async {
    final dio = WorkerApi.createClient();
    final api = WorkerApi(dio, () async => 'test-id-token');
    var contentType = 'text/event-stream';
    const status = 'event: status\ndata: {"stage":"preparing"}\n\n';
    var payload =
        '$status'
        'event: error\ndata: {"status":429}\n\n';
    var calls = 0;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          calls++;
          final headers = {
            'content-type': [contentType],
          };
          handler.resolve(
            Response<ResponseBody>(
              requestOptions: request,
              statusCode: 200,
              headers: Headers.fromMap(headers),
              data: ResponseBody.fromString(payload, 200, headers: headers),
            ),
          );
        },
      ),
    );
    Future<Json> chat() =>
        api.streamChat('Hello', cancelToken: CancelToken(), onStage: (_) {});
    await expectLater(
      chat(),
      throwsA(isA<ChatStreamError>().having((e) => e.status, 'status', 429)),
    );
    payload = status;
    await expectLater(chat(), throwsA(isA<FormatException>()));
    contentType = 'application/json';
    payload = '{"reply":"Legacy","conversationId":"session","crisis":false,"citations":[]}';
    expect((await chat())['reply'], 'Legacy');
    expect(
      calls,
      3,
      reason: 'no failure or legacy format triggers a second turn',
    );
  });

  test(
    'live client attaches the session token and encodes Worker contracts',
    () async {
      final dio = WorkerApi.createClient();
      final captured = <RequestOptions>[];
      final api = WorkerApi(dio, () async => 'test-id-token');
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            captured.add(request);
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: request,
                data: {'reply': 'Fixture'},
                statusCode: 200,
              ),
            );
          },
        ),
      );
      await api.chat(
        'Hello',
        conversationId: 'session',
        mood: 'Hopeful',
        language: 'en',
      );
      await api.vision([255, 216, 255], conversationId: 'session');
      await api.resolveScripture('Psalm 23:1');
      await api.saveProfile({'denomination': 'general'});
      expect(captured.map((r) => r.path), [
        '/v1/chat',
        '/v1/vision',
        '/v1/scripture/resolve',
        '/v1/profile',
      ]);
      for (final request in captured) {
        expect(
          request.headers['Authorization'],
          equals('Bearer test-id-token'),
        );
        expect(
          request.uri.host,
          'christian-companion-api.habitpause.workers.dev',
        );
        expect(request.followRedirects, isFalse);
      }
      expect(captured.first.data['mood'], 'hopeful');
      final form = captured[1].data as FormData;
      expect(form.files.single.key, 'image');
      expect(form.files.single.value.filename, 'study.jpg');
      expect(
        Map.fromEntries(form.fields),
        containsPair('conversationId', 'session'),
      );
      expect(captured.last.method, 'PUT');
      expect(captured[2].data, {'reference': 'Psalm 23:1'});
    },
  );

  test('live client stops requests when Firebase has no token', () async {
    final api = WorkerApi(WorkerApi.createClient(), () async => null);
    await expectLater(api.profile(), throwsA(isA<DioException>()));
  });

  test(
    'journal save errors separate the free cap from an edited save conflict',
    () {
      DioException failure(int status) => DioException(
        requestOptions: RequestOptions(path: '/v1/prayers'),
        type: DioExceptionType.badResponse,
        response: Response<dynamic>(
          requestOptions: RequestOptions(path: '/v1/prayers'),
          statusCode: status,
        ),
      );
      expect(prayerSaveError(failure(409)), contains('may already be saved'));
      expect(prayerSaveError(failure(409)), contains('were not applied'));
      expect(prayerSaveError(failure(403)), contains('journal is full'));
      expect(
        prayerSaveError(failure(500)),
        'Could not complete the request. Please try again.',
      );
    },
  );

  test('a reply report is confirmed only by 201 with a report id', () async {
    Future<Object?> outcome(int status) async {
      final dio = WorkerApi.createClient();
      final api = WorkerApi(dio, () async => 'test-id-token');
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) => handler.resolve(
            Response<Json>(
              requestOptions: request,
              statusCode: status,
              data: {'reportId': 'r1'},
            ),
          ),
        ),
      );
      try {
        return await api.reportReply(
          const ReplyReport(
            source: ReplySource.chat,
            reason: ReplyReportReason.harmful,
            replyText: 'A reply.',
          ),
        );
      } on FormatException catch (error) {
        return error;
      }
    }

    expect(await outcome(201), 'r1');
    expect(await outcome(200), isA<FormatException>());
    expect(await outcome(202), isA<FormatException>());
  });
}
