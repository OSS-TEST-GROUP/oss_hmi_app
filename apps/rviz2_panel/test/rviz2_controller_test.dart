// QA(docs/qa): Rviz2Controller — ProcessRunner 주입 seam(TR-3)으로 docker/gRPC
// 성공 경로 + error 경로 유닛 검증. 실 docker/gRPC 데몬 없이 결정론적.
//
// seam: Rviz2Controller({required cfg, ProcessRunner? run}). 미주입 시 Process.run
// (프로덕션 동작 불변). 테스트는 fake 를 주입해 docker inspect/run/stop/logs 및
// grpcurl(exec) 응답을 흉내낸다.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rviz2_panel/config/app_config.dart';
import 'package:rviz2_panel/config/docker_args_format.dart';
import 'package:rviz2_panel/controller/rviz2_controller.dart';
import 'package:rviz2_panel/data/rviz2_data.dart';

/// docker inspect 출력/exit 을 제어하는 fake ProcessRunner.
ProcessRunner fakeRunner({
  String inspectOut = 'running|||0',
  int inspectExit = 0,
  int runExit = 0,
  String logsOut = '[INFO] booting\n[ERROR] plugin load failed\nfailed to open\nplain stdout line',
  String logsErr = '[warn] deprecated flag\nbare stderr line',
  List<List<String>>? capture,
}) {
  return (String exe, List<String> args) async {
    capture?.add([exe, ...args]);
    if (args.contains('inspect')) {
      return ProcessResult(0, inspectExit, inspectOut, '');
    }
    if (args.contains('logs')) {
      return ProcessResult(0, 0, logsOut, logsErr);
    }
    // rm / run(create) / stop / exec(grpcurl) 등.
    if (args.isNotEmpty && args.first == 'run') {
      return ProcessResult(0, runExit, 'container_id_abc', '');
    }
    return ProcessResult(0, 0, '', '');
  };
}

