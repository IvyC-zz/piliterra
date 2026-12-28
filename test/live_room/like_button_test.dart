import 'package:PiliPlus/pages/live_room/controller.dart';
import 'package:PiliPlus/pages/live_room/widgets/like_button.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _RecordingController extends Fake implements LiveRoomController {
  final reports = <int>[];

  @override
  bool get isMainLogin => true;

  @override
  Future<void> onLike(int clickTime) async => reports.add(clickTime);
}

void main() {
  testWidgets('short taps batch actual counts and a full hold reports 30', (
    tester,
  ) async {
    final controller = _RecordingController();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(child: LiveLikeButton(liveController: controller)),
      ),
    );
    final button = find.byType(InkWell);
    await tester.tap(button);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(button);
    await tester.pump(const Duration(milliseconds: 800));
    expect(controller.reports, [2]);

    final gesture = await tester.startGesture(tester.getCenter(button));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 1300));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 800));
    expect(controller.reports, [2, 30]);
  });
}
