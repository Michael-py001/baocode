import 'package:baocode/kernel/claude_code/guard_setting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('guard is on unless explicitly set to false', () {
    expect(GuardSetting.enabled(null), isTrue);
    expect(GuardSetting.enabled(true), isTrue);
    expect(GuardSetting.enabled('anything'), isTrue);
    expect(GuardSetting.enabled(false), isFalse);
  });
}
