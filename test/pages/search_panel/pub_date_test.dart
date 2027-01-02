import 'package:PiliPlus/pages/search_panel/video/controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('end date resets only an untouched or incompatible start', () {
    final search =
        SearchVideoController(keyword: '', searchType: .video, tag: '')
          ..pubBeginDate = DateTime(2026, 1)
          ..selectPubDate(DateTime(2026, 1, 8), isBegin: false);
    final first = DateTime(2009, 6, 26);
    expect(search.pubBeginDate, first);
    expect(search.pubBegin, first.millisecondsSinceEpoch ~/ 1000);

    final start = DateTime(2020, 2, 29);
    search
      ..selectPubDate(start, isBegin: true)
      ..selectPubDate(start, isBegin: false);
    expect(search.pubBeginDate, start);
    expect(search.customPubBeginDate, isTrue);
    expect(
      search.pubEnd,
      DateTime(2020, 2, 29, 23, 59, 59).millisecondsSinceEpoch ~/ 1000,
    );

    search.selectPubDate(DateTime(2019), isBegin: false);
    expect(search.pubBeginDate, first);
    expect(search.customPubBeginDate, isFalse);
    expect(search.customPubEndDate, isTrue);
  });
}
