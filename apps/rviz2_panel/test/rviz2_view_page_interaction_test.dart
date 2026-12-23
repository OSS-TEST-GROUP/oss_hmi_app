// QA(docs/qa): Rviz2ViewPage — 기존 위젯 테스트가 닿지 않던 인터랙션 보강.
//
//   - 패널 설정 저장/되돌리기의 **완료 후** 메시지(성공·실패) + 폼 재채움
//   - 좌우 폭 조절 핸들(드래그·더블탭), 좁은 화면(세로 배치)
//   - RMW ▾ 메뉴 선택, 로그 비우기, created/exited(exit=n) 배지
//   - embedded 모드의 'View rviz2'·Start 가 **패널 사각형**을 넘기는지
//
// 저장소는 파일 I/O 없는 대역으로 주입한다(fake-async 에서 실제 I/O 완료를 기다릴 수
// 없다 — 기존 테스트의 _RecordingStore 와 같은 이유). 컨트롤러는 start/showRviz2 를
// 기록만 하는 대역으로 막아 네이티브 gRPC 를 타지 않는다.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'package:rviz2_panel/config/app_config.dart';
import 'package:rviz2_panel/config/user_config_store.dart';
import 'package:rviz2_panel/controller/rviz2_controller.dart';
import 'package:rviz2_panel/data/rviz2_data.dart';
import 'package:rviz2_panel/view/rviz2_view_page.dart';

ProcessRunner _fake({String inspectOut = 'running|||0'}) {
  return (String exe, List<String> args) async {
    if (args.contains('inspect')) return ProcessResult(0, 0, inspectOut, '');
    return ProcessResult(0, 0, '', '');
  };
}

/// save/reset 결과를 고정하고 호출을 기록하는 저장소 대역(파일 I/O 없음).
class _FakeStore extends UserConfigStore {
  _FakeStore({this.saveErr, this.resetErr})
      : super(path: '/fake/config.json', defaultPath: '/fake/config_def.json');
  final String? saveErr;
  final String? resetErr;
  AppConfig? saved;
  int resets = 0;

  @override
  Future<String?> save(AppConfig cfg) async {
    saved = cfg;
    return saveErr;
  }

  @override
  Future<String?> reset() async {
    resets++;
    return resetErr;
  }
}

/// start/showRviz2 를 기록만 하는 컨트롤러 대역.
class _RecordingController extends Rviz2Controller {
  _RecordingController({required super.cfg, super.run});
  Rect? startRect;
  Map<String, String>? startEnv;
  bool viewed = false;
  Rect? viewRect;

  @override
  Future<void> start({Map<String, String> extraEnv = const {}, Rect? rect}) async {
    startEnv = extraEnv;
    startRect = rect;
  }

  @override
  Future<void> showRviz2({Rect? rect}) async {
    viewed = true;
    viewRect = rect;
  }

  @override
  Future<void> hideRviz2() async {}
}

void _suppressOverflow() {
  final original = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exceptionAsString().contains('overflowed')) return;
    original?.call(details);
  };
  addTearDown(() => FlutterError.onError = original);
}

Future<_RecordingController> _pump(
  WidgetTester tester, {
  AppConfig? cfg,
  String inspectOut = 'running|||0',
  UserConfigStore? store,
  bool embedded = false,
  Size size = const Size(1400, 1000),
}) async {
  _suppressOverflow();
  Get.reset();
  final c = cfg ?? AppConfig.defaults();
  final ctrl = _RecordingController(cfg: c, run: _fake(inspectOut: inspectOut));
  Get.put<Rviz2Controller>(ctrl);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    home: Rviz2ViewPage(cfg: c, embedded: embedded, userConfigStore: store),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return ctrl;
}

Future<void> _cleanup(WidgetTester tester, Rviz2Controller ctrl) async {
  ctrl.onClose();
  await tester.pumpWidget(const SizedBox());
  Get.delete<Rviz2Controller>(force: true);
  Get.reset();
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  final btn = find.byKey(Key(key));
  await tester.ensureVisible(btn);
  await tester.pump();
  await tester.tap(btn, warnIfMissed: false);
  await tester.pump();
}

TextField _field(WidgetTester tester, String label) =>
    tester.widget<TextField>(find.widgetWithText(TextField, label));

