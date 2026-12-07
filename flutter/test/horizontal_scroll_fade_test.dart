import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/peer_tab_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'HorizontalScrollFade preserves child focus when overflow state changes',
      (tester) async {
    final controller = ScrollController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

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
                children: [
                  SizedBox(
                    width: 120,
                    child: InkWell(
                      focusNode: focusNode,
                      onTap: () {},
                      child: const Text('My devices'),
                    ),
                  ),
                  const SizedBox(width: 120, child: Text('Recent sessions')),
                  const SizedBox(width: 120, child: Text('Accessible devices')),
                ],
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildHost(400));
    await tester.pump();
    focusNode.requestFocus();
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);

    await tester.pumpWidget(buildHost(240));
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
  });
}
