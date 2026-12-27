import 'package:PiliPlus/pages/video/reply/widgets/reply_layout.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('comment insets depend on reply type, not viewport width', (
    tester,
  ) async {
    const message = SizedBox(key: ValueKey('message'), height: 20);
    const actions = SizedBox(key: ValueKey('actions'));
    const replies = SizedBox(key: ValueKey('replies'), height: 24);

    for (final width in [320.0, 480.0]) {
      for (final pad in [true, false]) {
        await tester.pumpWidget(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: ReplyLayout(
                pad: pad,
                header: const SizedBox(height: 34),
                vote: null,
                message: message,
                pictures: null,
                actions: actions,
                replies: replies,
              ),
            ),
          ),
        );
        expect(
          tester.getTopLeft(find.byWidget(message)),
          Offset(pad ? 57 : 18, 58),
        );
        final bar = tester.getRect(find.byWidget(actions));
        expect(bar.left, pad ? 50 : 12);
        expect(bar.right, width - 15);
        final preview = tester.getRect(find.byWidget(replies));
        expect(preview.left, 54);
        expect(
          tester.getSize(find.byType(ReplyLayout)).height - preview.bottom,
          17,
        );
      }
    }
  });
}
