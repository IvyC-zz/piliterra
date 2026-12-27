import 'dart:io';

import 'package:PiliPlus/pages/setting/widgets/local_directory_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  testWidgets('returns a selected local directory and null on cancel', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('pili-picker-');
    addTearDown(() => root.deleteSync(recursive: true));
    final child = Directory(p.join(root.path, '中转副本'))..createSync();
    File(p.join(root.path, 'not-a-directory')).createSync();
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                selected = await showLocalDirectoryPicker(
                  context,
                  initial: root,
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    Future<void> waitFor(Finder target) async {
      // Real directory enumeration completes outside the widget-test clock.
      for (var n = 0; target.evaluate().isEmpty && n < 100; n++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(target, findsOneWidget);
    }

    await tester.tap(find.text('打开'));
    await tester.pump();
    await waitFor(find.text('中转副本'));
    expect(find.text('not-a-directory'), findsNothing);
    await tester.tap(find.text('中转副本'));
    await tester.pump();
    await waitFor(
      find.byWidgetPredicate((w) => w is FilledButton && w.onPressed != null),
    );
    await tester.tap(find.text('使用此目录'));
    await tester.pumpAndSettle();
    expect(selected, child.path);
    await tester.tap(find.text('打开'));
    await tester.pump();
    await waitFor(find.text('中转副本'));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
  });
}
