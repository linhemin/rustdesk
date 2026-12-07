import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/peer_tab_page.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  dynamic noSuchMethod(Invocation call) => switch (call.memberName) {
        #translate => call.namedArguments[#name],
        #mainIsUsingPublicServer => Future.value(false),
        #isDisableAb ||
        #isDisableAccount ||
        #isDisableGroupPanel ||
        #isCustomClient ||
        #mainIsOptionFixed =>
          false,
        #getLocalFlutterOption ||
        #mainGetBuildinOption ||
        #mainGetOptionSync ||
        #mainGetLocalOption =>
          '',
        #mainLoadRecentPeers ||
        #mainLoadFavPeers ||
        #mainLoadLanPeers ||
        #queryOnlines ||
        #setLocalFlutterOption =>
          Future<void>.value(),
        _ => super.noSuchMethod(call),
      };
}

void main() {
  testWidgets(
      'desktop peer tab InkWell matches pill bounds and suppresses selected highlight',
      (tester) async {
    isTest = true;
    platformFFI.setBindingForTesting(_Binding());
    await initGlobalFFI();
    stateGlobal.isPortrait.value = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 600);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ChangeNotifierProvider<PeerTabModel>.value(
      value: gFFI.peerTabModel,
      child: MaterialApp(
        theme: MyTheme.lightTheme,
        home: const Scaffold(body: PeerTabPage()),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 510));

    final favText = find.text('Favorites');
    expect(favText, findsOneWidget);
    await tester.tap(favText);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 510));

    final favInkWellFinder =
        find.ancestor(of: favText, matching: find.byType(InkWell)).first;
    final favContainerFinder =
        find.ancestor(of: favText, matching: find.byType(Container)).first;
    expect(tester.getRect(favInkWellFinder), tester.getRect(favContainerFinder));

    final favInkWell = tester.widget<InkWell>(favInkWellFinder);
    expect(favInkWell.hoverColor, Colors.transparent);
    expect(favInkWell.focusColor, Colors.transparent);
    expect(favInkWell.highlightColor, Colors.transparent);
    expect(favInkWell.splashColor, Colors.transparent);

    final recentText = find.text('Recent sessions');
    final recentInkWellFinder =
        find.ancestor(of: recentText, matching: find.byType(InkWell)).first;
    final recentContainerFinder =
        find.ancestor(of: recentText, matching: find.byType(Container)).first;
    expect(
        tester.getRect(recentInkWellFinder), tester.getRect(recentContainerFinder));
    expect(
        tester.widget<InkWell>(recentInkWellFinder).hoverColor,
        isNot(Colors.transparent));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    debugDefaultTargetPlatformOverride = null;
  });
}
