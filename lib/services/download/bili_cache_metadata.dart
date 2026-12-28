import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/models_new/download/bili_download_media_file_info.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:path/path.dart' as p;

FileSystemEntityType _type(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false);

void _directory(Directory dir) {
  if (_type(dir.path) != FileSystemEntityType.directory) {
    throw FormatException('不是普通目录：${p.basename(dir.path)}');
  }
}

Future<Map<String, dynamic>> _read(File file) async {
  if (_type(file.path) != FileSystemEntityType.file) {
    throw FormatException('不是普通文件：${p.basename(file.path)}');
  }
  return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
}

Directory _mediaDirectory(Directory entryDir, String? tag) {
  if (tag == null ||
      !RegExp(r'^[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*$').hasMatch(tag) ||
      RegExp(
        r'^(?:con|prn|nul|aux|com[1-9]|lpt[1-9])(?:\.|$)',
        caseSensitive: false,
      ).hasMatch(tag)) {
    throw const FormatException('无效的 type_tag');
  }
  return Directory(p.join(entryDir.path, tag));
}

/// Both import and duplicate detection use the files that offline playback opens.
Future<void> validateBiliCacheMedia(
  Directory entryDir,
  BiliDownloadEntryInfo entry,
) async {
  _directory(entryDir);
  final dir = _mediaDirectory(entryDir, entry.typeTag);
  _directory(dir);
  final names = switch (entry.mediaType) {
    1 => [PathUtils.videoNameType1],
    2 => [
      PathUtils.videoNameType2,
      if (!entry.audioOnly && entry.hasDashAudio) PathUtils.audioNameType2,
    ],
    _ => throw FormatException('不支持的 media_type：${entry.mediaType}'),
  };
  for (final name in names) {
    final file = File(p.join(dir.path, name));
    if (_type(file.path) != FileSystemEntityType.file ||
        await file.length() == 0) {
      throw FormatException('媒体文件缺失、为空或不是普通文件：$name');
    }
  }
}

const _languages = {
  'zh': '中文',
  'en': 'English',
  'ja': '日本語',
  'es': 'Español',
  'ar': 'العربية',
  'pt': 'Português',
  'th': 'ภาษาไทย',
  'id': 'Bahasa Indonesia',
  'ru': 'Русский',
  'fr': 'Français',
  'de': 'Deutsch',
  'ko': '한국어',
};

Future<void> _subtitles(Directory entryDir, Map<String, dynamic> entry) async {
  final dir = Directory(p.join(entryDir.path, PathUtils.subtitleDir));
  if (_type(dir.path) == FileSystemEntityType.notFound) return;
  _directory(dir);
  final existing = {
    for (final sub in entry['subtitles'] as List? ?? []) sub['id'] as int: sub,
  };
  final subs = <dynamic>[];
  final files = await dir.list(followLinks: false).toList();
  files.sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    if (p.extension(file.path) != PathUtils.subtitleExt) continue;
    final stem = p.basenameWithoutExtension(file.path);
    final id = int.tryParse(stem);
    if (id == null || id < 0 || id.toString() != stem) {
      throw FormatException('无效的字幕文件名：$stem');
    }
    final data = await _read(File(file.path));
    if (data['body'] is! List) throw FormatException('字幕缺少 body：$stem');
    final previous = existing[id];
    if (previous != null) {
      subs.add(previous);
      continue;
    }
    final lang = (data['lang'] as String? ?? '').trim().toLowerCase();
    final ai = data['type'].toString().toLowerCase().contains('ai');
    final doc = _languages[lang] ?? (lang.isEmpty ? '字幕' : lang.toUpperCase());
    subs.add({
      'id': id,
      'lan': lang.isEmpty ? 'und' : '${ai ? 'ai-' : ''}$lang',
      'type': ai ? 1 : 0,
      'lan_doc': ai ? '$doc（AI）' : doc,
    });
  }
  if (subs.isNotEmpty) entry['subtitles'] = subs;
}

