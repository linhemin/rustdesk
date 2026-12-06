import 'dart:async';
import 'dart:convert';

import 'package:flutter_hbb/models/account_sync_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('ServerPolicy', () {
    test('parses server-info JSON fields', () {
      final policy = ServerPolicy.fromJson({
        'require_login': true,
        'allow_registration': true,
        'same_account_passwordless': false,
        'site_title': 'My ID Server',
      });
      expect(policy.loaded, isTrue);
      expect(policy.requireLogin, isTrue);
      expect(policy.allowRegistration, isTrue);
      expect(policy.sameAccountPasswordless, isFalse);
      expect(policy.siteTitle, 'My ID Server');
    });
  });

  group('SyncEventEnvelope', () {
    test('parses SSE frame with payload and revision', () {
      final ev = SyncEventEnvelope.parseSseFrame(
        'remark_updated',
        jsonEncode({
          'event_type': 'remark_updated',
          'revision': 7,
          'payload': {
            'peer_id': '123456789',
            'alias': 'Office Mac',
            'note': 'Studio desk',
          },
        }),
      );
      expect(ev, isNotNull);
      expect(ev!.eventType, 'remark_updated');
      expect(ev.revision, 7);
      expect(ev.payload['peer_id'], '123456789');
      expect(ev.payload['alias'], 'Office Mac');
    });
  });

  group('AccountSyncService', () {
    test('fetchServerInfo updates policy and tolerates legacy 404', () async {
      final service = AccountSyncService(
        clientFactory: () => MockClient((req) async {
          if (req.url.path == '/api/server-info') {
            return http.Response(
              jsonEncode({
                'require_login': true,
                'allow_registration': false,
                'same_account_passwordless': true,
                'site_title': 'Corp hbbs',
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('not found', 404);
        }),
      );

      final policy = await service.fetchServerInfo('http://127.0.0.1:21114/');
      expect(policy, isNotNull);
      expect(service.policy.value.requireLogin, isTrue);
      expect(service.policy.value.siteTitle, 'Corp hbbs');

      final legacyService = AccountSyncService(
        clientFactory: () => MockClient((_) async => http.Response('', 404)),
      );
      final legacy = await legacyService.fetchServerInfo('http://127.0.0.1:21114');
      expect(legacy, isNull);
      expect(legacyService.policy.value.requireLogin, isFalse);
    });

    test('delivers initial state and live SSE remark/device/ab/settings updates',
        () async {
      final remarks = <SyncedRemark>[];
      var devicesHits = 0;
      var abHits = 0;
      final remarkReceived = Completer<void>();

      final sseController = StreamController<List<int>>();

      final service = AccountSyncService(
        onRemarkUpdated: (r) {
          remarks.add(r);
          if (r.peerId == '999888777' &&
              r.alias == 'Synced Live' &&
              !remarkReceived.isCompleted) {
            remarkReceived.complete();
          }
        },
        onDevicesUpdated: () async => devicesHits++,
        onAbUpdated: () async => abHits++,
        clientFactory: () => MockClient.streaming((req, _) async {
          if (req.url.path == '/api/sync/state') {
            expect(req.headers['Authorization'], 'Bearer tok-123');
            final bytes = utf8.encode(jsonEncode({
              'revision': 3,
              'settings': {
                'require_login': true,
                'allow_registration': false,
                'same_account_passwordless': true,
              },
              'remarks': [
                {
                  'peer_id': '111222333',
                  'alias': 'Initial Alias',
                  'note': 'Initial Note',
                  'revision': 3,
                  'updated_at': 1700000000,
                }
              ],
            }));
            return http.StreamedResponse(Stream.value(bytes), 200);
          }
          if (req.url.path == '/api/sync/events') {
            expect(req.headers['Authorization'], 'Bearer tok-123');
            return http.StreamedResponse(sseController.stream, 200);
          }
          return http.StreamedResponse(const Stream.empty(), 404);
        }),
      );

      service.start(apiServer: 'http://127.0.0.1:21114', token: 'tok-123');

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(service.policy.value.requireLogin, isTrue);
      expect(remarks.length, 1);
      expect(remarks.first.alias, 'Initial Alias');

      sseController.add(utf8.encode(
        'event: connected\ndata: {"revision":3}\n\n'
        'event: devices_updated\ndata: {"event_type":"devices_updated","revision":4,"payload":{}}\n\n'
        'event: ab_updated\ndata: {"event_type":"ab_updated","revision":5,"payload":{}}\n\n'
        'event: settings_updated\ndata: {"event_type":"settings_updated","revision":6,"payload":{"require_login":false,"allow_registration":true,"same_account_passwordless":true}}\n\n'
        'event: remark_updated\ndata: {"event_type":"remark_updated","revision":7,"payload":{"peer_id":"999888777","alias":"Synced Live","note":"Updated from phone"}}\n\n',
      ));

      await remarkReceived.future.timeout(const Duration(seconds: 3));
      expect(service.liveConnected.value, isTrue);
      expect(devicesHits, 1);
      expect(abHits, 1);
      expect(service.policy.value.requireLogin, isFalse);
      expect(service.policy.value.allowRegistration, isTrue);
      expect(service.revision, 7);
      expect(remarks.last.peerId, '999888777');
      expect(remarks.last.alias, 'Synced Live');
      expect(remarks.last.note, 'Updated from phone');

      service.stop();
      await sseController.close();
    });

    test('falls back to long-poll when SSE endpoint is unsupported', () async {
      final remarks = <SyncedRemark>[];
      final pollDone = Completer<void>();

      final service = AccountSyncService(
        onRemarkUpdated: (r) {
          remarks.add(r);
          if (r.peerId == '555666777' && !pollDone.isCompleted) {
            pollDone.complete();
          }
        },
        clientFactory: () => MockClient((req) async {
          if (req.url.path == '/api/sync/state') {
            return http.Response(
              jsonEncode({'revision': 1, 'remarks': []}),
              200,
            );
          }
          if (req.url.path == '/api/sync/events') {
            return http.Response('not supported', 404);
          }
          if (req.url.path == '/api/sync/poll') {
            return http.Response(
              jsonEncode({
                'revision': 2,
                'remarks': [
                  {
                    'peer_id': '555666777',
                    'alias': 'Polled Device',
                    'note': 'From poll',
                  }
                ],
              }),
              200,
            );
          }
          return http.Response('', 404);
        }),
      );

      service.start(apiServer: 'http://127.0.0.1:21114', token: 'tok-poll');
      await pollDone.future.timeout(const Duration(seconds: 3));
      expect(remarks.last.alias, 'Polled Device');
      expect(service.revision, 2);
      service.stop();
    });

    test('pushRemark sends PUT /api/remarks/:peer_id and emits updated remark',
        () async {
      SyncedRemark? pushed;
      final service = AccountSyncService(
        onRemarkUpdated: (r) => pushed = r,
        clientFactory: () => MockClient((req) async {
          expect(req.method, 'PUT');
          expect(req.url.path, '/api/remarks/123456789');
          expect(req.headers['Authorization'], 'Bearer tok-put');
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['alias'], 'Home Desktop');
          return http.Response(
            jsonEncode({
              'revision': 10,
              'remark': {
                'peer_id': '123456789',
                'alias': 'Home Desktop',
                'note': '',
                'revision': 10,
              }
            }),
            200,
          );
        }),
      );

      final result = await service.pushRemark(
        apiServer: 'http://127.0.0.1:21114',
        token: 'tok-put',
        peerId: '123456789',
        alias: 'Home Desktop',
      );
      expect(result, isNotNull);
      expect(result!.alias, 'Home Desktop');
      expect(pushed?.peerId, '123456789');
      expect(service.revision, 10);
    });

    test('SSE connected event with newer revision triggers state catch-up',
        () async {
      var stateCalls = 0;
      final catchupDone = Completer<void>();
      final sseController = StreamController<List<int>>();

      final service = AccountSyncService(
        onRemarkUpdated: (r) {
          if (r.peerId == '777888999' &&
              r.alias == 'Caught Up' &&
              !catchupDone.isCompleted) {
            catchupDone.complete();
          }
        },
        clientFactory: () => MockClient.streaming((req, _) async {
          if (req.url.path == '/api/sync/state') {
            stateCalls++;
            final body = stateCalls == 1
                ? {'revision': 2, 'remarks': []}
                : {
                    'revision': 5,
                    'remarks': [
                      {
                        'peer_id': '777888999',
                        'alias': 'Caught Up',
                        'note': '',
                        'revision': 5,
                      }
                    ],
                  };
            return http.StreamedResponse(
                Stream.value(utf8.encode(jsonEncode(body))), 200);
          }
          if (req.url.path == '/api/sync/events') {
            return http.StreamedResponse(sseController.stream, 200);
          }
          return http.StreamedResponse(const Stream.empty(), 404);
        }),
      );

      service.start(apiServer: 'http://127.0.0.1:21114', token: 'tok-gap');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      sseController.add(utf8.encode('event: connected\ndata: {"revision":5}\n\n'));
      await catchupDone.future.timeout(const Duration(seconds: 3));
      expect(stateCalls, 2);
      expect(service.revision, 5);

      service.stop();
      await sseController.close();
    });
  });
}
