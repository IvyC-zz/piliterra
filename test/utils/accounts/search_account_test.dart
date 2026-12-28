import 'dart:io';

import 'package:PiliPlus/grpc/url.dart';
import 'package:PiliPlus/http/api.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/accounts/api_type.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  test('search has a new Hive index and a separate set of request paths', () {
    expect(AccountType.video.index, 3);
    expect(AccountType.search.index, 4);
    for (final path in [
      Api.searchAll,
      Api.searchByType,
      Api.searchSuggest,
      Api.liveSearch,
      Api.dynSearch,
      '${HttpString.appBaseUrl}${GrpcUrl.searchArchive}',
    ]) {
      expect(
        ApiType.apiTypeSet.entries
            .where((e) => e.value.contains(path))
            .map((e) => e.key),
        [AccountType.search],
      );
    }
    for (final path in [
      Api.hotSearchList,
      Api.searchDefault,
      Api.recommendListApp,
      Api.recommendListWeb,
    ]) {
      expect(ApiType.apiTypeSet[AccountType.recommend], contains(path));
    }
  });

  test('migration preserves the old identity once, then either role can be anonymous', () async {
    final dir = await Directory.systemTemp.createTemp('search-account-test-');
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    Hive.init(dir.path);
    GStorage.regAdapter();
    GStorage.setting = await Hive.openBox('setting');
    await Accounts.init();
    final login = LoginAccount(
      cookieJar: BiliCookieJar.fromJson({'DedeUserID': '1'}),
      accessKey: '',
      refresh: '',
      type: {AccountType.recommend},
      buvid: '',
    )..activated = true;
    await login.onChange();
    await Accounts.refresh();
    expect(Accounts.get(.search), same(login));
    await Accounts.set(.search, AnonymousAccount());
    await Accounts.refresh();
    expect(Accounts.get(.search).isLogin, isFalse);
    expect(Accounts.get(.recommend), same(login));
    await Accounts.set(.search, login);
    await Accounts.set(.recommend, AnonymousAccount());
    await Accounts.refresh();
    expect(Accounts.get(.recommend).isLogin, isFalse);
    expect(Accounts.get(.search), same(login));
  });
}
