import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/grpc/bilibili/community/service/dm/v1.pb.dart';
import 'package:PiliPlus/pages/danmaku/controller.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

class _Player extends Fake implements PlPlayerController {
  @override
  bool get mergeDanmaku => false;

  @override
  late DataSource dataSource;
}

class _Controller extends PlDanmakuController {
  _Controller(_Player player) : super(1, player, true);

  final received = <String>[];

  @override
  void handleDanmaku(List<DanmakuElem> elems) {
    received.addAll(elems.map((e) => e.content));
  }
}

class _File extends Fake implements File {
  final read = Completer<Uint8List>();
  int reads = 0;

  @override
  bool existsSync() => true;

  @override
  Future<Uint8List> readAsBytes() {
    reads++;
    return read.future;
  }

  void finish(String text) => read.complete(
    DmSegMobileReply(elems: [DanmakuElem(content: text)]).writeToBuffer(),
  );
}

class _FileSource extends Fake implements FileSource {
  _FileSource(this.dir);

  @override
  final String dir;
}

void main() {
  for (final lateFirst in [false, true]) {
    test(
      'offline playlist loads next episode (late first: $lateFirst)',
      () async {
        final first = _File();
        final next = _File();
        final files = {
          path.join('first', PathUtils.danmakuName): first,
          path.join('next', PathUtils.danmakuName): next,
        };
        await IOOverrides.runZoned(() async {
          final player = _Player()..dataSource = _FileSource('first');
          final controller = _Controller(player)..initFileDmIfNeeded();
          if (!lateFirst) {
            first.finish('first');
            await Future<void>.delayed(Duration.zero);
            expect(controller.received, ['first']);
          }

          player.dataSource = _FileSource('next');
          controller
            ..reset(2)
            ..getCurrentDanmaku(1000)
            ..getCurrentDanmaku(1100);
          expect(next.reads, 1);
          next.finish('next');
          if (lateFirst) first.finish('first');
          await Future<void>.delayed(Duration.zero);
          expect(controller.received, [if (!lateFirst) 'first', 'next']);
        }, createFile: (name) => files[name]!);
      },
    );
  }
}
