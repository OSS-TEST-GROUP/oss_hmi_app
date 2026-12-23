/// 로그 한 줄의 수준. 문자 하나로 줄에 찍힌다(D/I/W/E/F).
///
/// MMF(C++) 로거의 LOG_ERROR / LOG_FATAL 구분을 따른다 — [error] 는 앱이 하려던 일이
/// 실패한 것(요청·연결 실패, 예외), [fatal] 은 시스템이 치명 상태임을 알리는 것
/// (예: 진단 상태 FATAL). 둘을 섞으면 로그에서 차량 쪽 치명 상태를 골라낼 수 없다.
enum LogLevel {
  debug('D'),
  info('I'),
  warn('W'),
  error('E'),
  fatal('F');

  const LogLevel(this.letter);

  /// 줄 앞에 찍히는 문자.
  final String letter;
}

/// 로그 한 건. 콘솔·화면·파일이 모두 [format] 한 같은 문자열을 쓴다.
class LogRecord {
  /// 로그 한 건을 만든다.
  const LogRecord({
    required this.time,
    required this.level,
    required this.tag,
    required this.message,
  });

  /// 기록된 시각(로컬).
  final DateTime time;

  /// 수준.
  final LogLevel level;

  /// 어느 앱·모듈이 쓴 줄인지 — 런처 안에서는 여러 앱이 한 버퍼를 쓰므로 필수다.
  final String tag;

  /// 본문. 여러 줄(스택 트레이스 등)일 수 있다.
  final String message;

  /// `07:42:47.123 W [lfc] 본문` 형식으로 만든다.
  String format() => '${_clock(time)} ${level.letter} [$tag] $message';

  static String _clock(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    final ms = t.millisecond.toString().padLeft(3, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.$ms';
  }

  @override
  String toString() => format();
}
