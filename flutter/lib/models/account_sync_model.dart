import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as raw_http;

class ServerPolicy {
  final bool requireLogin;
  final bool allowRegistration;
  final bool sameAccountPasswordless;
  final String siteTitle;
  final bool loaded;

  const ServerPolicy({
    this.requireLogin = false,
    this.allowRegistration = false,
    this.sameAccountPasswordless = true,
    this.siteTitle = '',
    this.loaded = false,
  });

  factory ServerPolicy.fromJson(Map<String, dynamic> json) {
    return ServerPolicy(
      requireLogin: json['require_login'] == true,
      allowRegistration: json['allow_registration'] == true,
      sameAccountPasswordless: json['same_account_passwordless'] != false,
      siteTitle: (json['site_title'] ?? '').toString(),
      loaded: true,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ServerPolicy &&
        other.requireLogin == requireLogin &&
        other.allowRegistration == allowRegistration &&
        other.sameAccountPasswordless == sameAccountPasswordless &&
        other.siteTitle == siteTitle &&
        other.loaded == loaded;
  }

  @override
  int get hashCode => Object.hash(
        requireLogin,
        allowRegistration,
        sameAccountPasswordless,
        siteTitle,
        loaded,
      );
}

class SyncedRemark {
  final String peerId;
  final String alias;
  final String note;
  final int revision;
  final int updatedAt;

  const SyncedRemark({
    required this.peerId,
    required this.alias,
    required this.note,
    this.revision = 0,
    this.updatedAt = 0,
  });

  factory SyncedRemark.fromJson(Map<String, dynamic> json) {
    return SyncedRemark(
      peerId: (json['peer_id'] ?? '').toString(),
      alias: (json['alias'] ?? '').toString(),
      note: (json['note'] ?? '').toString(),
      revision: json['revision'] is int ? json['revision'] as int : 0,
      updatedAt: json['updated_at'] is int ? json['updated_at'] as int : 0,
    );
  }
}

class SyncEventEnvelope {
  final String eventType;
  final int revision;
  final Map<String, dynamic> payload;

  const SyncEventEnvelope({
    required this.eventType,
    this.revision = 0,
    this.payload = const {},
  });

  static SyncEventEnvelope? parseSseFrame(String eventName, String data) {
    final trimmed = data.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, dynamic>) return null;
      final type =
          (decoded['event_type'] ?? eventName).toString().trim();
      if (type.isEmpty) return null;
      final rev = decoded['revision'] is int ? decoded['revision'] as int : 0;
      final payload = decoded['payload'] is Map<String, dynamic>
          ? decoded['payload'] as Map<String, dynamic>
          : decoded;
      return SyncEventEnvelope(
        eventType: type,
        revision: rev,
        payload: payload,
      );
    } catch (_) {
      return null;
    }
  }
}

class AccountSyncService {
  final Rx<ServerPolicy> policy = const ServerPolicy().obs;
  final RxBool liveConnected = false.obs;

  final void Function(SyncedRemark remark)? onRemarkUpdated;
  final Future<void> Function()? onDevicesUpdated;
  final Future<void> Function()? onAbUpdated;
  final Future<void> Function()? onUnauthorized;
  final raw_http.Client Function() _clientFactory;
  final Future<raw_http.Response> Function(Uri url,
      {Map<String, String>? headers})? _httpGet;
  final Future<raw_http.Response> Function(Uri url,
      {Map<String, String>? headers, Object? body})? _httpPut;

  int _generation = 0;
  int _revision = 0;
  raw_http.Client? _activeClient;

  AccountSyncService({
    this.onRemarkUpdated,
    this.onDevicesUpdated,
    this.onAbUpdated,
    this.onUnauthorized,
    raw_http.Client Function()? clientFactory,
    Future<raw_http.Response> Function(Uri url,
            {Map<String, String>? headers})?
        httpGet,
    Future<raw_http.Response> Function(Uri url,
            {Map<String, String>? headers, Object? body})?
        httpPut,
  })  : _clientFactory = clientFactory ?? raw_http.Client.new,
        _httpGet = httpGet,
        _httpPut = httpPut;

