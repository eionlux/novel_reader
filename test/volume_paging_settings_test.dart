import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/services/reader_settings.dart';

void main() {
  test('音量键翻页默认开启', () {
    expect(ReaderSettings().volumePaging, isTrue);
  });

  test('音量键翻页开关能保存并读回', () {
    final off = ReaderSettings().copyWith(volumePaging: false);
    final back = ReaderSettings.fromJson(off.toJson());
    expect(back.volumePaging, isFalse);
    // 旧版设置文件里没有这个字段：默认开启
    final legacy = ReaderSettings.fromJson({'fontSize': 20});
    expect(legacy.volumePaging, isTrue);
  });
}
