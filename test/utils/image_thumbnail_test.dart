import 'dart:io';

import 'package:PiliPlus/utils/global_data.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  late Directory dir;
  const src = 'http://example.org/p.jpg';
  const original = 'https://example.org/p.jpg';
  const size = '@10w_10h';

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('piliterra-image-');
    Hive.init(dir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.localCache = await Hive.openBox('localCache');
    await GStorage.setting.put(SettingBoxKey.horizontalScreen, false);
    await GStorage.localCache.put(LocalCacheKey.localBlackMids, <int>[]);
  });

  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('full quality reuses the original URL for thumbnails and previews', () {
    GlobalData().imgQuality = 100;
    expect(ImageUtils.thumbnailUrl(null), '');
    for (final suffix in ['', '$size.webp']) {
      for (final quality in [1, 50, 100]) {
        expect(
          ImageUtils.thumbnailUrl('$src$suffix', quality: quality),
          '$original$suffix',
        );
      }
    }
  });

  test('lower quality preserves dimensions and honors the higher setting', () {
    GlobalData().imgQuality = 10;
    expect(ImageUtils.thumbnailUrl(src), '$original@10q.webp');
    expect(ImageUtils.thumbnailUrl(src, quality: 100), original);
    expect(
      ImageUtils.thumbnailUrl('$src$size.webp', quality: 50),
      '$original${size}_50q.webp',
    );
  });

  test('preview progress is visible unless disabled', () async {
    expect(Pref.showImageViewProgress, isTrue);
    await GStorage.setting.put(SettingBoxKey.showImageViewProgress, false);
    expect(Pref.showImageViewProgress, isFalse);
  });
}
