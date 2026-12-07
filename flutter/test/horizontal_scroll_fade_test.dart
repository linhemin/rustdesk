import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/peer_tab_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('HorizontalScrollFade only masks overflowing horizontal strips',
      (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);

    Widget buildHost(double width) {
      return MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: width,
            height: 40,
            child: HorizontalScrollFade(
              child: ListView(
                controller: controller,
                scrollDirection: Axis.horizontal,
                children: const [
                  SizedBox(width: 120, child: Text('My devices')),
                  SizedBox(width: 120, child: Text('Recent sessions')),
                  SizedBox(width: 120, child: Text('Accessible devices')),
                ],
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildHost(400));
    await tester.pump();
    expect(find.byType(ShaderMask), findsNothing);

    await tester.pumpWidget(buildHost(240));
    await tester.pump();
    expect(find.byType(ShaderMask), findsOneWidget);

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(find.byType(ShaderMask), findsOneWidget);
  });
}
