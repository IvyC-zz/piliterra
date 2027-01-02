import 'dart:io';

import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

class _VideoPage extends VideoDetailController {
  int starts = 0;

  @override
  Future<void> playerInit({
    bool? autoplay,
    bool autoFullScreenFlag = false,
  }) async {
    starts++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('piliplus-player-test-');
    Hive.init(dir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.video = await Hive.openBox('video');
    GStorage.localCache = await Hive.openBox('localCache');
  });
  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'overlay can check completion and handle taps before player creation',
    () async {
      final controller = PlPlayerController.getInstance();
      expect(controller.videoPlayerController, isNull);
      expect(controller.isCompleted, isFalse);
      await controller.onDoubleTapCenter();
    },
  );

  test('a late play URL cannot take over the restored page', () async {
    final page = _VideoPage()
      ..heroTag = 'second'
      ..autoPlay = true;
    addTearDown(() => PlPlayerController.setPlayCallBack(null));
    PlPlayerController.setPlayCallBack(
      null,
      playOwner: (tag: 'first', type: null),
    );
    await page.initPlayerIfNeeded(true);
    expect(page.starts, 0);

    PlPlayerController.setPlayCallBack(
      null,
      playOwner: (tag: 'second', type: null),
    );
    await page.initPlayerIfNeeded(false);
    expect(page.starts, 1);
  });
}
