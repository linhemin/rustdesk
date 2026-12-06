import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' hide Dialog;
import 'package:flutter_hbb/common/device_profile.dart';
import 'package:flutter_hbb/common/widgets/autocomplete.dart';
import 'package:flutter_hbb/common/widgets/peer_card.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/connection_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/mobile/pages/home_page.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart' hide isWindows, isMacOS;
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:rustdesk_ui/device_card.dart';
import 'package:rustdesk_ui/workspace_navigation.dart';

class _Binding extends Fake implements RustdeskImpl {
  String deviceProfiles = '';
  String savedPeerTab = '';

  @override
  dynamic noSuchMethod(Invocation call) => switch (call.memberName) {
        #translate => call.namedArguments[#name],
        #mainGetAppNameSync => 'RustDesk',
        #mainHandleRelayId => Future.value(call.namedArguments[#id] as String),
        #mainGetLastRemoteId => Future.value(''),
        #mainIsUsingPublicServer => Future.value(false),
        #mainGetCommon => Future.value('true'),
        #mainGetOption => Future.value(''),
        #mainGetSoundInputs => Future.value(['CABLE Output']),
        #mainVideoSaveDirectory => '',
        #isDisableAb ||
        #isDisableAccount ||
        #isDisableGroupPanel ||
        #isDisableSettings ||
        #isCustomClient ||
        #isIncomingOnly ||
        #isOutgoingOnly ||
        #mainAudioSupportLoopback ||
        #mainIsInstalled ||
        #mainIsOptionFixed =>
          false,
        #getLocalFlutterOption => switch (call.namedArguments[#k]) {
            kDeviceProfilesOptionKey => deviceProfiles,
            kOptionPeerTabIndex => savedPeerTab,
            _ => '',
          },
        #mainGetBuildinOption ||
        #mainGetOptionSync ||
        #mainGetLocalOption =>
          '',
        #mainLoadRecentPeers ||
        #mainLoadLanPeers ||
        #queryOnlines ||
        #setLocalFlutterOption =>
          Future<void>.value(),
        _ => super.noSuchMethod(call),
      };
}

class _RouteObserver extends NavigatorObserver {
  Route<dynamic>? pushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed = route;
  }
}