void main() {
  group('패널 설정 저장', () {
    testWidgets('성공 → 폼 값이 저장되고 컨트롤러에 즉시 반영, 저장됨 메시지', (tester) async {
      final store = _FakeStore();
      final ctrl = await _pump(tester, store: store);

      await tester.enterText(find.widgetWithText(TextField, 'containerName'), 'rviz2_x');
      await tester.enterText(find.widgetWithText(TextField, 'pollIntervalSec'), 'abc');
      await _tapKey(tester, 'panel_settings_save');

      expect(store.saved, isNotNull);
      expect(store.saved!.containerName, 'rviz2_x');
      // 숫자가 아니면 기존 주기를 유지한다.
      expect(store.saved!.pollIntervalSec, AppConfig.defaults().pollIntervalSec);
      expect(store.saved!.domainIdFromUser, isTrue);
      expect(ctrl.cfg.containerName, 'rviz2_x');
      expect(find.textContaining('저장됨 → /fake/config.json'), findsOneWidget);
      await _cleanup(tester, ctrl);
    });

    testWidgets('실패 → 컨트롤러는 그대로, 저장 실패 메시지', (tester) async {
      final store = _FakeStore(saveErr: 'disk full');
      final ctrl = await _pump(tester, store: store);
      final before = ctrl.cfg;

      await _tapKey(tester, 'panel_settings_save');

      expect(find.textContaining('저장 실패: disk full'), findsOneWidget);
      expect(ctrl.cfg, same(before));
      await _cleanup(tester, ctrl);
    });
  });

  group('패널 설정 되돌리기 (loadConfig 는 실제 파일 I/O → runAsync 로 완료 대기)', () {
    Future<void> settle(WidgetTester tester, bool Function() isDone) async {
      for (var i = 0; i < 50 && !isDone(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
    }

    testWidgets('성공 → 폼을 기기 기본값으로 다시 채우고 안내 메시지', (tester) async {
      final store = _FakeStore();
      final ctrl = await _pump(tester, store: store);

      await tester.enterText(find.widgetWithText(TextField, 'image'), 'edited:image');
      await tester.enterText(find.widgetWithText(TextField, 'ROS_DOMAIN_ID'), '');
      await tester.enterText(
          find.widgetWithText(TextField, 'RViz config (in-container path)'), '');
      await _tapKey(tester, 'panel_settings_reset');
      await settle(tester,
          () => find.textContaining('기기 기본값으로 되돌림').evaluate().isNotEmpty);

      expect(store.resets, 1);
      expect(find.textContaining('기기 기본값으로 되돌림'), findsOneWidget);
      expect(_field(tester, 'image').controller!.text, isNot('edited:image'));
      // 저장본에 rviz 경로/RMW 가 비어 있으면 Autoware 프리셋으로 채운다.
      expect(_field(tester, 'RViz config (in-container path)').controller!.text,
          isNotEmpty);
      expect(_field(tester, 'RMW_IMPLEMENTATION').controller!.text, isNotEmpty);
      await _cleanup(tester, ctrl);
    });

    testWidgets('실패 → 되돌리기 실패 메시지, 폼은 그대로', (tester) async {
      final store = _FakeStore(resetErr: 'permission denied');
      final ctrl = await _pump(tester, store: store);

      await tester.enterText(find.widgetWithText(TextField, 'image'), 'keep:me');
      await _tapKey(tester, 'panel_settings_reset');
      await settle(tester,
          () => find.textContaining('되돌리기 실패').evaluate().isNotEmpty);

      expect(find.textContaining('되돌리기 실패: permission denied'), findsOneWidget);
      expect(_field(tester, 'image').controller!.text, 'keep:me');
      await _cleanup(tester, ctrl);
    });
  });

  testWidgets('저장된 rviz 경로/RMW 가 있으면 Run Options 프리필에 쓴다', (tester) async {
    final cfg = AppConfig.defaults().copyWith(
      rvizConfigPath: '/my/layout.rviz',
      rmwImplementation: 'rmw_cyclonedds_cpp',
    );
    final ctrl = await _pump(tester, cfg: cfg, inspectOut: 'exited|||0');
    expect(_field(tester, 'RViz config (in-container path)').controller!.text,
        '/my/layout.rviz');
    expect(_field(tester, 'RMW_IMPLEMENTATION').controller!.text,
        'rmw_cyclonedds_cpp');
    await _cleanup(tester, ctrl);
  });

  testWidgets('RMW ▾ 메뉴에서 고르면 필드가 그 값으로 바뀐다', (tester) async {
    final ctrl = await _pump(tester);
    final menu = find.byTooltip('설치된 RMW 선택');
    await tester.ensureVisible(menu);
    await tester.pump();
    await tester.tap(menu, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('rmw_cyclonedds_cpp — Cyclone DDS').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_field(tester, 'RMW_IMPLEMENTATION').controller!.text,
        'rmw_cyclonedds_cpp');
    await _cleanup(tester, ctrl);
  });

  testWidgets('좌우 폭 핸들: 드래그로 좌측 폭이 바뀌고 더블탭으로 3:1 복귀', (tester) async {
    final ctrl = await _pump(tester);
    final handle = find.byTooltip('드래그로 좌우 폭 조절 (더블탭 = 기본 3:1)');
    expect(handle, findsOneWidget);
    double leftWidth() => tester
        .getSize(find.ancestor(
            of: find.text('RViz2 Control'), matching: find.byType(SizedBox)).last)
        .width;

    final initial = leftWidth();
    await tester.drag(handle, const Offset(-200, 0));
    await tester.pump();
    final dragged = leftWidth();
    expect(dragged, lessThan(initial));

    // 최소 비율(0.35)에서 멈춘다.
    await tester.drag(handle, const Offset(-2000, 0));
    await tester.pump();
    final clamped = leftWidth();
    expect(clamped, greaterThan(0));
    expect(clamped, lessThanOrEqualTo(dragged));

    await tester.tap(handle, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(handle, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 400));
    expect(leftWidth(), closeTo(initial, 0.5));
    await _cleanup(tester, ctrl);
  });

  testWidgets('좁은 화면(<900)에서는 세로 배치(ListView)로 렌더', (tester) async {
    final ctrl = await _pump(tester, size: const Size(800, 1000));
    expect(find.byTooltip('드래그로 좌우 폭 조절 (더블탭 = 기본 3:1)'), findsNothing);
    expect(find.text('RViz2 Control'), findsOneWidget);
    await _cleanup(tester, ctrl);
  });

  testWidgets('로그 비우기 버튼 → 빈 안내 문구', (tester) async {
    final ctrl = await _pump(tester);
    ctrl.logs.add(LogLine(level: 20, name: 'rviz2', msg: 'hello', ts: DateTime(2026)));
    await tester.pump();
    expect(find.text('hello'), findsOneWidget);
    // 테스트 뷰포트에서 오버플로우로 히트테스트가 빗나갈 수 있어 onPressed 를 직접 부른다.
    tester
        .widget<IconButton>(find.ancestor(
            of: find.byIcon(Icons.clear_all), matching: find.byType(IconButton)))
        .onPressed!();
    await tester.pump();
    expect(ctrl.logs, isEmpty);
    expect(find.textContaining('No log lines yet.'), findsOneWidget);
    await _cleanup(tester, ctrl);
  });

  testWidgets('created 배지 + Stopped 힌트', (tester) async {
    final ctrl = await _pump(tester, inspectOut: 'created|||0');
    expect(find.text('CREATED'), findsOneWidget);
    expect(find.textContaining('Stopped — tap "Start"'), findsOneWidget);
    await _cleanup(tester, ctrl);
  });

  testWidgets('exited 비정상 종료 코드는 exit=n 으로 표시', (tester) async {
    final ctrl = await _pump(tester, inspectOut: 'exited|||137');
    expect(find.text('exit=137'), findsOneWidget);
    await _cleanup(tester, ctrl);
  });

  group('embedded 모드 — 패널 사각형', () {
    testWidgets("'View rviz2' 는 패널 사각형(물리 픽셀)을 showRviz2 에 넘긴다",
        (tester) async {
      final ctrl = await _pump(tester, embedded: true);
      await tester.tap(find.text('View rviz2'), warnIfMissed: false);
      await tester.pump();
      expect(ctrl.viewed, isTrue);
      expect(ctrl.viewRect, isNotNull);
      expect(ctrl.viewRect!.width, greaterThan(0));
      expect(ctrl.viewRect!.height, greaterThan(0));
      await _cleanup(tester, ctrl);
    });

    testWidgets('단독 실행(embedded=false)이면 사각형 없이 전체 화면', (tester) async {
      final ctrl = await _pump(tester);
      await tester.tap(find.text('View rviz2'), warnIfMissed: false);
      await tester.pump();
      expect(ctrl.viewed, isTrue);
      expect(ctrl.viewRect, isNull);
      await _cleanup(tester, ctrl);
    });

    testWidgets('Start: 빈 Run Options 는 -e 로 넘기지 않고, 패널 사각형으로 기동',
        (tester) async {
      final store = _FakeStore(saveErr: 'ro fs');
      final ctrl = await _pump(tester,
          embedded: true, inspectOut: 'exited|||0', store: store);
      for (final label in [
        'ROS_DOMAIN_ID',
        'RMW_IMPLEMENTATION',
        'RViz config (in-container path)',
      ]) {
        await tester.enterText(find.widgetWithText(TextField, label), '  ');
      }
      // 히트테스트 대신 버튼 콜백을 직접 부른다(오버플로우 뷰포트 — 위 로그 비우기와 동일).
      tester
          .widget<ButtonStyleButton>(find.ancestor(
              of: find.text('Start'),
              matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)))
          .onPressed!();
      await tester.pump();

      expect(ctrl.startEnv, isEmpty);
      expect(ctrl.startRect, isNotNull);
      // 저장 실패는 기동을 막지 않고 사유만 남긴다.
      expect(find.textContaining('Run Options 저장 실패(기동은 계속): ro fs'),
          findsOneWidget);
      await _cleanup(tester, ctrl);
    });
  });
}
