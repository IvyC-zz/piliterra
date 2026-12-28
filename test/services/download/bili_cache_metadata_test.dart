import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/models_new/download/bili_download_media_file_info.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/services/download/bili_cache_metadata.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root, entry;
  late File metadata, index;
  late Map<String, dynamic> legacy;
  File child(String name) => File(p.join(entry.path, name));
  Future<void> save() => metadata.writeAsString(jsonEncode(legacy));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('bili_cache_metadata_');
    entry = Directory(
      p.join(await root.resolveSymbolicLinks(), '1001', 'c_201'),
    );
    await Directory(p.join(entry.path, '80')).create(recursive: true);
    metadata = child('entry.json');
    index = child('80/index.json');
    legacy = {
      'media_type': 2,
      'has_dash_audio': true,
      'is_completed': true,
      'total_bytes': 10,
      'downloaded_bytes': 10,
      'title': '测试',
      'cover': '',
      'video_quality': 80,
      'preferred_audio_quality': 0,
      'type_tag': '80',
      'guessed_total_bytes': 0,
      'total_time_milli': 1550,
      'danmaku_count': 0,
      'interrupt_transform_temp_file': false,
      'can_play_in_advance': true,
      'avid': 1001,
      'season_id': 0,
      'page_data': {'cid': 201, 'page': 1},
      'extra': '保留',
    };
    await save();
    await index.writeAsString(
      jsonEncode({
        'video': [
          {'id': 80, 'frame_rate': 30},
        ],
        'audio': [
          {'id': 30280},
        ],
        'extra': true,
      }),
    );
    await child('80/video.m4s').writeAsBytes([1, 2, 3]);
    await child('80/audio.m4s').writeAsBytes([4, 5]);
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'legacy UGC: repair and parse staged DASH metadata without touching media',
    () async {
      await Directory(p.join(entry.path, 'subtitles')).create();
      final sub = child('subtitles/301.subtitle');
      const text = '{"lang":"zh","type":"AI","body":[]}';
      await sub.writeAsString(text);
      final result = await prepareBiliCacheEntry(entry);
      expect(result.pageId, '1001');
      expect(result.cid, 201);
      expect(result.sortKey, 1);
      expect(result.preferedAudioQuality, 30280);
      expect(result.subtitles!.single.toJson(), {
        'id': 301,
        'lan': 'ai-zh',
        'lan_doc': '中文（AI）',
        'type': 1,
      });
      final updated = jsonDecode(await metadata.readAsString()) as Map;
      expect(updated.containsKey('season_id'), isFalse);
      expect(updated['extra'], '保留');
      final rawIndex = jsonDecode(await index.readAsString());
      final media = Type2.fromJson(rawIndex);
      expect(rawIndex['extra'], isTrue);
      expect(media.duration, 2);
      expect(media.video.single.frameRate, '30');
      expect(media.video.single.dashDrmType, 0);
      expect(media.httpHeader.keys, containsAll(['user-agent', 'referer']));
      expect(await child('80/video.m4s').readAsBytes(), [1, 2, 3]);
      expect(await child('80/audio.m4s').readAsBytes(), [4, 5]);
      expect(await sub.readAsString(), text);
    },
  );

  test('audio-only import plays the single primary DASH file', () async {
    legacy['audio_only'] = true;
    await save();
    await index.writeAsString('{"video":[{"id":30280}]}');
    await child('80/audio.m4s').delete();
    final model = await prepareBiliCacheEntry(entry)
      ..entryDirPath = entry.path;
    expect(model.toJson()['audio_only'], isTrue);
    expect(model.preferedAudioQuality, 30280);
    final source = FileSource.fromEntry(model);
    expect(source.audioSource, isNull);
    expect(source.videoSource, p.join(entry.path, '80', 'video.m4s'));
    await child('80/video.m4s').delete();
    await expectLater(prepareBiliCacheEntry(entry), throwsFormatException);
  });

  test('PGC MP4 preserves the season group and source CID', () async {
    legacy
      ..remove('page_data')
      ..addAll({
        'media_type': 1,
        'has_dash_audio': false,
        'season_id': 9001,
        'source': {'av_id': 1001, 'cid': 201},
        'ep': {
          'av_id': 1001,
          'page': 1,
          'danmaku': 201,
          'cover': '',
          'episode_id': 5001,
          'index': '1',
          'index_title': '第1话',
          'from': 'bangumi',
          'season_type': 1,
          'width': 1920,
          'height': 1080,
          'rotate': 0,
          'link': '',
          'bvid': '',
          'sort_index': 1,
        },
      });
    await save();
    await child('80/0.mp4').writeAsBytes([1]);
    await index.delete();
    final result = await prepareBiliCacheEntry(entry);
    expect(result.pageId, '9001');
    expect(result.cid, 201);
    expect(result.ep!.episodeId, 5001);
    expect(index.existsSync(), isFalse);

    await index.writeAsString('');
    await expectLater(prepareBiliCacheEntry(entry), throwsFormatException);
    await index.delete();
    await child('80/0.mp4').writeAsBytes([]);
    await expectLater(prepareBiliCacheEntry(entry), throwsFormatException);
  });

  test('incomplete, malformed records and empty required media do not get rewritten', () async {
    Future<void> rejected() async {
      final before = await metadata.readAsBytes();
      await expectLater(prepareBiliCacheEntry(entry), throwsA(anything));
      expect(await metadata.readAsBytes(), before);
    }

    legacy['is_completed'] = false;
    await save();
    await rejected();
    legacy['is_completed'] = true;
    legacy['title'] = 42;
    await save();
    await rejected();
    legacy['title'] = '测试';
    await save();
    await child('80/audio.m4s').writeAsBytes([]);
    await rejected();
  });

  test('type tag must be a safe single path component', () async {
    for (final tag in ['..', '../80', r'..\80', '/tmp', 'C:80', 'NUL']) {
      legacy['type_tag'] = tag;
      await save();
      await expectLater(prepareBiliCacheEntry(entry), throwsFormatException);
    }
  });

  test(
    'refuses linked index rather than rewriting its target',
    () async {
      final outside = File(p.join(root.path, 'outside.json'));
      final original = await index.readAsString();
      await outside.writeAsString(original);
      await index.delete();
      await Link(index.path).create(outside.path);
      await expectLater(prepareBiliCacheEntry(entry), throwsFormatException);
      expect(await outside.readAsString(), original);
    },
    skip: Platform.isWindows
        ? 'Windows symlinks require extra privileges'
        : false,
  );
}