void main() {
  testWidgets('audio settings render when an input device is available',
      (tester) async {
    isTest = true;
    platformFFI.setBindingForTesting(_Binding());
    Get.put(false.obs, tag: 'stop-service');
    addTearDown(() => Get.delete<RxBool>(tag: 'stop-service'));

    await tester.pumpWidget(MaterialApp(
      theme: MyTheme.darkTheme,
      home: DesktopSettingPage(initialTabkey: SettingsTabKey.audio),
    ));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Audio Input Device'), findsOneWidget);
    expect(find.text('Audio mode: CABLE Output'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('autocomplete survives closing another connection input', () async {
    isTest = true;
    platformFFI.setBindingForTesting(_Binding());
    await initGlobalFFI();
    final inline = AllPeersLoader()..init((update) => update());
    final sheet = AllPeersLoader()..init((update) => update());
    addTearDown(inline.clear);
    inline.peers.add(Peer.fromJson({'id': '123456789'}));
    sheet.clear();

    await platformFFI.tryHandle({
      'name': 'callback_query_onlines',
      'onlines': '123456789',
      'offlines': '',
    });
    expect(inline.peers.single.online, isTrue);
  });

  testWidgets('recent device opens with the selected desktop connection mode',
      (tester) async {
    isTest = true;
    final binding = _Binding()..savedPeerTab = '${PeerTabIndex.owned.index}';
    platformFFI.setBindingForTesting(binding);
    await initGlobalFFI();
    await gFFI.userModel.validateStoredAccount();
    expect(gFFI.peerTabModel.currentTab, PeerTabIndex.recent.index);
    stateGlobal.isPortrait.value = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(760, 590);
    addTearDown(tester.view.reset);

    const channel = MethodChannel('mixin.one/flutter_multi_window_channel');
    final requests = <Map>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      expect(call.method, 'connect');
      requests.add(call.arguments['arguments'] as Map);
      return true;
    });
    gFFI.recentPeersModel.peers.add(Peer.fromJson(
        {'id': '123456789', 'alias': 'Studio Mac', 'platform': 'Mac OS'}));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 510));
    }

    Future<void> mount({bool devicesOnly = false}) async {
      await tester.pumpWidget(ChangeNotifierProvider<PeerTabModel>.value(
          value: gFFI.peerTabModel,
          child: MaterialApp(
              theme: MyTheme.lightTheme,
              home: Scaffold(body: ConnectionPage(devicesOnly: devicesOnly)))));
      await settle();
      await settle();
    }

    await mount();
    if (isWindows || isMacOS) {
      tester.view.physicalSize = const Size(3840, 1080);
      await settle();
      expect(
          tester.getRect(find.byType(TextField).first).right, lessThan(1200));
      tester.view.physicalSize = const Size(760, 590);
      await settle();
    }
    expect(find.byType(SessionModePicker), findsNothing);
    await tester.tap(find.text('Studio Mac'));
    await settle();
    expect(requests.length, 1);
    expect(requests.last['id'], '123456789');
    expect(requests.last['isFileTransfer'], isFalse);
    expect(requests.last['isTerminal'], isFalse);
    expect(requests.last['isViewCamera'], isFalse);
    for (final action in [
      ('Transfer file', true, false),
      ('Terminal', false, true),
      ('Connect', false, false),
    ]) {
      await tester.tap(find.descendant(
          of: find.byType(DeviceCard), matching: find.text(action.$1)));
      await settle();
      expect(requests.last['id'], '123456789');
      expect(requests.last['isFileTransfer'], action.$2);
      expect(requests.last['isTerminal'], action.$3);
      expect(requests.last['isViewCamera'], isFalse);
    }
    await mount(devicesOnly: true);
    expect(peerCardUiType.value, PeerUiType.grid);
    expect(find.byIcon(Icons.grid_view_outlined), findsOneWidget);
    if (isWindows || isMacOS) {
      await tester.tap(find.byTooltip('Search'));
      await settle();
      final search = find.byType(TextField);
      await tester.enterText(search, 'not a sample device');
      await settle();
      expect(find.text('Empty'), findsOneWidget);
      expect(find.text('Studio Mac'), findsNothing);
      await tester.enterText(search, 'Studio');
      await settle();
      expect(find.text('Empty'), findsNothing);
      expect(find.text('Studio Mac'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await settle();
    }
    await mount();
    expect(find.byIcon(Icons.grid_view_outlined), findsOneWidget);
    binding.deviceProfiles = '{"123456789":{"mode":"terminal"}}';
    await tester.tap(find.descendant(
        of: find.byType(DeviceCard), matching: find.text('Connect')));
    await settle();
    expect(requests.last['isTerminal'], isTrue);
    await tester.tap(find.descendant(
        of: find.byType(DeviceCard), matching: find.text('Transfer file')));
    await settle();
    expect(requests.last['isFileTransfer'], isTrue);
    expect(requests.last['isTerminal'], isFalse);
    await tester.enterText(find.byType(TextField).first, '987654321');
    await tester.tap(find.widgetWithText(ElevatedButton, 'Connect'));
    await settle();
    expect(requests.last['id'], '987654321');
    expect(requests.last['isFileTransfer'], isFalse);
    expect(requests.last['isTerminal'], isFalse);
    expect(requests.last['isViewCamera'], isFalse);
    for (final mode in [
      ('Control Remote Desktop', false, false, false),
      ('Transfer file', true, false, false),
      ('Terminal (beta)', false, true, false),
      ('View camera', false, false, true),
    ]) {
      await tester.tap(find.byTooltip('More'));
      await settle();
      await tester.tap(find.text(mode.$1).last);
      await settle();
      expect(requests.last['id'], '987654321');
      expect(requests.last['isFileTransfer'], mode.$2);
      expect(requests.last['isTerminal'], mode.$3);
      expect(requests.last['isViewCamera'], mode.$4);
    }
    expect(gFFI.userModel.isLogin, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('web commands find recent peers and stay on the home route',
      (tester) async {
    isTest = true;
    platformFFI.setBindingForTesting(_Binding());
    await initGlobalFFI();
    gFFI.recentPeersModel.peers.add(Peer.fromJson({
      'id': '123456789',
      'hostname': 'West office',
      'platform': 'Linux',
    }));
    final navigator = GlobalKey<NavigatorState>();
    final observer = _RouteObserver();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: gFFI.ffiModel),
        ChangeNotifierProvider.value(value: gFFI.peerTabModel),
      ],
      child: MaterialApp(
        theme: MyTheme.lightTheme.copyWith(platform: TargetPlatform.windows),
        navigatorKey: navigator,
        navigatorObservers: [observer],
        home: const WebHomePage(),
      ),
    ));
    await tester.pumpAndSettle();
    final covered = MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('Remote session')),
    );
    navigator.currentState!.push(covered);
    await tester.pumpAndSettle();

    Future<void> pressPaletteShortcut() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await pressPaletteShortcut();
    expect(observer.pushed, same(covered));
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(
      find.descendant(
          of: find.byType(AppBar), matching: find.byTooltip('Search')),
      findsOneWidget,
    );

    await pressPaletteShortcut();
    final palette = find.byType(Dialog);
    expect(find.descendant(of: palette, matching: find.text('West office')),
        findsOneWidget);
    await tester.tap(
        find.descendant(of: palette, matching: find.text('Settings')));
    final route = observer.pushed as MaterialPageRoute;
    expect(route.builder(navigator.currentContext!), isA<DesktopSettingPage>());
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