  Future<raw_http.Response> _get(Uri url,
      {Map<String, String>? headers, required Duration timeout}) async {
    final getter = _httpGet;
    if (getter != null) {
      return getter(url, headers: headers).timeout(timeout);
    }
    final client = _clientFactory();
    try {
      return await client.get(url, headers: headers).timeout(timeout);
    } finally {
      client.close();
    }
  }

  Future<raw_http.Response> _put(Uri url,
      {Map<String, String>? headers,
      Object? body,
      required Duration timeout}) async {
    final putter = _httpPut;
    if (putter != null) {
      return putter(url, headers: headers, body: body).timeout(timeout);
    }
    final client = _clientFactory();
    try {
      return await client
          .put(url, headers: headers, body: body)
          .timeout(timeout);
    } finally {
      client.close();
    }
  }

  int get revision => _revision;

  void resetPolicy() {
    policy.value = const ServerPolicy();
  }

  void stop() {
    _generation++;
    _revision = 0;
    liveConnected.value = false;
    final client = _activeClient;
    _activeClient = null;
    client?.close();
  }

  Future<ServerPolicy?> fetchServerInfo(String apiServer) async {
    final base = _normalizeBase(apiServer);
    if (base.isEmpty) {
      resetPolicy();
      return null;
    }
    try {
      final resp = await _get(
        Uri.parse('$base/api/server-info'),
        timeout: const Duration(seconds: 6),
      );
      if (resp.statusCode != 200) {
        return null;
      }
      final body = jsonDecode(utf8.decode(resp.bodyBytes));
      if (body is! Map<String, dynamic>) return null;
      if (!body.containsKey('require_login')) return null;
      final next = ServerPolicy.fromJson(body);
      policy.value = next;
      return next;
    } catch (e) {
      debugPrint('fetchServerInfo failed: $e');
      return null;
    }
  }

  void start({required String apiServer, required String token}) {
    final base = _normalizeBase(apiServer);
    final tok = token.trim();
    if (base.isEmpty || tok.isEmpty) {
      stop();
      return;
    }
    stop();
    final generation = _generation;
    unawaited(_runLoop(generation, base, tok));
  }

  Future<void> _runLoop(int generation, String base, String token) async {
    var backoffSecs = 2;
    var preferPoll = false;
    var pollRounds = 0;

    final ok = await _fetchSyncState(generation, base, token);
    if (generation != _generation) return;
    if (!ok) {
      // May be an older hbbs without /api/sync/state; retry gently later.
      await Future.delayed(const Duration(seconds: 15));
      if (generation != _generation) return;
    }

    while (generation == _generation) {
      if (!preferPoll) {
        final result = await _connectSse(generation, base, token);
        if (generation != _generation) return;
        liveConnected.value = false;
        if (result == _SyncTransportOutcome.unauthorized) {
          await onUnauthorized?.call();
          return;
        }
        if (result == _SyncTransportOutcome.unsupported) {
          preferPoll = true;
          pollRounds = 0;
        } else {
          preferPoll = true;
          pollRounds = 0;
          await Future.delayed(Duration(seconds: backoffSecs));
          backoffSecs = (backoffSecs * 2).clamp(2, 15);
        }
      } else {
        final result = await _longPollOnce(generation, base, token);
        if (generation != _generation) return;
        if (result == _SyncTransportOutcome.unauthorized) {
          await onUnauthorized?.call();
          return;
        }
        if (result == _SyncTransportOutcome.ok) {
          backoffSecs = 2;
          pollRounds++;
          // Periodically retry SSE so real-time push resumes after transient issues.
          if (pollRounds >= 3) {
            preferPoll = false;
            pollRounds = 0;
          }
        } else {
          await Future.delayed(Duration(seconds: backoffSecs));
          backoffSecs = (backoffSecs * 2).clamp(2, 15);
          if (result == _SyncTransportOutcome.unsupported) {
            await Future.delayed(const Duration(seconds: 20));
          }
        }
      }
    }
  }

