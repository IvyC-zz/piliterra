import 'dart:io';

import 'package:PiliPlus/pages/setting/models/model.dart';
import 'package:PiliPlus/pages/setting/widgets/local_directory_picker.dart';
import 'package:PiliPlus/services/download/bili_cache_import.dart';
import 'package:PiliPlus/services/download/download_service.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

const _official = '/storage/emulated/0/Android/data/tv.danmaku.bili/download';
String get _defaultStage => p.join(p.dirname(downloadPath), 'pili_migrate');

// The system grants access to a document tree, not to its filesystem path.
class _AndroidCacheTree implements BiliCacheDocumentSource {
  const _AndroidCacheTree(this.root);
  final String root;
  static const _channel = MethodChannel('piliterra/cache_import');

  Future<bool> authorize() async =>
      await _channel.invokeMethod<bool>('authorize', {'path': root}) ?? false;

  Map<String, String> _args(String relative) => {
    'root': root,
    'relative': relative,
  };

  @override
  Future<Map<String, bool>> list(String relative) async =>
      (await _channel.invokeMapMethod<String, bool>('list', _args(relative)))!;

  @override
  Future<String> readText(String relative) async =>
      (await _channel.invokeMethod<String>('readText', _args(relative)))!;

  @override
  Future<void> copyFile(String relative, File target) => _channel.invokeMethod(
    'copyFile',
    {..._args(relative), 'target': target.path},
  );
}

// Settings and search can both show the row; they must share one operation.
typedef _Status = ({bool running, String message, double? progress});
final _status = ValueNotifier<_Status>((
  running: false,
  message: '',
  progress: null,
));

Future<Directory> _localSource(Directory staged) async {
  final original = Directory(_official);
  try {
    if (!await original.list(followLinks: false).isEmpty ||
        !staged.existsSync()) {
      return original;
    }
  } on FileSystemException {
    if (!staged.existsSync()) {
      throw FileSystemException(
        '无法读取原版目录。请将原版 download 内的各视频目录复制到下列目录，然后重试',
        staged.path,
      );
    }
  }
  return staged;
}

Future<void> _run(String stage) async {
  if (_status.value.running) return;
  _status.value = (running: true, message: '正在查找离线缓存…', progress: null);
  var message = '';
  try {
    final service = Get.find<DownloadService>();
    await service.waitForInitialization;
    final staged = Directory(
      p.basename(stage) == 'src' ? stage : p.join(stage, 'src'),
    );
    final publicSource =
        Platform.isAndroid &&
        RegExp(r'^/storage/emulated/\d+/(?!Android/(?:data|obb)/)')
            .hasMatch(staged.path);
    final tree = publicSource ? _AndroidCacheTree(staged.path) : null;
    if (tree != null && !await tree.authorize()) {
      message = '未获授权，未开始导入。请在系统选择器中选择 ${staged.path}，并点「使用此文件夹」。';
      return;
    }
    final source = tree == null ? await _localSource(staged) : staged;
    final result = await importBiliCache(
      source: source,
      documents: tree,
      staging: Directory(tree != null ? downloadPath : staged.parent.path),
      destination: Directory(downloadPath),
      isBusy: (cid) =>
          service.curCid == cid ||
          service.waitDownloadQueue.any((e) => e.cid == cid),
      onImported: service.registerImportedEntry,
      onProgress: (done, total) => _status.value = (
        running: true,
        message: '已处理 $done / $total 项',
        progress: total == 0 ? null : done / total,
      ),
    );
    message =
        '新增成功 ${result.imported} 项 / 跳过已有或下载中 ${result.skipped} 项 / 失败 ${result.failed} 项';
    if (result.imported + result.skipped + result.failed == 0) {
      message +=
          '\n没有找到离线条目。请确认 ${source.path} 下直接包含各视频目录；原版目录受限时可将副本放入 ${staged.path}。';
    }
    if (result.errors.isNotEmpty) {
      message += '\n${result.errors.take(8).join('\n')}';
      if (result.errors.length > 8) {
        message += '\n另有 ${result.errors.length - 8} 条提示。';
      }
    }
  } catch (e) {
    message = '导入未完成：$e\n请确认中转目录可读写且空间充足；受系统限制时可使用默认中转目录。';
  } finally {
    _status.value = (running: false, message: message, progress: null);
  }
}

