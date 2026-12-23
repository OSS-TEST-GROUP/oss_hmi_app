// QA(docs/qa): Rviz2Controller — 기존 테스트가 닿지 않던 경로 보강.
//
//   - start(rect:) → AGL_SHELL_FULLSCREEN=0 + _waitForRvizSurface(마커 대기/타임아웃)
//   - showRviz2(rect:) → SetAppNormal/Float/Scale 기하 순서
//   - stop 실패 → refreshStatus 롤백, runner 예외 → lastError
//   - 로그 링버퍼(_logCapacity=300) 초과 시 오래된 줄 제거
//   - onInit 폴링 Timer 콜백
//
// 지연(Future.delayed 2s/5s, Timer.periodic)은 testWidgets 의 fake-async 시계를
// pump 로 앞당겨 실제 대기 없이 결정론적으로 검증한다. showRviz2/tailLogs 는
// 네이티브 gRPC·Process.start 를 타므로(ProcessRunner seam 밖) start 경로에서는
// 대역 서브클래스로 막는다.
import 'dart:io';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:rviz2_panel/config/app_config.dart';
import 'package:rviz2_panel/controller/rviz2_controller.dart';
import 'package:rviz2_panel/data/rviz2_data.dart';

/// 호출을 기록하고, `docker logs --tail 80`(서페이스 대기) 응답을 순서대로 돌려주는 fake.
ProcessRunner _recordingRunner(
  List<List<String>> capture, {
  List<String> surfaceLogs = const [],
  int stopExit = 0,
  String inspectOut = 'running|||0',
}) {
  var surfaceIdx = 0;
  return (String exe, List<String> args) async {
    capture.add([exe, ...args]);
    if (args.contains('inspect')) return ProcessResult(0, 0, inspectOut, '');
    if (args.contains('logs')) {
      final out = surfaceIdx < surfaceLogs.length ? surfaceLogs[surfaceIdx] : '';
      surfaceIdx++;
      return ProcessResult(0, 0, out, '');
    }
    if (args.isNotEmpty && args.first == 'stop') {
      return ProcessResult(0, stopExit, '', '');
    }
    return ProcessResult(0, 0, '', '');
  };
}

/// showRviz2/tailLogs(네이티브 gRPC·Process.start)를 기록만 하는 대역.
class _NoShellController extends Rviz2Controller {
  _NoShellController({required super.cfg, super.run});

  Rect? shownRect;
  bool shown = false;
  int tailCalls = 0;

  @override
  Future<void> showRviz2({Rect? rect}) async {
    shown = true;
    shownRect = rect;
  }

  @override
  Future<void> tailLogs() async => tailCalls++;
}

int _surfacePolls(List<List<String>> cap) =>
    cap.where((c) => c.contains('logs') && c.contains('80')).length;