  Future<bool> _fetchSyncState(
      int generation, String base, String token) async {
    try {
      final resp = await _get(
        Uri.parse('$base/api/sync/state'),
        headers: {'Authorization': 'Bearer $token'},
        timeout: const Duration(seconds: 8),
      );
      if (generation != _generation) return false;
      if (resp.statusCode == 401) {
        await onUnauthorized?.call();
        return false;
      }
      if (resp.statusCode != 200) return false;
      final body = jsonDecode(utf8.decode(resp.bodyBytes));
      if (body is! Map<String, dynamic>) return false;
      if (body['revision'] is int) {
        _revision = body['revision'] as int;
      }
      _applySettingsMap(body['settings']);
      _applyRemarksList(body['remarks']);
      return true;
    } catch (e) {
      debugPrint('fetchSyncState failed: $e');
      return false;
    }
  }

  Future<_SyncTransportOutcome> _connectSse(
      int generation, String base, String token) async {
    final client = _clientFactory();
    _activeClient = client;
    try {
      final req = raw_http.Request('GET', Uri.parse('$base/api/sync/events'));
      req.headers['Authorization'] = 'Bearer $token';
      req.headers['Accept'] = 'text/event-stream';
      req.headers['Cache-Control'] = 'no-cache';

      final streamed = await client.send(req).timeout(const Duration(seconds: 10));
      if (generation != _generation) return _SyncTransportOutcome.stopped;
      if (streamed.statusCode == 401) {
        return _SyncTransportOutcome.unauthorized;
      }
      if (streamed.statusCode == 404 || streamed.statusCode == 405) {
        return _SyncTransportOutcome.unsupported;
      }
      if (streamed.statusCode != 200) {
        return _SyncTransportOutcome.error;
      }

      liveConnected.value = true;
      var eventName = '';
      final dataLines = <String>[];

      final lines = streamed.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter());

      await for (final line in lines) {
        if (generation != _generation) return _SyncTransportOutcome.stopped;
        if (line.isEmpty) {
          if (dataLines.isNotEmpty) {
            final envelope = SyncEventEnvelope.parseSseFrame(
              eventName,
              dataLines.join('\n'),
            );
            if (envelope != null) {
              await _handleEvent(generation, base, token, envelope);
            }
          }
          eventName = '';
          dataLines.clear();
          continue;
        }
        if (line.startsWith(':')) {
          continue;
        }
        if (line.startsWith('event:')) {
          eventName = line.substring(6).trim();
        } else if (line.startsWith('data:')) {
          var payloadLine = line.substring(5);
          if (payloadLine.startsWith(' ')) {
            payloadLine = payloadLine.substring(1);
          }
          dataLines.add(payloadLine);
        }
      }
      return _SyncTransportOutcome.disconnected;
    } catch (e) {
      if (generation != _generation) return _SyncTransportOutcome.stopped;
      debugPrint('SSE sync error: $e');
      return _SyncTransportOutcome.error;
    } finally {
      if (identical(_activeClient, client)) {
        _activeClient = null;
      }
      client.close();
    }
  }

  Future<_SyncTransportOutcome> _longPollOnce(
      int generation, String base, String token) async {
    final client = _clientFactory();
    _activeClient = client;
    try {
      final uri = Uri.parse('$base/api/sync/poll').replace(queryParameters: {
        'since': '$_revision',
        'timeout': '20',
      });
      final resp = await client.get(
        uri,
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 30));
      if (generation != _generation) return _SyncTransportOutcome.stopped;
      if (resp.statusCode == 401) return _SyncTransportOutcome.unauthorized;
      if (resp.statusCode == 404 || resp.statusCode == 405) {
        return _SyncTransportOutcome.unsupported;
      }
      if (resp.statusCode != 200) return _SyncTransportOutcome.error;

      final body = jsonDecode(utf8.decode(resp.bodyBytes));
      if (body is! Map<String, dynamic>) return _SyncTransportOutcome.error;
      if (body['revision'] is int) {
        final rev = body['revision'] as int;
        if (rev > _revision) _revision = rev;
      }
      _applySettingsMap(body['settings']);
      _applyRemarksList(body['remarks']);

      final ev = body['event'];
      if (ev is Map<String, dynamic>) {
        final evType = (ev['event_type'] ?? '').toString();
        if (evType == 'devices_updated') {
          await onDevicesUpdated?.call();
        } else if (evType == 'ab_updated') {
          await onAbUpdated?.call();
        }
      }
      return _SyncTransportOutcome.ok;
    } catch (e) {
      if (generation != _generation) return _SyncTransportOutcome.stopped;
      debugPrint('Long-poll sync error: $e');
      return _SyncTransportOutcome.error;
    } finally {
      if (identical(_activeClient, client)) {
        _activeClient = null;
      }
      client.close();
    }
  }

  Future<void> _handleEvent(
    int generation,
    String base,
    String token,
    SyncEventEnvelope envelope,
  ) async {
    if (generation != _generation) return;
    final previousRevision = _revision;
    if (envelope.revision > _revision) {
      _revision = envelope.revision;
    }
    switch (envelope.eventType) {
      case 'connected':
        liveConnected.value = true;
        if (envelope.revision > previousRevision) {
          await _fetchSyncState(generation, base, token);
        }
        break;
      case 'remark_updated':
        final remark = SyncedRemark.fromJson(envelope.payload);
        if (remark.peerId.isNotEmpty) {
          onRemarkUpdated?.call(remark);
        }
        break;
      case 'devices_updated':
        await onDevicesUpdated?.call();
        break;
      case 'ab_updated':
        await onAbUpdated?.call();
        break;
      case 'settings_updated':
        _applySettingsMap(envelope.payload);
        break;
      case 'resync':
        await _fetchSyncState(generation, base, token);
        await onDevicesUpdated?.call();
        await onAbUpdated?.call();
        break;
      default:
        break;
    }
  }

  Future<SyncedRemark?> pushRemark({
    required String apiServer,
    required String token,
    required String peerId,
    String? alias,
    String? note,
  }) async {
    final base = _normalizeBase(apiServer);
    final tok = token.trim();
    final id = peerId.trim();
    if (base.isEmpty || tok.isEmpty || id.isEmpty) return null;
    if (alias == null && note == null) return null;

    final payload = <String, dynamic>{};
    if (alias != null) payload['alias'] = alias;
    if (note != null) payload['note'] = note;

    try {
      final uri = Uri.parse('$base/api/remarks/${Uri.encodeComponent(id)}');
      final resp = await _put(
        uri,
        headers: {
          'Authorization': 'Bearer $tok',
          'Content-Type': 'application/json',
        },
        body: jsonEncode(payload),
        timeout: const Duration(seconds: 8),
      );
      if (resp.statusCode != 200) return null;
      final body = jsonDecode(utf8.decode(resp.bodyBytes));
      if (body is! Map<String, dynamic>) return null;
      if (body['revision'] is int) {
        final rev = body['revision'] as int;
        if (rev > _revision) _revision = rev;
      }
      final remJson = body['remark'];
      if (remJson is Map<String, dynamic>) {
        final remark = SyncedRemark.fromJson(remJson);
        if (remark.peerId.isNotEmpty) {
          onRemarkUpdated?.call(remark);
          return remark;
        }
      }
      return null;
    } catch (e) {
      debugPrint('pushRemark failed: $e');
      return null;
    }
  }

  void _applySettingsMap(dynamic raw) {
    if (raw is Map<String, dynamic> && raw.containsKey('require_login')) {
      policy.value = ServerPolicy.fromJson(raw);
    }
  }

  void _applyRemarksList(dynamic raw) {
    if (raw is! List) return;
    for (final item in raw) {
      if (item is Map<String, dynamic>) {
        final remark = SyncedRemark.fromJson(item);
        if (remark.peerId.isNotEmpty) {
          onRemarkUpdated?.call(remark);
        }
      }
    }
  }

  static String _normalizeBase(String apiServer) {
    var trimmed = apiServer.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }
}

enum _SyncTransportOutcome {
  ok,
  disconnected,
  unauthorized,
  unsupported,
  error,
  stopped,
}
