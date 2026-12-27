import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/services/download/bili_cache_import.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _Documents implements BiliCacheDocumentSource {
  _Documents(this.files);

  final Map<String, List<int>> files;
  int copies = 0;

  @override
  Future<Map<String, bool>> list(String relative) async {
    final prefix = relative.isEmpty ? '' : '$relative/';
    final children = <String, bool>{};
    for (final path in files.keys.where((path) => path.startsWith(prefix))) {
      final parts = path.substring(prefix.length).split('/');
      children[parts.first] = parts.length > 1;
    }
    return children;
  }

  @override
  Future<String> readText(String relative) async =>
      utf8.decode(files[relative]!);

  @override
  Future<void> copyFile(String relative, File target) async {
    copies++;
    await target.writeAsBytes(files[relative]!);
  }
}

void main() {
  late Directory root, source, staging, destination;
  late Directory part, target;
  late File metadata, media;
  Future<BiliCacheImportResult> run({bool Function(int)? busy}) =>
      importBiliCache(
        source: source,
        staging: staging,
        destination: destination,
        isBusy: busy,
      );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pili-cache-test-');
    staging = Directory(p.join(root.path, 'work'));
    source = Directory(p.join(staging.path, 'src'));
    destination = Directory(p.join(root.path, 'downloads'));
    part = Directory(p.join(source.path, 'from', 'part'));
    final tag = await Directory(p.join(part.path, '80'))
        .create(recursive: true);
    metadata = await File(p.join(part.path, 'entry.json')).writeAsString(
      jsonEncode({
        'media_type': 1,
        'has_dash_audio': false,
        'is_completed': true,
        'total_bytes': 3,
        'downloaded_bytes': 3,
        'title': 'test',
        'cover': '',
        'video_quality': 80,
        'type_tag': '80',
        'guessed_total_bytes': 3,
        'total_time_milli': 2000,
        'danmaku_count': 0,
        'avid': 123,
        'can_play_in_advance': false,
        'interrupt_transform_temp_file': false,
        'page_data': {'cid': 456, 'page': 1},
        'season_id': 0,
      }),
    );
    media = await File(p.join(tag.path, '0.mp4')).writeAsBytes([1, 2, 3]);
    target = Directory(p.join(destination.path, '123', 'c_456'));
  });
  tearDown(() => root.delete(recursive: true));

  test('imports and deduplicates a document tree without raw access', () async {
    final documents = _Documents({
      'from/part/entry.json': await metadata.readAsBytes(),
      'from/part/80/0.mp4': await media.readAsBytes(),
    });
    await source.delete(recursive: true);
    Future<BiliCacheImportResult> runGranted() => importBiliCache(
      source: source,
      documents: documents,
      staging: destination,
      destination: destination,
    );
    final first = await runGranted();
    expect(first.errors, isEmpty);
    expect(first.imported, 1);
    expect(await File(p.join(target.path, '80', '0.mp4')).readAsBytes(), [
      1,
      2,
      3,
    ]);
    expect((await runGranted()).skipped, 1);
    expect(documents.copies, 2);
    expect(source.existsSync(), isFalse);
  });

  test('rejects document names that could escape staging', () async {
    final documents = _Documents({
      'from/part/entry.json': await metadata.readAsBytes(),
      'from/part/../escape': [1],
    });
    final result = await importBiliCache(
      source: source,
      documents: documents,
      staging: staging,
      destination: destination,
    );
    expect(result.errors.single, contains('无效的文档名称'));
    expect(target.existsSync(), isFalse);
  });

  test(
    'publishes by model identity, leaves source unchanged and skips repeats',
    () async {
      final original = await metadata.readAsBytes();
      final dm = await File(p.join(part.path, 'danmaku.pb'))
          .writeAsBytes([0, 128, 255]);
      final subdir = await Directory(p.join(part.path, 'subtitles')).create();
      final sub = await File(p.join(subdir.path, '7.subtitle'))
          .writeAsString('{"lang": "zh", "body": []}\n');
      String? registered;
      final result = await importBiliCache(
        source: source,
        staging: staging,
        destination: destination,
        onImported: (entry) => registered = entry.entryDirPath,
      );
      expect(result.errors, isEmpty);
      expect(result.imported, 1);
      expect(registered, target.path);
      expect(await metadata.readAsBytes(), original);
      final published = File(p.join(target.path, '80', '0.mp4'));
      expect(await published.readAsBytes(), [1, 2, 3]);
      for (final file in [dm, sub]) {
        final relative = p.relative(file.path, from: part.path);
        expect(
          await File(p.join(target.path, relative)).readAsBytes(),
          await file.readAsBytes(),
        );
      }
      await media.writeAsBytes([4, 5, 6]);
      final second = await run();
      expect(second.skipped, 1);
      expect(second.imported, 0);
      expect(await published.readAsBytes(), [1, 2, 3]);
    },
  );

  test(
    'bad item is isolated and retried after repair, keeping other items',
    () async {
      final broken = await Directory(p.join(source.path, 'from', 'bad'))
          .create();
      final brokenMeta = await File(p.join(broken.path, 'entry.json'))
          .writeAsString('{}');
      final first = await run();
      expect(first.imported, 1);
      expect(first.failed, 1);
      final json = jsonDecode(await metadata.readAsString());
      json['page_data']['cid'] = 457;
      await brokenMeta.writeAsString(jsonEncode(json));
      final failedCopy = await run();
      expect(failedCopy.failed, 1);
      expect(
        Directory(p.join(destination.path, '123', 'c_457')).existsSync(),
        isFalse,
      );
      final tag = await Directory(p.join(broken.path, '80')).create();
      await media.copy(p.join(tag.path, '0.mp4'));
      final second = await run();
      expect((second.imported, second.skipped, second.failed), (1, 1, 0));
      expect(await staging.list().map((d) => p.basename(d.path)).toList(), [
        'src',
      ]);
    },
  );

  test(
    'unavailable source and overlapping directories cause no writes',
    () async {
      await expectLater(
        importBiliCache(
          source: Directory(p.join(root.path, 'missing')),
          staging: staging,
          destination: destination,
        ),
        throwsA(isA<FileSystemException>()),
      );
      final overlap = Directory(p.join(source.path, 'new'));
      await expectLater(
        importBiliCache(
          source: source,
          staging: overlap,
          destination: destination,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(overlap.existsSync(), isFalse);
      expect(destination.existsSync(), isFalse);
    },
  );

  test('does not publish if download starts during preparation', () async {
    var probes = 0;
    final result = await run(busy: (_) => ++probes > 1);
    expect(result.skipped, 1);
    expect(target.existsSync(), isFalse);
  });

  test('post-publication warnings do not double-count a successful item', () async {
    final result = await importBiliCache(
      source: source,
      staging: staging,
      destination: destination,
      onImported: (_) {
        // Simulate an external cleaner removing this run's temporary directory.
        staging
            .listSync()
            .whereType<Directory>()
            .singleWhere(
              (dir) => p.basename(dir.path).startsWith('.pili-import-'),
            )
            .deleteSync(recursive: true);
        throw StateError('list unavailable');
      },
    );
    expect((result.imported, result.skipped, result.failed), (1, 0, 0));
    expect(result.errors, hasLength(2));
    expect(target.existsSync(), isTrue);
  });

  test('never replaces unknown or incomplete destination files', () async {
    await target.create(recursive: true);
    final old = await File(p.join(target.path, 'entry.json'))
        .writeAsString('do not touch');
    expect((await run()).failed, 1);
    expect(await old.readAsString(), 'do not touch');
  });

  test(
    'rejects a source symlink and a destination page symlink',
    () async {
      final sentinel = await File(p.join(root.path, 'sentinel'))
          .writeAsString('unchanged');
      final alias = await Link(p.join(part.path, 'shortcut'))
          .create(sentinel.path);
      expect((await run()).failed, 1);
      expect(target.existsSync(), isFalse);
      await alias.delete();
      await Link(p.join(destination.path, '123')).create(source.path);
      expect((await run()).failed, 1);
      expect(Directory(p.join(source.path, 'c_456')).existsSync(), isFalse);
      expect(await sentinel.readAsString(), 'unchanged');
    },
    skip: Platform.isWindows
        ? 'Symlink creation requires Windows privileges'
        : false,
  );
}