void _dashIndex(Map<String, dynamic> index, Map<String, dynamic> entry) {
  index['duration'] ??= ((entry['total_time_milli'] as int) / 1000).round();
  for (final key in ['video', 'audio']) {
    for (final track in index[key] as List? ?? []) {
      for (final field in [
        'id',
        'bandwidth',
        'codecid',
        'size',
        'width',
        'height',
        'dash_drm_type',
      ]) {
        track[field] ??= 0;
      }
      track['frame_rate'] = track['frame_rate']?.toString() ?? '';
      track['base_url'] ??= '';
      track['md5'] ??= '';
      track['no_rexcode'] ??= false;
    }
  }
  final media = Type2.fromJson(index);
  if (media.video.isEmpty) throw const FormatException('缺少 DASH 视频轨');
  final audio = entry['audio_only'] == true
      ? media.video.first
      : media.audio?.firstOrNull;
  if (entry['has_dash_audio'] == true && audio == null) {
    throw const FormatException('缺少 DASH 音轨');
  }
  if (audio != null && audio.id > 0) entry['prefered_audio_quality'] = audio.id;
}

/// Repairs metadata only in a private entry directory already copied by the importer.
Future<BiliDownloadEntryInfo> prepareBiliCacheEntry(
  Directory stagedEntry,
) async {
  if (p.split(stagedEntry.path).contains('..')) {
    throw const FormatException('无效的暂存目录');
  }
  // The importer canonicalizes the user-selected root (e.g. /sdcard).
  // Check components from the root down before opening any staged child.
  var ancestor = '';
  for (final part in p.split(stagedEntry.absolute.path)) {
    ancestor = p.join(ancestor, part);
    _directory(Directory(ancestor));
  }
  final file = File(p.join(stagedEntry.path, 'entry.json'));
  final entry = await _read(file);
  if (entry['is_completed'] != true) throw const FormatException('缓存未下载完成');
  final mediaDir = _mediaDirectory(stagedEntry, entry['type_tag'] as String?);
  _directory(mediaDir);
  final indexFile = File(p.join(mediaDir.path, 'index.json'));
  final season = entry['season_id'];
  if (entry['ep'] == null && (season == 0 || season == '0' || season == '')) {
    entry.remove('season_id');
  }
  entry['prefered_video_quality'] ??=
      entry['video_quality'] ?? int.tryParse(entry['type_tag']) ?? 0;
  entry['quality_pithy_description'] ??= '';
  entry['bvid'] ??= '';
  final mtime = file.lastModifiedSync().millisecondsSinceEpoch;
  entry['time_update_stamp'] ??= mtime;
  entry['time_create_stamp'] ??= mtime;
  if (entry['page_data'] case final Map page) {
    page['has_alias'] ??= false;
    for (final key in ['tid', 'width', 'height', 'rotate']) {
      page[key] ??= 0;
    }
  }
  Map<String, dynamic>? index;
  // MP4 playback needs only 0.mp4; don't fabricate a DASH index for it.
  if (entry['media_type'] == 2 ||
      _type(indexFile.path) != FileSystemEntityType.notFound) {
    index = await _read(indexFile);
    index['user_agent'] ??= 'Bilibili Freedoooooom/MarkII';
    index['referer'] ??= 'https://www.bilibili.com/';
    if (entry['media_type'] == 2) {
      _dashIndex(index, entry);
    } else if (entry['media_type'] == 1) {
      final mp4 = Type1.fromJson(index);
      if (mp4.segmentList.length > 1) throw const FormatException('不支持分段 MP4');
    }
  }
  await _subtitles(stagedEntry, entry);
  final model = BiliDownloadEntryInfo.fromJson(entry, stagedEntry.path);
  if ((model.ep == null && model.pageData == null) ||
      (model.ep != null && (model.source == null || model.seasonId == null)) ||
      !RegExp(r'^[1-9]\d*$').hasMatch(model.pageId) ||
      model.cid <= 0 ||
      (entry['subtitles'] != null && model.subtitles == null)) {
    throw const FormatException('无效的分组、条目或字幕信息');
  }
  await validateBiliCacheMedia(stagedEntry, model);
  // Replace directory entries rather than mutating another potential hard link.
  Future<void> replace(File target, Map<String, dynamic> json) async {
    final text = jsonEncode(json);
    await target.delete();
    await target.create(exclusive: true);
    await target.writeAsString(text);
  }

  if (index != null) await replace(indexFile, index);
  await replace(file, entry);
  return model;
}