void main() {
  group('refreshStatus (성공 경로 파싱)', () {
    test('running 출력 → running', () async {
      final c = Rviz2Controller(cfg: AppConfig.defaults(), run: fakeRunner());
      await c.refreshStatus();
      expect(c.container.value.state, ContainerState.running);
      c.onClose();
    });

    test('exited|||137 → exited + exitCode 137', () async {
      final c = Rviz2Controller(
          cfg: AppConfig.defaults(),
          run: fakeRunner(inspectOut: 'exited|||137'));
      await c.refreshStatus();
      expect(c.container.value.state, ContainerState.exited);
      expect(c.container.value.exitCode, 137);
      c.onClose();
    });

    test('created → created', () async {
      final c = Rviz2Controller(
          cfg: AppConfig.defaults(), run: fakeRunner(inspectOut: 'created|||0'));
      await c.refreshStatus();
      expect(c.container.value.state, ContainerState.created);
      c.onClose();
    });

    test('inspect exit!=0 → notInstalled', () async {
      final c = Rviz2Controller(
          cfg: AppConfig.defaults(), run: fakeRunner(inspectExit: 1));
      await c.refreshStatus();
      expect(c.container.value.state, ContainerState.notInstalled);
      c.onClose();
    });
  });

  test('start (성공): docker run + showRviz2(grpcurl) + tailLogs 경로', () async {
    final cap = <List<String>>[];
    final c = Rviz2Controller(
        cfg: AppConfig.defaults(), run: fakeRunner(capture: cap));
    await c.start(); // rect=null → _waitForRvizSurface 스킵, showRviz2+tailLogs 실행
    // docker rm/run + grpcurl exec + logs 호출이 기록됐다.
    final joined = cap.map((e) => e.join(' ')).join('\n');
    expect(joined, contains('run'));
    expect(joined, contains('grpcurl'));
    c.onClose();
  });

  test('start: docker run 에 런처 소유 라벨을 붙인다', () async {
    // 런처가 교체될 때 stop-children.sh 가 이 라벨로 rviz2 를 찾아 함께 내린다.
    final cap = <List<String>>[];
    final c = Rviz2Controller(
        cfg: AppConfig.defaults(), run: fakeRunner(capture: cap));
    await c.start();
    final run = cap.firstWhere((call) => call.length > 1 && call[1] == 'run');
    final i = run.indexOf('--label');
    expect(i, greaterThan(0));
    expect(run[i + 1], ownerLabel);
    expect(ownerLabel, 'org.obigo.hmi.owner=hmi_launcher');
    // 라벨은 이미지 이름보다 앞(= docker 옵션)에 있어야 한다
    expect(i, lessThan(run.indexOf(AppConfig.defaults().image)));
  });

  test('start: 저장된 설정과 무관하게 로그 상한을 붙이고, 설정의 --log-opt 가 뒤에 온다', () async {
    final cap = <List<String>>[];
    final cfg = AppConfig.defaults()
        .copyWith(dockerRunArgs: ['--net=host', '--log-opt', 'max-size=10m']);
    final c = Rviz2Controller(cfg: cfg, run: fakeRunner(capture: cap));
    await c.start();
    final run = cap.firstWhere((call) => call.length > 1 && call[1] == 'run');
    final size = run.indexOf('max-size=20m');
    final file = run.indexOf('max-file=5');
    expect(size, greaterThan(0));
    expect(file, greaterThan(0));
    expect(run[size - 1], '--log-opt');
    expect(run[file - 1], '--log-opt');
    // docker 는 같은 옵션이 겹치면 뒤의 값을 쓴다 — 설정으로 바꿀 수 있어야 한다
    expect(size, lessThan(run.indexOf('max-size=10m')));
    expect(file, lessThan(run.indexOf(cfg.image)));
    c.onClose();
  });

  test('기본 설정에 --log-opt max-size=20m 이 있고, 옵션이 없는 옛 저장본도 같은 상한으로 뜬다',
      () async {
    const opt = '--log-opt max-size=20m';
    final defaults = AppConfig.defaults().dockerRunArgs;
    // 설정 화면에 한 줄로 보인다
    expect(dockerArgsToText(defaults).split('\n'), contains(opt));
    // 앱과 함께 나가는 config.json 도 코드 기본값과 같다
    final shipped = AppConfig.fromJson(
        jsonDecode(File('config/config.json').readAsStringSync())
            as Map<String, dynamic>);
    expect(shipped.dockerRunArgs, defaults);

    final cap = <List<String>>[];
    final c = Rviz2Controller(
        cfg: AppConfig.defaults().copyWith(dockerRunArgs: ['--net=host']),
        run: fakeRunner(capture: cap));
    await c.start();
    final run = cap.firstWhere((call) => call.length > 1 && call[1] == 'run');
    expect(run.join(' '), contains(opt));
    c.onClose();
  });

  test('start (실패): run exit!=0 → error 처리 + refreshStatus', () async {
    // run 실패 → 컨테이너 미기동 → 이후 refreshStatus 의 inspect 도 실패 상태.
    final c = Rviz2Controller(
        cfg: AppConfig.defaults(), run: fakeRunner(runExit: 1, inspectExit: 1));
    await c.start();
    expect(c.container.value.state, isNot(ContainerState.running));
    c.onClose();
  });

  test('hideRviz2: rviz2 를 내린 뒤 런처를 다시 활성화하고 홈바를 숨긴다', () async {
    // 이미 내려간 rviz2 에 DeactivateApp 만 보내면 rviz2 가 도로 올라온다(63 실측) —
    // 마지막에 런처 ActivateApp 이 있어야 어느 상태에서든 런처로 끝난다.
    final cap = <List<String>>[];
    final cfg = AppConfig.defaults();
    final c = Rviz2Controller(cfg: cfg, run: fakeRunner(capture: cap));
    await c.hideRviz2();
    final grpc = cap
        .where((call) => call.contains('grpcurl'))
        .map((call) => '${call.last.split('/').last} ${call[call.indexOf('-d') + 1]}')
        .toList();
    expect(grpc, [
      'SetAppNormal {"app_id":"${cfg.rvizAppId}"}',
      'DeactivateApp {"app_id":"${cfg.rvizAppId}"}',
      'ActivateApp {"app_id":"${cfg.homeAppId}","output_name":"${cfg.aglOutput}"}',
      'DeactivateApp {"app_id":"homebar"}',
    ]);
    c.onClose();
  });

  test('stop (성공): docker stop 호출', () async {
    final cap = <List<String>>[];
    final c = Rviz2Controller(
        cfg: AppConfig.defaults(), run: fakeRunner(capture: cap));
    await c.stop();
    expect(cap.any((e) => e.contains('stop')), isTrue);
    c.onClose();
  });

  test('tailLogs: 초기 tail 파싱 → 레벨 분류(_levelFor 전 분기)', () async {
    final c = Rviz2Controller(
      cfg: AppConfig.defaults(),
      run: fakeRunner(
        // 40(에러): [error]/[fatal]/error:/failed/❌, 30(경고): [warn]/⚠️/태그없는stderr,
        // 20(정보): [info]/[debug]/[homebar]/▶/태그없는stdout. 빈 줄은 스킵.
        logsOut: '[INFO] boot\n[DEBUG] trace\n[homebar] ready\n▶ step\n'
            'plain stdout\n[ERROR] boom\n[FATAL] dead\nerror: bad\nfailed x\n❌ nope\n\n',
        logsErr: '[warn] dep\n⚠️ careful\nbare stderr\n',
      ),
    );
    await c.tailLogs();
    expect(c.logs, isNotEmpty);
    final levels = c.logs.map((l) => l.level).toSet();
    expect(levels.contains(40), isTrue); // 에러
    expect(levels.contains(30), isTrue); // 경고
    expect(levels.contains(20), isTrue); // 정보
    // 빈 줄은 추가되지 않는다(_appendLine 의 isEmpty 스킵).
    expect(c.logs.every((l) => l.msg.isNotEmpty), isTrue);
    c.onClose();
  });

  // 실제 rviz2 컨테이너·docker 는 단위테스트 대상이 아니다 — 어느 경우든 fake runner 로 흉내낸다.
  group('error 경로 (컨테이너 없음 / docker 없음)', () {
    test('docker inspect 실패(컨테이너 없음) → notInstalled', () async {
      final c = Rviz2Controller(
        cfg: AppConfig.defaults(),
        run: fakeRunner(inspectExit: 1, inspectOut: ''),
      );
      await c.refreshStatus();
      expect(c.container.value.state, ContainerState.notInstalled);
      c.onClose();
    });

    test('docker 실행 파일 없음(ProcessException) → notInstalled + 오류 표시', () async {
      final c = Rviz2Controller(
        cfg: AppConfig.defaults(),
        run: (exe, args) async => throw ProcessException(exe, args, 'No such file or directory', 2),
      );
      await c.refreshStatus();
      expect(c.container.value.state, ContainerState.notInstalled);
      expect(c.lastError.value, contains('Failed to run docker'));
      c.onClose();
    });

    test('applyConfig 는 cfg 교체', () {
      final c = Rviz2Controller(cfg: AppConfig.defaults(), run: fakeRunner());
      final next = AppConfig.defaults();
      c.applyConfig(next);
      expect(c.cfg, next);
      c.onClose();
    });
  });
}
