import 'package:PiliPlus/models/login/model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const valid = {
    'lot_number': 'lot',
    'captcha_output': 'output',
    'pass_token': 'pass',
    'gen_time': 'time',
  };

  test('accepts complete v4 results from the verification dialog', () {
    final data = CaptchaDataModel();
    expect(data.acceptV4(valid), isTrue);
    expect([
      data.lotNumber,
      data.captchaOutput,
      data.passToken,
      data.genTime,
    ], valid.values.toList());
  });

  test(
    'rejects incomplete or malformed v4 results without partial updates',
    () {
      for (final key in valid.keys) {
        for (final wrongValue in [null, '', 42]) {
          final data = CaptchaDataModel();
          expect(data.acceptV4({...valid, key: wrongValue}), isFalse);
          expect(data.lotNumber, isNull);
          expect(data.passToken, isNull);
        }
      }
    },
  );
}
