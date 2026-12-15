import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Service extends Fake implements RustdeskImpl {
  Map<String, dynamic> options = {'audio-input': 'Original'};
  int installRequests = 0;
  bool get requestedInstall => installRequests > 0;
  bool authorized = true;

  @override
  bool mainIsInstalled({dynamic hint}) => true;
  @override
  bool isOutgoingOnly({dynamic hint}) => false;
  @override
  bool isCustomClient({dynamic hint}) => false;
  @override
  Future<bool> mainCheckSuperUserPermission({dynamic hint}) async => authorized;
  @override
  String mainGetOptionsSync({dynamic hint}) => jsonEncode(options);
  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async =>
      options[key] ?? '';
  @override
  Future<void> mainSetOptions({required String json, dynamic hint}) async {
    options = jsonDecode(json);
  }

  @override
  Future<void> mainSetOption({
    required String key,
    required String value,
    dynamic hint,
  }) async {
    if (key == kOptionStopService && value == 'Y') {
      fail('Legacy stop uninstalls the launchd jobs');
    }
    options[key] = value;
  }

  @override
  bool mainIsInstalledDaemon({required bool prompt, dynamic hint}) {
    if (prompt) installRequests++;
    return false;
  }
}

void main() {
  if (!Platform.isMacOS) return;
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Service service;
  setUp(() {
    isTest = true;
    service = _Service();
    platformFFI.setBindingForTesting(service);
    const channel = MethodChannel('window_manager');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  });

  test(
    'stop pauses service without removing startup or other options',
    () async {
      await start_service(false);
      expect(service.options, {
        'audio-input': 'Original',
        kOptionStopService: 'Y',
      });
    },
  );

  test('start also requests missing launchd registration', () async {
    service.options[kOptionStopService] = 'Y';
    await start_service(true);
    expect(service.options[kOptionStopService], isNot('Y'));
    expect(service.requestedInstall, isTrue);
  });

  test('concurrent starts only request registration once', () async {
    await Future.wait([start_service(true), start_service(true)]);
    expect(service.installRequests, 1);
  });

  test('cancelled authorization keeps the service stopped', () async {
    service.options[kOptionStopService] = 'Y';
    service.authorized = false;
    await start_service(true);
    expect(service.options[kOptionStopService], 'Y');
    expect(service.requestedInstall, isFalse);
  });
}
