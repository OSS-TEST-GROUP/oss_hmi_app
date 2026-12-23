import 'dart:async';

import 'package:flutter/widgets.dart';

import 'log_buffer.dart';
import 'log_record.dart';
import 'rolling_file_logger.dart';

/// HMI 앱 공통 로그 진입점.
///
/// 한 건을 [LogRecord.format] 한 줄로 만들어 세 곳에 같이 남긴다.
/// - 콘솔: 항상(끌 수 있음). 보드에서는 `docker logs` 로 본다.
/// - [buffer]: 화면 로그 창([HmiLogSheet])이 읽는다.
/// - 파일: [enableFile] 로 켰을 때만.
///
/// 왜 static 인가: 런처는 여러 앱을 한 프로세스에 띄우므로 버퍼·출력처가 하나여야
/// 앱별 로그가 한 곳에 모인다. 앱마다 인스턴스를 들면 다시 흩어진다.
class HmiLog {
  HmiLog._();

  /// 화면 로그 창이 보는 버퍼.
  static final LogBuffer buffer = LogBuffer();

  /// 콘솔에도 쓸지. 테스트에서 소음을 줄일 때 끈다.
  static bool console = true;

  /// 이보다 낮은 수준은 버린다.
  static LogLevel minLevel = LogLevel.debug;

  /// 태그 없이 들어온 줄(`print`·`debugPrint` 를 가로챈 것)에 붙일 태그.
  static String defaultTag = 'app';

  /// 테스트용 시계.
  static DateTime Function() clock = DateTime.now;

  static RollingFileLogger? _file;

  /// 디버그 로그.
  static void d(String tag, String message) => log(LogLevel.debug, tag, message);

  /// 일반 로그.
  static void i(String tag, String message) => log(LogLevel.info, tag, message);

  /// 경고 — 동작은 계속되지만 사용자가 알아야 할 일.
  static void w(String tag, String message, {Object? error, StackTrace? stackTrace}) =>
      log(LogLevel.warn, tag, message, error: error, stackTrace: stackTrace);

  /// 오류 — 요청이 실패했거나 예외가 났다.
  static void e(String tag, String message, {Object? error, StackTrace? stackTrace}) =>
      log(LogLevel.error, tag, message, error: error, stackTrace: stackTrace);

  /// 치명 — 시스템이 치명 상태임을 알린다(예: 진단 상태 FATAL). 앱 자체 오류는 [e].
  static void f(String tag, String message, {Object? error, StackTrace? stackTrace}) =>
      log(LogLevel.fatal, tag, message, error: error, stackTrace: stackTrace);

  /// 수준을 직접 정해 남긴다. [error] 는 본문 뒤에, [stackTrace] 는 다음 줄부터 붙는다.
  static void log(
    LogLevel level,
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (level.index < minLevel.index) return;
    final text = StringBuffer(message);
    if (error != null) text.write(': $error');
    if (stackTrace != null) text.write('\n$stackTrace');
    final record = LogRecord(
      time: clock(),
      level: level,
      tag: tag,
      message: text.toString(),
    );
    final line = record.format();
    buffer.add(record);
    // Zone.root 로 쓴다 — 가로채는 zone 의 print 로 보내면 다시 이리로 돌아온다.
    if (console) Zone.root.print(line);
    _file?.addLine(line);
  }

  /// `print`·`debugPrint` 로 들어온 줄을 받는다. 수준은 info, 태그는 [defaultTag].
  /// 아직 [HmiLog] 로 옮기지 않은 코드의 줄도 같은 형식으로 같은 곳에 모이게 한다.
  static void capturePrint(String line) => log(LogLevel.info, defaultTag, line);

  /// 파일 로그를 켠다. 이미 켜져 있으면 그대로 둔다.
  static Future<void> enableFile({
    required String dirPath,
    required String fileName,
    int maxBytes = 10 * 1024 * 1024,
    int maxFiles = 5,
  }) async {
    if (_file != null) return;
    final file = RollingFileLogger(
      dirPath: dirPath,
      fileName: fileName,
      maxBytes: maxBytes,
      maxFiles: maxFiles,
    );
    await file.start();
    _file = file;
  }

  /// 파일 로그를 끄고 남은 줄을 써 넣는다.
  static Future<void> disableFile() async {
    final file = _file;
    _file = null;
    await file?.stop();
  }

  /// 테스트용 — 상태를 처음으로 돌린다.
  @visibleForTesting
  static Future<void> reset() async {
    await disableFile();
    buffer.clear();
    console = true;
    minLevel = LogLevel.debug;
    defaultTag = 'app';
    clock = DateTime.now;
  }
}

/// 앱 main 에서 쓴다. [body] 를 로그 수집 zone 안에서 실행한다.
///
/// - `print`·`debugPrint` 를 [HmiLog.capturePrint] 로 보낸다(콘솔에도 그대로 나간다).
/// - 잡히지 않은 예외와 프레임워크 오류([FlutterError.onError])를 error 로 남긴다.
///   잡히지 않은 예외는 [onError] 도 부른다.
/// - [fileDir] 를 주면 `<fileDir>/<tag>.log` 로 파일 로그를 켠다.
void runWithHmiLog(
  FutureOr<void> Function() body, {
  required String tag,
  String? fileDir,
  void Function(Object error, StackTrace stackTrace)? onError,
}) {
  HmiLog.defaultTag = tag;
  runZonedGuarded(
    () async {
      // 바인딩과 runApp 은 같은 zone 이어야 한다 — 밖에서 초기화하면 zone 불일치 경고가 난다.
      WidgetsFlutterBinding.ensureInitialized();
      // 프레임워크 오류(레이아웃·assert 등)는 기본 경로로 가면 debugPrint → info 로 묻힌다.
      FlutterError.onError = (details) => HmiLog.e(tag, details.toString(),
          stackTrace: details.stack);
      if (fileDir != null) {
        try {
          await HmiLog.enableFile(dirPath: fileDir, fileName: '$tag.log');
        } catch (e) {
          // 파일을 못 열어도 앱은 떠야 한다 — 콘솔·화면 로그는 계속 남는다.
          HmiLog.w(tag, 'failed to enable file logging ($fileDir)', error: e);
        }
      }
      await body();
    },
    (error, stackTrace) {
      HmiLog.e(tag, 'unhandled exception', error: error, stackTrace: stackTrace);
      onError?.call(error, stackTrace);
    },
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => HmiLog.capturePrint(line),
    ),
  );
}
