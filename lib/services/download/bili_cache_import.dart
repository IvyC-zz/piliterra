import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/download/bili_cache_metadata.dart';
import 'package:path/path.dart' as p;

/// Read-only document tree. Paths are relative to the grant, separated by `/`.
abstract interface class BiliCacheDocumentSource {
  /// Implementations must reject duplicate display names before building the map.
  Future<Map<String, bool>> list(String relative);
  Future<String> readText(String relative);
  Future<void> copyFile(String relative, File target);
}

Stream<({String name, FileSystemEntityType type})> _children(
  Directory root,
  String relative,
  BiliCacheDocumentSource? documents,
) async* {
  if (documents == null) {
    final dir = Directory(p.join(root.path, relative));
    await for (final child in dir.list(followLinks: false)) {
      yield (
        name: p.basename(child.path),
        type: switch (child) {
          Directory() => FileSystemEntityType.directory,
          Link() => FileSystemEntityType.link,
          _ => FileSystemEntityType.file,
        },
      );
    }
    return;
  }
  yield* _documentChildren(documents, relative);
}

Stream<({String name, FileSystemEntityType type})> _documentChildren(
  BiliCacheDocumentSource documents,
  String relative,
) async* {
  for (final child in (await documents.list(relative)).entries) {
    final name = child.key;
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains(RegExp(r'[\\/:\x00]'))) {
      throw const FileSystemException('无效的文档名称');
    }
    yield (
      name: name,
      type: child.value
          ? FileSystemEntityType.directory
          : FileSystemEntityType.file,
    );
  }
}

