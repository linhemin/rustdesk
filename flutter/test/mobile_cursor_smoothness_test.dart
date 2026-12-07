import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/awesun/awesun_flutter_overlay.dart';
import 'package:flutter_hbb/mobile/session_viewport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('MobilePointerMotion attenuates slow aiming and accelerates fast swipes',
      () {
    final motion = MobilePointerMotion();
    const scale = 0.5;

    // Slow micro-movement (1px over 50ms = 20 px/s): precision gain < 1.0.
    motion.mapDelta(const Offset(1, 0),
        scale: scale, timestamp: const Duration(milliseconds: 0));
    final slow = motion.mapDelta(const Offset(1, 0),
        scale: scale, timestamp: const Duration(milliseconds: 50));
    expect(slow.dx, lessThan(1.0 / scale));
    expect(slow.dx, greaterThan(0));

    // Fast swipe (20px over 16ms = 1250 px/s): accelerated gain > 1.35.
    motion.reset();
    motion.mapDelta(const Offset(20, 0),
        scale: scale, timestamp: const Duration(milliseconds: 0));
    var fast = Offset.zero;
    for (var i = 1; i <= 4; i++) {
      fast = motion.mapDelta(
        const Offset(20, 0),
        scale: scale,
        timestamp: Duration(milliseconds: i * 16),
      );
    }
    expect(fast.dx, greaterThan((20.0 / scale) * 1.35));
    expect(fast.dx, lessThanOrEqualTo((20.0 / scale) * 2.41));

    // Pause > 120ms resets velocity back to precision entry.
    final afterPause = motion.mapDelta(
      const Offset(2, 0),
      scale: scale,
      timestamp: const Duration(milliseconds: 500),
    );
    expect(afterPause.dx, closeTo((2.0 / scale) * 0.55, 1e-6));
  });

  test('PointerMoveCoalescer coalesces in-flight moves, deduplicates, and flushes',
      () async {
    final sent = <(int, int)>[];
    final gate = Completer<void>();
    var first = true;
    final coalescer = PointerMoveCoalescer((x, y) async {
      sent.add((x, y));
      if (first) {
        first = false;
        await gate.future;
      }
    });

    // First move starts in-flight; intermediate moves collapse to the latest.
    final f1 = coalescer.send(10.2, 20.4);
    final f2 = coalescer.send(12.1, 22.9);
    final f3 = coalescer.send(15.6, 25.4);
    final f4 = coalescer.send(18.7, 30.2);

    expect(sent, [(10, 20)]);
    gate.complete();
    await Future.wait([f1, f2, f3, f4]);
    await coalescer.flush();
    expect(sent, [(10, 20), (19, 30)]);

    // Sub-pixel jitter rounding to the same remote pixel is skipped.
    await coalescer.send(18.6, 30.4);
    expect(sent, [(10, 20), (19, 30)]);

    // After host moves the cursor (invalidateLastSent), repeating the same
    // coordinate resends instead of being deduplicated.
    coalescer.invalidateLastSent();
    await coalescer.send(19.0, 30.0);
    expect(sent, [(10, 20), (19, 30), (19, 30)]);
  });

  test('PointerMoveCoalescer barrier preserves press ordering before drag move',
      () async {
    final events = <String>[];
    final gate = Completer<void>();
    var first = true;
    final coalescer = PointerMoveCoalescer((x, y) async {
      events.add('move:$x,$y');
      if (first) {
        first = false;
        await gate.future;
      }
    });

    final fMoveOrigin = coalescer.send(100, 200);
    final fDown = coalescer.enqueueBarrier(() async => events.add('down'));
    final fMoveDrag = coalescer.send(140, 230);

    gate.complete();
    await Future.wait([fMoveOrigin, fDown, fMoveDrag]);
    await coalescer.flush();

    expect(events, ['move:100,200', 'down', 'move:140,230']);
  });

  test('PointerMoveCoalescer idle barrier completes before subsequent moves',
      () async {
    final events = <String>[];
    final gate = Completer<void>();
    final coalescer = PointerMoveCoalescer((x, y) async {
      events.add('move:$x,$y');
    });

    final fDown = coalescer.enqueueBarrier(() async {
      events.add('down:start');
      await gate.future;
      events.add('down:done');
    });
    final fMove = coalescer.send(8, 9);

    expect(events, ['down:start']);
    gate.complete();
    await Future.wait([fDown, fMove]);
    await coalescer.flush();

    expect(events, ['down:start', 'down:done', 'move:8,9']);
  });

  testWidgets('AwesunFlutterOverlay drags pointer and VSync edge-pans smoothly',
      (tester) async {
    final moves = <Offset>[];
    final pans = <Offset>[];

    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AwesunFlutterOverlay(
            touchMode: false,
            canInput: true,
            canSwitchMode: true,
            displayLocked: false,
            soundOn: true,
            qualityVisible: false,
            displayCount: 2,
            onMovePointer: moves.add,
            onPanCanvas: (_, delta) => pans.add(delta),
            onLeftClick: (_) {},
            onRightClick: (_) {},
            onMiddleClick: (_) {},
            onLeftDragStart: (_) {},
            onLeftDragEnd: () {},
            onScroll: (_, __) {},
            onToggleLock: () {},
            onSelectTouchMode: (_) {},
            onOpenSystemKeyboard: () {},
            onOpenVirtualKeyboard: () {},
            onOpenDisplaySettings: () {},
            onToggleQuality: () {},
            onOpenChat: () {},
            onOpenMore: () {},
            onDisconnect: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    final initial = AwesunControlGeometry.layoutFor(null, const Size(400, 800));
    final gesture = await tester.startGesture(initial.center);
    // Drag past the right viewport edge to trigger VSync edge-panning.
    await gesture.moveBy(const Offset(200, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await tester.pump();

    expect(moves, isNotEmpty);
    expect(pans, isNotEmpty);
    expect(pans.every((d) => d.dx < 0), isTrue);
    expect(tester.takeException(), isNull);
  });
}