void main() {
  group('start(rect:) — 패널 사각형 기동', () {
    testWidgets('풀화면 롤을 끄고, homebar 마커가 보일 때까지 기다린 뒤 showRviz2(rect)',
        (tester) async {
      final cap = <List<String>>[];
      final c = _NoShellController(
        cfg: AppConfig.defaults(),
        // 첫 폴링은 마커 없음(2초 대기 후 재시도), 두 번째에 마커 등장(5초 여유 후 반환).
        run: _recordingRunner(cap, surfaceLogs: ['cage 시작', '... homebar 표시 시도 ...']),
      );
      const rect = Rect.fromLTWH(100, 50, 800, 600);

      var done = false;
      c.start(rect: rect).then((_) => done = true);
      await tester.pump();
      expect(_surfacePolls(cap), 1);
      expect(done, isFalse);

      await tester.pump(const Duration(seconds: 2)); // 재시도
      expect(_surfacePolls(cap), 2);
      expect(done, isFalse); // 마커 후 5초 여유 중

      await tester.pump(const Duration(seconds: 5));
      expect(done, isTrue);

      final run = cap.firstWhere((e) => e.length > 1 && e[1] == 'run');
      final i = run.indexOf('AGL_SHELL_FULLSCREEN=0');
      expect(i, greaterThan(0));
      expect(run[i - 1], '-e');
      expect(c.shown, isTrue);
      expect(c.shownRect, rect);
      expect(c.tailCalls, 1);
      c.onClose();
    });

    // 주: 타임아웃(90초) 경로는 데드라인을 실제 시계(DateTime.now)로 재므로 fake-async
    // 로 앞당길 수 없다 — 실대기 없이 결정론적으로 검증할 수 없어 제외한다.

    test('rect 가 없으면 AGL_SHELL_FULLSCREEN 를 넣지 않고 대기도 하지 않는다', () async {
      final cap = <List<String>>[];
      final c = _NoShellController(
          cfg: AppConfig.defaults(), run: _recordingRunner(cap));
      await c.start(extraEnv: const {'ROS_DOMAIN_ID': '42'});
      final run = cap.firstWhere((e) => e.length > 1 && e[1] == 'run');
      expect(run, isNot(contains('AGL_SHELL_FULLSCREEN=0')));
      expect(run, contains('ROS_DOMAIN_ID=42'));
      expect(_surfacePolls(cap), 0);
      expect(c.shownRect, isNull);
      c.onClose();
    });
  });

  test('showRviz2(rect:) — SetAppNormal → Float(x,y) → Scale(w,h) 순서로 기하를 보낸다',
      () async {
    final cap = <List<String>>[];
    final cfg = AppConfig.defaults();
    final c = Rviz2Controller(cfg: cfg, run: _recordingRunner(cap));
    await c.showRviz2(rect: const Rect.fromLTWH(10.4, 20.6, 640.2, 480.7));
    final grpc = cap
        .where((call) => call.contains('grpcurl'))
        .map((call) =>
            '${call.last.split('/').last} ${call[call.indexOf('-d') + 1]}')
        .toList();
    final id = cfg.rvizAppId;
    expect(grpc.take(3).toList(), [
      'SetAppNormal {"app_id":"$id"}',
      'SetAppFloat {"app_id":"$id","x_pos":10,"y_pos":21}',
      'SetAppScale {"app_id":"$id","width":640,"height":481}',
    ]);
    c.onClose();
  });

  test('stop 실패(exit!=0) → showHome 없이 refreshStatus 로 상태 복원', () async {
    final cap = <List<String>>[];
    final c = Rviz2Controller(
      cfg: AppConfig.defaults(),
      run: _recordingRunner(cap, stopExit: 1, inspectOut: 'running|||0'),
    );
    await c.stop();
    // 낙관적 exited 가 inspect 결과(running)로 되돌아간다.
    expect(c.container.value.state, ContainerState.running);
    expect(cap.any((e) => e.contains('grpcurl')), isFalse);
    c.onClose();
  });

  test('runner 가 예외를 던지면 lastError 에 남기고 notInstalled', () async {
    final c = Rviz2Controller(
      cfg: AppConfig.defaults(),
      run: (exe, args) async => throw const OSError('no such file', 2),
    );
    await c.refreshStatus();
    expect(c.lastError.value, contains('Failed to run docker'));
    expect(c.container.value.state, ContainerState.notInstalled);
    c.onClose();
  });

  test('tailLogs: 300줄 링버퍼 — 넘치면 오래된 줄을 버린다', () async {
    final many = List.generate(350, (i) => 'line $i').join('\n');
    final c = Rviz2Controller(
      cfg: AppConfig.defaults(),
      run: (exe, args) async => ProcessResult(0, 0, many, ''),
    );
    await c.tailLogs();
    expect(c.logs.length, 300);
    expect(c.logs.first.msg, 'line 50');
    expect(c.logs.last.msg, 'line 349');
    c.onClose();
  });

  testWidgets('onInit: 즉시 1회 + pollIntervalSec 마다 refreshStatus', (tester) async {
    final cap = <List<String>>[];
    final cfg = AppConfig.defaults();
    final c = Rviz2Controller(cfg: cfg, run: _recordingRunner(cap));
    c.onInit();
    await tester.pump();
    int inspects() => cap.where((e) => e.contains('inspect')).length;
    expect(inspects(), 1);
    await tester.pump(Duration(seconds: cfg.pollIntervalSec));
    expect(inspects(), 2);
    await tester.pump(Duration(seconds: cfg.pollIntervalSec));
    expect(inspects(), 3);
    c.onClose(); // Timer 취소 — pending timer 없이 끝나야 한다.
  });
}