class BiliCacheImportModel extends NormalModel {
  const BiliCacheImportModel()
    : super(title: 'B站离线缓存导入', subtitle: '从哔哩哔哩原版缓存增量导入');

  @override
  Widget get widget => ValueListenableBuilder<_Status>(
    valueListenable: _status,
    builder: (context, status, _) {
      void configure() => showDialog<void>(
        context: context,
        builder: (_) => const _ImportDialog(),
      );
      return ListTile(
        leading: const Icon(Icons.file_download_outlined),
        title: Text(effectiveTitle),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(status.message.isNotEmpty ? status.message : '点击导入；右侧配置中转目录'),
            if (status.running) LinearProgressIndicator(value: status.progress),
          ],
        ),
        trailing: TextButton(
          onPressed: status.running ? null : configure,
          child: const Text('配置'),
        ),
        onTap: status.running
            ? null
            : () {
                final stage = Pref.biliCacheStagingPath;
                if (stage == null) {
                  configure();
                } else {
                  _run(stage);
                }
              },
      );
    },
  );
}

class _ImportDialog extends StatefulWidget {
  const _ImportDialog();

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  final _path = TextEditingController(
    text: Pref.biliCacheStagingPath ?? _defaultStage,
  );
  String? _hint;

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  String? _stage() {
    final text = _path.text.trim();
    if (!p.isAbsolute(text)) {
      setState(() => _hint = '请输入可读写的本地绝对路径，不支持文档或云盘链接。');
      return null;
    }
    final path = p.normalize(text);
    if (p.equals(path, _official) || p.isWithin(_official, path)) {
      setState(() => _hint = '原版缓存为只读，请使用独立的中转目录。');
      return null;
    }
    setState(() => _hint = null);
    return path;
  }

  Future<void> _pick() async {
    try {
      final input = _path.text.trim();
      final path = await showLocalDirectoryPicker(
        context,
        initial: p.isAbsolute(input) && Directory(input).existsSync()
            ? Directory(input)
            : Directory(p.dirname(downloadPath)),
      );
      if (!mounted || path == null) return;
      setState(() {
        _path.text = path;
        _hint = null;
      });
    } catch (e) {
      if (mounted) setState(() => _hint = '无法选择目录，请手动输入：$e');
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('配置导入中转目录'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SelectableText('原版目录（只读）：\n$_official'),
        const SizedBox(height: 8),
        const Text(
          '请将原版 download 内的各视频目录复制到「中转目录/src/」，不要移动原文件。使用手机公共存储时，也可直接填写 src 目录；首次导入请在系统选择器中授权该 src 文件夹。导入不会修改源文件。',
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _path,
          decoration: const InputDecoration(
            labelText: '中转目录（可读写）',
            border: OutlineInputBorder(),
          ),
        ),
        Wrap(
          children: [
            TextButton(
              onPressed: _pick,
              child: const Text('选择目录'),
            ),
            TextButton(
              onPressed: () => setState(() {
                _path.text = _defaultStage;
                _hint = null;
              }),
              child: const Text('使用默认目录'),
            ),
          ],
        ),
        if (_hint != null) Text(_hint!),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      FilledButton(
        onPressed: () async {
          final stage = _stage();
          if (stage == null) return;
          try {
            await GStorage.setting.put(
              SettingBoxKey.biliCacheStagingPath,
              stage,
            );
            if (context.mounted) Navigator.pop(context);
          } catch (e) {
            if (mounted) setState(() => _hint = '保存失败：$e');
          }
        },
        child: const Text('保存'),
      ),
    ],
  );
}
