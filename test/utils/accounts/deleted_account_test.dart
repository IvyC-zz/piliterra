import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

LoginAccount _account() => LoginAccount(
  cookieJar: BiliCookieJar.fromJson({
    'DedeUserID': '123',
    'bili_jct': 'csrf',
  }),
  accessKey: 'access-key',
  refresh: 'refresh-token',
  buvid: 'test-buvid',
);

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('piliplus-account-test-');
    Hive.init(tempDir.path);
    GStorage.regAdapter();
    GStorage.setting = await Hive.openBox('setting');
    await GStorage.setting.put(SettingBoxKey.buvid, 'test-buvid');
    Accounts.account = await Hive.openBox<LoginAccount>('account');
  });

  setUp(() => Accounts.account.clear());

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  test(
    'old JSON without an expiry and new Hive expiry are compatible',
    () async {
      final json = _account().toJson();
      expect(json.containsKey('expires_in'), isFalse);
      expect(LoginAccount.fromJson(json).expiresIn, isNull);
      final expires = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 864000;
      final account = LoginAccount.fromJson({...json, 'expires_in': expires});
      await account.refreshTokenIfNeeded();
      await account.onChange();
      await Accounts.account.flush();
      final snapshot = await Hive.openBox<LoginAccount>(
        'snapshot',
        bytes: await File(Accounts.account.path!).readAsBytes(),
      );
      expect(snapshot.get('123')!.toJson(), {
        ...json,
        'expires_in': expires,
      });
    },
  );

  test('rotated CSRF is read from the current account cookies', () {
    final account = _account();
    expect(account.csrf, 'csrf');
    final updated = BiliCookieJar.fromJson({'bili_jct': 'rotated'});
    account.cookieJar.domainCookies['bilibili.com']!['/']!.addAll(
      updated.domainCookies['bilibili.com']!['/']!,
    );
    expect(account.csrf, 'rotated');
  });

  test('late account changes cannot recreate a deleted account', () async {
    final account = _account();
    await account.onChange();
    expect(Accounts.account.containsKey('123'), isTrue);

    final lateResponse = Completer<void>();
    final persistLateResponse = lateResponse.future.then((_) {
      account.cookieJar.saveFromResponse(
        Uri.parse('https://www.bilibili.com'),
        [Cookie('SESSDATA', 'late-cookie')..setBiliDomain()],
      );
      return account.onChange();
    });

    await account.delete();
    lateResponse.complete();
    await persistLateResponse;

    expect(Accounts.account.containsKey('123'), isFalse);
  });

  test(
    'delete tombstone is active before asynchronous deletion completes',
    () async {
      final account = _account();
      await account.onChange();

      final deletion = account.delete();
      await account.onChange();
      await deletion;

      expect(Accounts.account.containsKey('123'), isFalse);
    },
  );
}