Future<void> _copyDocuments(
  BiliCacheDocumentSource documents,
  String relative,
  Directory dst,
) async {
  await dst.create();
  await for (final child in _documentChildren(documents, relative)) {
    final source = p.posix.join(relative, child.name);
    final target = p.join(dst.path, child.name);
    if (FileSystemEntity.typeSync(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw FileSystemException('文档名称在目标目录冲突', child.name);
    }
    if (child.type == FileSystemEntityType.directory) {
      await _copyDocuments(documents, source, Directory(target));
    } else {
      await documents.copyFile(source, File(target));
    }
  }
}

class BiliCacheImportResult {
  int imported = 0;
  int skipped = 0;
  int failed = 0;
  final errors = <String>[];

  void _fail(String message) {
    failed++;
    errors.add(message);
  }
}

// Resolve existing ancestors before creating anything: a non-existent destination
// below an alias may actually be inside the read-only source.
Future<String> _canonical(Directory dir) async {
  if (p.split(dir.path).contains('..')) {
    throw FileSystemException('路径不能包含 ..', dir.path);
  }
  final type = FileSystemEntity.typeSync(dir.path, followLinks: false);
  if (type != FileSystemEntityType.notFound) {
    return p.normalize(await dir.resolveSymbolicLinks());
  }
  if (p.equals(dir.parent.path, dir.path)) {
    throw FileSystemException('目录不可访问', dir.path);
  }
  return p.join(await _canonical(dir.parent), p.basename(dir.path));
}

bool _contains(String root, String path) =>
    p.equals(root, path) || p.isWithin(root, path);

void _expect(String path, FileSystemEntityType type) {
  if (FileSystemEntity.typeSync(path, followLinks: false) != type) {
    throw FileSystemException('文件或目录缺失，或是符号链接', path);
  }
}

Future<void> _copy(Directory src, Directory dst) async {
  _expect(src.path, FileSystemEntityType.directory);
  await dst.create();
  await for (final item in src.list(followLinks: false)) {
    final target = p.join(dst.path, p.basename(item.path));
    if (item is Directory) {
      await _copy(item, Directory(target));
    } else if (item is File) {
      _expect(item.path, FileSystemEntityType.file);
      final size = await item.length();
      if (await (await item.copy(target)).length() != size) {
        throw FileSystemException('复制文件大小不一致', item.path);
      }
    } else {
      throw FileSystemException('不导入符号链接或特殊文件', item.path);
    }
  }
}

Future<Map<String, dynamic>> _json(Directory entry) async {
  final file = File(p.join(entry.path, 'entry.json'));
  _expect(file.path, FileSystemEntityType.file);
  return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
}

// Match DownloadService._getDownloadEntryDir, never using an unchecked JSON
// string or source directory name as a component of a writable path.
({String page, String part, int cid}) _identity(Map<String, dynamic> json) {
  final ep = json['ep'];
  if (ep is Map) {
    final season = '${json['season_id']}';
    final episode = ep['episode_id'];
    final cid = json['source']?['cid'];
    if (RegExp(r'^[1-9]\d*$').hasMatch(season) &&
        episode is int &&
        episode > 0 &&
        cid is int &&
        cid > 0) {
      return (page: 's_$season', part: '$episode', cid: cid);
    }
  } else {
    final avid = json['avid'];
    final cid = json['page_data']?['cid'];
    if (avid is int && avid > 0 && cid is int && cid > 0) {
      return (page: '$avid', part: 'c_$cid', cid: cid);
    }
  }
  throw const FormatException('缓存的分组或条目标识无效');
}

Future<BiliCacheImportResult> importBiliCache({
  required Directory source,
  required Directory staging,
  required Directory destination,
  BiliCacheDocumentSource? documents,
  bool Function(int cid)? isBusy,
  void Function(int done, int total)? onProgress,
  void Function(BiliDownloadEntryInfo entry)? onImported,
}) async {
  if (documents == null) source = Directory(await _canonical(source.absolute));
  staging = Directory(await _canonical(staging.absolute));
  destination = Directory(await _canonical(destination.absolute));
  final src = p.normalize(source.absolute.path),
      stage = staging.path,
      dst = destination.path;
  final shared = documents != null && p.equals(stage, dst);
  if (_contains(src, stage) ||
      _contains(src, dst) ||
      _contains(dst, src) ||
      (!shared && (_contains(stage, dst) || _contains(dst, stage)))) {
    throw const FileSystemException('源、中转和目标目录重叠');
  }
  if (Platform.isAndroid) {
    // Don't probe Android/data of another app: scoped storage may deny even
    // realpath, while importing the user's previously copied src is valid.
    final original = p.join(
      await _canonical(Directory('/storage/emulated/0')),
      'Android',
      'data',
      'tv.danmaku.bili',
      'download',
    );
    if (_contains(original, stage) || _contains(original, dst)) {
      throw const FileSystemException('不能写入哔哩哔哩原版缓存目录');
    }
  }
  final result = BiliCacheImportResult();
  final entries = <String>[];
  // Only scan download/<page>/<entry>. Permission errors on the root must not
  // masquerade as an empty successful import.
  await for (final page in _children(source, '', documents)) {
    if (page.type == FileSystemEntityType.link) {
      result._fail('${page.name}：不导入符号链接');
    } else if (page.type == FileSystemEntityType.directory) {
      try {
        await for (final part in _children(source, page.name, documents)) {
          final path = p.posix.join(page.name, part.name);
          if (part.type == FileSystemEntityType.directory) entries.add(path);
          if (part.type == FileSystemEntityType.link) {
            result._fail('$path：不导入符号链接');
          }
        }
      } on FileSystemException catch (e) {
        result._fail('${page.name}：$e');
      }
    }
  }
  var done = result.failed;
  final total = entries.length + done;
  onProgress?.call(done, total);
  if (entries.isEmpty) return result;
  await staging.create(recursive: true);
  await destination.create(recursive: true);
  for (final entry in entries) {
    Directory? work, pending;
    try {
      final local = Directory(p.join(src, entry));
      final json = documents == null
          ? await _json(local)
          : jsonDecode(await documents.readText('$entry/entry.json'))
                as Map<String, dynamic>;
      final id = _identity(json);
      final page = Directory(p.join(dst, id.page));
      final finalDir = Directory(p.join(page.path, id.part));
      if (isBusy?.call(id.cid) == true) {
        result.skipped++;
        continue;
      }
      final pageType = FileSystemEntity.typeSync(page.path, followLinks: false);
      if (pageType != FileSystemEntityType.notFound) {
        _expect(page.path, FileSystemEntityType.directory);
        if (FileSystemEntity.typeSync(finalDir.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          _expect(finalDir.path, FileSystemEntityType.directory);
          final json = await _json(finalDir);
          final existing = BiliDownloadEntryInfo.fromJson(json, finalDir.path);
          if (!existing.isCompleted || _identity(json) != id) {
            throw const FormatException('目标条目已存在且冲突，已保留原文件');
          }
          await validateBiliCacheMedia(finalDir, existing);
          result.skipped++;
          continue;
        }
      }
      work = await staging.createTemp('.pili-import-');
      final holder = shared
          ? await Directory(p.join(work.path, 'pending')).create()
          : work;
      final staged = Directory(p.join(holder.path, 'entry'));
      if (documents == null) {
        await _copy(local, staged);
      } else {
        await _copyDocuments(documents, entry, staged);
      }
      await prepareBiliCacheEntry(staged);
      final fixed = await _json(staged);
      if (_identity(fixed) != id) throw const FormatException('复制期间条目标识变更');
      final imported = BiliDownloadEntryInfo.fromJson(fixed, finalDir.path)
        ..pageDirPath = page.path
        ..entryDirPath = finalDir.path;
      // The staging volume may differ from the cache volume. Finish all I/O
      // inside a private same-volume directory, deeper than the cache scan.
      var ready = staged;
      if (!shared) {
        pending = await destination.createTemp('.pili-import-');
        final holder = await Directory(p.join(pending.path, 'pending'))
            .create();
        ready = Directory(p.join(holder.path, 'entry'));
        await _copy(staged, ready);
      }
      if (isBusy?.call(id.cid) == true) {
        result.skipped++;
        continue;
      }
      // Do not yield between the conflict check and atomic publication.
      page.createSync();
      if (FileSystemEntity.typeSync(page.path, followLinks: false) !=
              FileSystemEntityType.directory ||
          FileSystemEntity.typeSync(finalDir.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
        throw FileSystemException('目标位置已被占用', finalDir.path);
      }
      ready.renameSync(finalDir.path);
      result.imported++;
      try {
        onImported?.call(imported);
      } catch (e) {
        result.errors.add('已导入 ${id.page}/${id.part}，但列表更新失败：$e');
      }
    } catch (e) {
      result._fail('$entry：$e');
    } finally {
      // Only delete directories created by this invocation, never by globbing
      // a potentially user-owned or still-active work directory on restart.
      for (final dir in [pending, work].nonNulls) {
        try {
          await dir.delete(recursive: true);
        } on FileSystemException catch (e) {
          result.errors.add('临时目录清理失败：$e');
        }
      }
      onProgress?.call(++done, total);
    }
  }
  return result;
}
