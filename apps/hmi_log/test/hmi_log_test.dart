import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hmi_log/hmi_log.dart';

void main() {
  final fixed = DateTime(2026, 12, 10, 7, 42, 47, 123);

  setUp(() async {
    await HmiLog.reset();
    HmiLog.console = false;
    HmiLog.clock = () => fixed;
  });

  tearDown(HmiLog.reset);

  test('한 줄 형식: 시각 수준 [태그] 본문', () {
    HmiLog.w('lfc', 'startContainer 차단');
    expect(HmiLog.buffer.records.single.format(),
        '07:42:47.123 W [lfc] startContainer 차단');
  });

  test('error 는 본문 뒤, 스택은 다음 줄에 붙는다', () {
    HmiLog.e('ota', '삭제 실패',
        error: StateError('x'), stackTrace: StackTrace.fromString('#0 f'));
    expect(HmiLog.buffer.records.single.message, '삭제 실패: Bad state: x\n#0 f');
  });

  test('f 는 F 로 찍히고 error·stackTrace 를 붙인다', () {
    HmiLog.f('diag', 'notify: camera FATAL', error: 'x');
    final r = HmiLog.buffer.records.single;
    expect(r.level, LogLevel.fatal);
    expect(r.format(), '07:42:47.123 F [diag] notify: camera FATAL: x');
  });

  test('minLevel 아래는 버린다', () {
    HmiLog.minLevel = LogLevel.info;
    HmiLog.d('lfc', '안 보임');
    HmiLog.i('lfc', '보임');
    expect(HmiLog.buffer.records.map((r) => r.message), ['보임']);
  });

  test('버퍼는 용량을 넘으면 오래된 것부터 버리고 태그를 처음 나온 순서로 준다', () {
    final buf = LogBuffer(capacity: 2);
    LogRecord rec(String tag) =>
        LogRecord(time: fixed, level: LogLevel.info, tag: tag, message: tag);
    buf
      ..add(rec('a'))
      ..add(rec('b'))
      ..add(rec('c'));
    expect(buf.records.map((r) => r.tag), ['b', 'c']);
    expect(buf.tags, ['b', 'c']);
  });

  test('콘솔 출력은 root zone 으로 나가 print 가로채기 zone 을 다시 타지 않는다', () {
    final printed = <String>[];
    HmiLog.console = true;
    runZoned(
      () => HmiLog.i('lfc', 'hello'),
      zoneSpecification: ZoneSpecification(
        print: (_, __, ___, line) => printed.add(line),
      ),
    );
    expect(HmiLog.buffer.records, hasLength(1));
    expect(printed, isEmpty, reason: 'Zone.root 로 나가므로 바깥 zone 의 print 를 타지 않는다');
  });

  test('runWithHmiLog: print 를 기본 태그로 가로채고, 잡히지 않은 예외·프레임워크 오류는 error 로 남긴다', () async {
    final errors = <Object>[];
    final done = Completer<void>();
    final originalOnError = FlutterError.onError;
    addTearDown(() => FlutterError.onError = originalOnError);
    runWithHmiLog(
      () async {
        // ignore: avoid_print
        print('[ROS] status=connected');
        scheduleMicrotask(() => throw StateError('boom'));
        FlutterError.reportError(const FlutterErrorDetails(exception: 'overflow'));
        await Future<void>.delayed(Duration.zero);
        done.complete();
      },
      tag: 'diag',
      onError: (e, _) => errors.add(e),
    );
    await done.future;
    final lines = HmiLog.buffer.records;
    expect(lines.first.tag, 'diag');
    expect(lines.first.message, '[ROS] status=connected');
    expect(lines.any((r) => r.level == LogLevel.error && r.message.contains('boom')), isTrue);
    expect(errors.single, isA<StateError>());
    expect(lines.any((r) => r.level == LogLevel.error && r.message.contains('overflow')),
        isTrue, reason: '프레임워크 오류는 info 가 아니라 error 로 남는다');
  });

  test('파일 로그를 켜면 같은 줄이 <dir>/<name> 에 쓰인다', () async {
    final dir = await Directory.systemTemp.createTemp('hmi_log_');
    addTearDown(() => dir.delete(recursive: true));
    await HmiLog.enableFile(dirPath: dir.path, fileName: 'lfc.log');
    HmiLog.i('lfc', '파일로');
    await HmiLog.disableFile();
    final text = await File('${dir.path}/lfc.log').readAsString();
    expect(text, '07:42:47.123 I [lfc] 파일로\n');
  });

  test('toString 은 format 과 같다', () {
    HmiLog.i('lfc', 'x');
    final r = HmiLog.buffer.records.single;
    expect(r.toString(), r.format());
  });

  test('enableFile 을 두 번 불러도 첫 파일을 유지한다', () async {
    final dir = await Directory.systemTemp.createTemp('hmi_log_');
    addTearDown(() => dir.delete(recursive: true));
    await HmiLog.enableFile(dirPath: dir.path, fileName: 'a.log');
    await HmiLog.enableFile(dirPath: dir.path, fileName: 'b.log');
    HmiLog.i('lfc', 'once');
    await HmiLog.disableFile();
    expect(File('${dir.path}/a.log').existsSync(), isTrue);
    expect(File('${dir.path}/b.log').existsSync(), isFalse);
  });

  group('runWithHmiLog 파일 로그', () {
    late FlutterExceptionHandler? originalOnError;
    setUp(() => originalOnError = FlutterError.onError);
    tearDown(() => FlutterError.onError = originalOnError);

    Future<void> run(String fileDir) {
      final done = Completer<void>();
      runWithHmiLog(() {
        HmiLog.i('ota', 'started');
        done.complete();
      }, tag: 'ota', fileDir: fileDir);
      return done.future;
    }

    test('fileDir 를 주면 <fileDir>/<tag>.log 에 쓴다', () async {
      final dir = await Directory.systemTemp.createTemp('hmi_log_');
      addTearDown(() => dir.delete(recursive: true));
      await run(dir.path);
      await HmiLog.disableFile();
      expect(File('${dir.path}/ota.log').readAsStringSync(), contains('I [ota] started'));
    });

    test('파일을 못 열어도 앱은 계속 뜨고 경고만 남긴다', () async {
      final blocker = await File('${Directory.systemTemp.path}/hmi_log_blocker_$pid').create();
      addTearDown(() => blocker.delete());
      // 일반 파일 아래로는 디렉터리를 만들 수 없다 → enableFile 실패
      await run('${blocker.path}/sub');
      final recs = HmiLog.buffer.records;
      expect(recs.first.level, LogLevel.warn);
      expect(recs.first.message, contains('failed to enable file logging'));
      expect(recs.last.message, 'started');
    });
  });
}
