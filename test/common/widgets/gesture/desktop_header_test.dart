import 'package:PiliPlus/plugin/pl_player/widgets/desktop_header.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('only enabled header drags move the window', (tester) async {
    var windowDrags = 0;
    var childDrags = 0;
    var taps = 0;
    void moveWindow() => windowDrags++;

    Future<void> pump(double height, {bool enabled = true}) =>
        tester.pumpWidget(
          DesktopHeader(
            headerHeight: height,
            onPanStart: enabled ? moveWindow : null,
            child: GestureDetector(
              behavior: .opaque,
              onTap: () => taps++,
              onVerticalDragStart: (_) => childDrags++,
              child: const SizedBox.expand(),
            ),
          ),
        );

    const start = Offset(20, 30);
    Future<void> drag() =>
        tester.dragFrom(start, const Offset(0, 40), kind: .mouse);

    await pump(56);
    await tester.tapAt(start, kind: .mouse);
    expect(taps, 1);
    expect(windowDrags, 0);
    await drag();
    expect(windowDrags, 1);
    expect(childDrags, 0);

    await pump(start.dy);
    await drag();
    await pump(56, enabled: false);
    await drag();
    expect(windowDrags, 1);
    expect(childDrags, 2);

    await pump(56);
    await drag();
    expect(windowDrags, 2);
    expect(taps, 1);
  });
}
