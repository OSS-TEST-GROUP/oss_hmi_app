import 'package:flutter_test/flutter_test.dart';
import 'package:hmi_log/hmi_log.dart';

void main() {
  group('logLine', () {
    test('분류: 무슨 일 + 키=값', () {
      expect(logLine('response', 'info list', {'count': 12}),
          'response: info list count=12');
    });

    test('필드가 없으면 분류와 내용만', () {
      expect(logLine('link', 'up'), 'link: up');
    });

    test('null 값은 뺀다', () {
      expect(logLine('diag', 'x', {'a': 1, 'b': null}), 'diag: x a=1');
    });

    test('공백·따옴표·= 가 있거나 빈 값은 따옴표로 감싼다', () {
      expect(logLine('diag', 'x', {'name': 'front lidar'}),
          'diag: x name="front lidar"');
      expect(logLine('diag', 'x', {'raw': 'say "hi"'}), r'diag: x raw="say \"hi\""');
      expect(logLine('diag', 'x', {'kv': 'a=b'}), 'diag: x kv="a=b"');
      expect(logLine('diag', 'x', {'empty': ''}), 'diag: x empty=""');
    });

    test('줄바꿈은 \\n 으로 바꿔 한 줄을 유지한다', () {
      expect(logLine('diag', 'x', {'raw': 'a\nb'}), r'diag: x raw=a\nb');
    });

    test('긴 값은 maxValueLength 에서 자르고 남은 길이를 적는다', () {
      final long = 'a' * (maxValueLength + 5);
      expect(logLine('diag', 'x', {'raw': long}),
          'diag: x raw=${'a' * maxValueLength}…(+5)');
    });
  });
}
