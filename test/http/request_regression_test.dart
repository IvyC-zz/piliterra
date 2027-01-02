import 'dart:io';

import 'package:PiliPlus/http/dynamics.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/member.dart';
import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/download/download_manager.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/wbi_sign.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('pili-http-');
    Hive.init(dir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.localCache = await Hive.openBox('localCache');
    await GStorage.setting.put(SettingBoxKey.banWordForDyn, r'^$');
    Request();
  });
  tearDownAll(() async {
    Request.dio.close(force: true);
    await Hive.close();
    await dir.delete(recursive: true);
  });

  void mock(Dio client, Response Function(RequestOptions) respond) {
    final interceptor = InterceptorsWrapper(
      onRequest: (options, handler) => handler.resolve(respond(options)),
    );
    client.interceptors.add(interceptor);
    addTearDown(() => client.interceptors.remove(interceptor));
  }

  for (final (code, range, body, expected) in [
    (200, null, 'abcd', 'abcd'),
    (206, 'bytes 2-3/4', 'cd', 'abcd'),
    (416, 'bytes */2', 'error', 'ab'),
    (416, 'Bytes */2', 'error', 'ab'),
    (416, 'bytes */1', 'error', null),
  ]) {
    test('resume download: $code $range', () async {
      final file = File('${dir.path}/partial')..writeAsStringSync('ab');
      String? requested;
      mock(Request.http11Dio, (options) {
        requested = options.headers['range'];
        final headers = {
          'content-length': ['${body.length}'],
          if (range != null) 'content-range': [range],
        };
        return Response<ResponseBody>(
          requestOptions: options,
          statusCode: code,
          headers: Headers.fromMap(headers),
          data: ResponseBody.fromString(body, code, headers: headers),
        );
      });
      final results = <Object?>[];
      final manager = DownloadManager(
        url: 'https://example.org/video',
        path: file.path,
        onReceiveProgress: null,
        onDone: ([error]) => results.add(error),
      );
      await manager.task;
      expect(requested, 'bytes=2-');
      if (expected == null) {
        expect(manager.status, DownloadStatus.failDownload);
        expect(results.single, isNotNull);
        expect(file.existsSync(), isFalse);
      } else {
        expect(manager.status, DownloadStatus.completed);
        expect(results.single, isNull);
        expect(file.readAsBytesSync(), expected.codeUnits);
      }
    });
  }

  test(
    'WBI retries failures, shares requests and expires by full date',
    () async {
      await GStorage.localCache.clear();
      var calls = 0;
      mock(Request.dio, (options) {
        final token = '${++calls}' * 32;
        return Response(
          requestOptions: options,
          data: {
            if (calls > 1)
              'data': {
                'wbi_img': {
                  'img_url': 'https://example.org/$token.png',
                  'sub_url': 'https://example.org/$token.png',
                },
              },
          },
        );
      });
      expect(await WbiSign.getWbiKeys(), isEmpty);
      expect(GStorage.localCache.get(LocalCacheKey.timeStamp), isNull);
      final first = WbiSign.getWbiKeys();
      final concurrent = WbiSign.getWbiKeys();
      expect(await first, '2' * 32);
      expect(await concurrent, '2' * 32);
      expect(await WbiSign.getWbiKeys(), '2' * 32);
      expect(calls, 2);

      final now = DateTime.now();
      await GStorage.localCache.put(
        LocalCacheKey.timeStamp,
        DateTime(now.year - 4, now.month, now.day).millisecondsSinceEpoch,
      );
      expect(await WbiSign.getWbiKeys(), '3' * 32);
    },
  );

  test('filtered dynamics stop on repeated or empty offsets', () async {
    await GStorage.localCache.putAll({
      LocalCacheKey.mixinKey: 'a' * 32,
      LocalCacheKey.timeStamp: DateTime.now().millisecondsSinceEpoch,
    });
    final offsets = <String?>[];
    mock(Request.dio, (options) {
      offsets.add(options.queryParameters['offset']);
      return Response(
        requestOptions: options,
        data: {
          'code': 0,
          'data': {
            'items': [<String, dynamic>{}],
            'has_more': offsets.length < 4,
            'offset': offsets.length <= 2 ? 'next' : '',
          },
        },
      );
    });
    expect((await DynamicsHttp.followDynamic()).isSuccess, isTrue);
    expect(offsets, [null, 'next']);
    expect((await MemberHttp.memberDynamic(mid: 1)).isSuccess, isTrue);
    expect(offsets, [null, 'next', '']);
  });
}
