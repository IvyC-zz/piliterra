import 'dart:io';

import 'package:PiliPlus/utils/extension/theme_ext.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/theme_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('bold follows custom weights and resets with the default', () async {
    final dir = await Directory.systemTemp.createTemp('piliterra-weight-');
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    Hive.init(dir.path);
    GStorage.setting = await Hive.openBox('setting');
    for (final (index, expected) in [
      (null, FontWeight.bold),
      (0, FontWeight.w100),
      (3, FontWeight.bold),
      (8, FontWeight.w900),
      (null, FontWeight.bold),
    ]) {
      await GStorage.setting.put(SettingBoxKey.appFontWeightV2, index);
      final theme = ThemeUtils.getThemeData(
        colorScheme: const .light(),
        isDynamic: false,
      );
      expect(theme.bold, expected);
      expect(ThemeUtils.darkenTheme(theme).bold, expected);
    }
  });
}
