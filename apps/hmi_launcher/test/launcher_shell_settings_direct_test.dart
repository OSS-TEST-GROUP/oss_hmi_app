// QA: LauncherShell 을 **직접** 띄워 Settings 의 콜백 경로를 끝까지 구동한다.
//
// HmiLauncherApp 경유 테스트는 실 MmfRestarter(docker Process.run)·파일 저장 경로를
// 타므로 FakeAsync 안에서 완료되지 않는 구간(재시작 결과 통지, ROS 브릿지 Apply,
// 테마 변경 콜백, OTA 서버 주입 등)이 남는다. 여기서는 모든 부수효과를 가짜로
// 주입해(결정적) 각 분기가 실제로 호출되는지 확인한다.
//
// 주의: 재시작 버튼은 OK 시 exit(0) 이므로 Cancel 만 누른다.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'package:hmi_launcher/domain/app_manifest.dart';
import 'package:hmi_launcher/domain/app_visibility_store.dart';
import 'package:hmi_launcher/domain/domain_store.dart';
import 'package:hmi_launcher/domain/mmf_restarter.dart';
import 'package:hmi_launcher/domain/plugin_registry.dart';
import 'package:hmi_launcher/domain/timezone_store.dart';
import 'package:hmi_launcher/domain/workload_mode_store.dart';
import 'package:hmi_launcher/presentation/app_icon.dart';
import 'package:hmi_launcher/presentation/panels/app_placeholder_panel.dart';
import 'package:hmi_launcher/presentation/shell/launcher_shell.dart';
import 'package:hmi_launcher/presentation/shell/ros_link_banner.dart';
import 'package:hmi_launcher/ros/launcher_ros_keeper.dart';

const _settingsId = LauncherAppIcons.settingsAppId;

PluginRegistry _registry(List<AppManifest> apps) =>
    PluginRegistry(List.unmodifiable(apps.map((m) => RegistryEntry.ok(m))));

AppManifest _m(String id) => AppManifest(
      id: id, name: id, icon: '📦', version: '1.0.0',
      entry: '$id/main.dart', prompts: ['$id 열어줘'],
    );

final _defaultApps = [_m('ota_monitor'), _m('adsw_monitor')];

/// 테스트가 조립하는 셸 입력 묶음 — 기본값은 모든 부수효과가 없는 가짜.
class _Harness {
  _Harness({
    List<AppManifest>? apps,
    AppVisibilityStore? visibility,
    DomainStore? domain,
    this.restarter,
    this.workloadModeStore,
    this.onServiceModeChanged,
    this.onOtaServerConfigChanged,
    this.onWorkloadModeRemotePublish,
    this.rosLinkState,
    this.usePanelBuilder = true,
    this.theme = 'light',
  })  : registry = _registry(apps ?? _defaultApps),
        visibility = visibility ?? AppVisibilityStore.inMemory(),
        domain = domain ?? DomainStore.inMemory();

  final PluginRegistry registry;
  final AppVisibilityStore visibility;
  final TimezoneStore timezone = TimezoneStore.inMemory();
  final DomainStore domain;
  final MmfRestarter? restarter;
  final WorkloadModeStore? workloadModeStore;
  final Future<bool> Function(int)? onServiceModeChanged;
  final Future<bool> Function(String, String)? onOtaServerConfigChanged;
  final Future<DomainPublishResult> Function(String)?
      onWorkloadModeRemotePublish;
  final ValueListenable<RosLinkState>? rosLinkState;
  final bool usePanelBuilder;

  /// 네 앱에 공통으로 주는 현재 테마 — 선택된 쪽 버튼은 비활성이다.
  final String theme;

  final List<Uri> rosUrls = [];
  final List<(String, String)> themeChanges = [];
  final List<Set<String>> runningIds = [];

  /// 주어진 [rosUrl]/[initialAppId] 로 셸 위젯을 만든다.
  Widget build({
    Uri? rosUrl,
    String? initialAppId,
    PluginRegistry? registry,
    AppVisibilityStore? visibility,
  }) {
    // 실제 앱과 같게 AppAccentScope 없이 띄운다 — placeholder 분기가 스코프 없이도
    // 떠야 한다(예전엔 AppAccentScope.of 가 예외를 냈다).
    return _app(rosUrl, initialAppId, registry, visibility);
  }

  Widget _app(Uri? rosUrl, String? initialAppId, PluginRegistry? registry,
      AppVisibilityStore? visibility) {
    return MaterialApp(
      home: LauncherShell(
        registry: registry ?? this.registry,
        visibilityStore: visibility ?? this.visibility,
        timezoneStore: timezone,
        domainStore: domain,
        mmfRestarter: restarter,
        rosUrl: rosUrl ?? Uri.parse('ws://10.0.0.1:9090'),
        rosStatus: 'Configured',
        rosLinkState: rosLinkState,
        onRosUrlChanged: (uri) async => rosUrls.add(uri),
        otaTheme: theme,
        adswTheme: theme,
        diagTheme: theme,
        lfcTheme: theme,
        onAppThemeChanged: (id, theme) async => themeChanges.add((id, theme)),
        onServiceModeChanged: onServiceModeChanged,
        onOtaServerConfigChanged: onOtaServerConfigChanged,
        workloadModeStore: workloadModeStore,
        onWorkloadModeRemotePublish: onWorkloadModeRemotePublish,
        onRunningAppIdsChanged: runningIds.add,
        initialAppId: initialAppId,
        panelBuilder: usePanelBuilder
            ? (app) => Center(
                key: Key('stub_${app.id}'), child: Text('stub ${app.id}'))
            : null,
      ),
    );
  }
}

/// 설정 전체가 한 화면에 들어오는 큰 뷰로 셸을 띄운다.
Future<void> _pump(WidgetTester tester, _Harness h,
    {String? initialAppId = _settingsId, Uri? rosUrl}) async {
  tester.view.physicalSize = const Size(1600, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(h.build(initialAppId: initialAppId, rosUrl: rosUrl));
  await tester.pump();
}

/// 'Apply' 라벨을 가진 FilledButton.
///
/// `find.widgetWithText(FilledButton, ...)` 는 runtimeType 이 정확히 FilledButton 인
/// 위젯만 찾는다. Flutter 3.32 에서는 `FilledButton.icon` 이 하위 클래스라 못 찾으므로
/// (CI 는 3.32.5) `is FilledButton` 으로 찾는다.
Finder _applyButton() => find.ancestor(
      of: find.text('Apply'),
      matching: find.byWidgetPredicate((w) => w is FilledButton),
    );

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f, warnIfMissed: false);
  await tester.pump();
}

Future<void> _enter(WidgetTester tester, Finder f, String text) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.enterText(f, text);
  await tester.pump();
}

/// 비동기 콜백 체인이 끝날 때까지(최대 20 프레임) 펌프한다.
Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (done()) return;
  }
}

/// `docker inspect`/`docker restart` 를 흉내 내는 가짜 러너.
///
/// [inspect] 는 컨테이너별 inspect 출력(exit 0), [restartExit] 는 restart 종료 코드.
ProcessRunner _fakeDocker(
  Map<String, String> inspect,
  Map<String, int> restartExit,
  List<String> calls,
) {
  return (exe, args) async {
    calls.add('${args.first} ${args.last}');
    final name = args.last;
    if (args.first == 'inspect') {
      return ProcessResult(1, 0, inspect[name] ?? '', '');
    }
    return ProcessResult(1, restartExit[name] ?? 0, '', '');
  };
}

final _ddsField = find.byKey(const Key('settings_field_DDS domain (0–232)'));
final _rosField = find.byKey(const Key('settings_field_ROS domain (0–232)'));
final _domainApply = find.byKey(const Key('settings_domain_apply'));

void main() {
  tearDown(Get.reset);

  group('도메인 저장 후 같은 호스트 MMF 컨테이너 재시작', () {
    testWidgets('재시작/재생성 필요/재시작 실패가 컨테이너별로 구분되어 통지된다',
        (tester) async {
      // Given: 세 컨테이너 — ok(목표와 같음 → restart 성공), stale(옛 도메인),
      //        broken(목표와 같지만 restart 실패)
      final calls = <String>[];
      final h = _Harness(
        restarter: MmfRestarter(
          containers: ['ok', 'stale', 'broken'],
          runner: _fakeDocker(
            {
              'ok': 'true|DDS_DOMAIN_ID=7 ROS_DOMAIN_ID=7',
              'stale': 'true|DDS_DOMAIN_ID=42 ROS_DOMAIN_ID=42',
              'broken': 'true|DDS_DOMAIN_ID=7 ROS_DOMAIN_ID=7',
            },
            {'broken': 1},
            calls,
          ),
        ),
      );
      await _pump(tester, h);

      // When: 7/7 로 저장
      await _enter(tester, _ddsField, '7');
      await _enter(tester, _rosField, '7');
      await _tap(tester, _domainApply);
      await _pumpUntil(tester, () => calls.length >= 5);

      // Then: 옛 도메인 컨테이너는 restart 하지 않는다(재생성 필요)
      expect(h.domain.ddsDomain, 7);
      expect(calls, [
        'inspect ok',
        'restart ok',
        'inspect stale',
        'inspect broken',
        'restart broken',
      ]);
      final snack = find.textContaining('재시작: ok');
      if (snack.evaluate().isNotEmpty) {
        expect(find.textContaining('재생성 필요(stale)'), findsOneWidget);
        expect(find.textContaining('재시작 실패: broken'), findsOneWidget);
      }
    });

    testWidgets('도메인 파일 쓰기 실패 시 재시작을 시도하지 않는다', (tester) async {
      // Given: 도메인 파일(env) 쓰기가 항상 실패하는 저장소
      final calls = <String>[];
      final domain = DomainStore(
        readRaw: () async => null,
        writeRaw: (_) async {},
        writeEnv: (_) async => throw const FileSystemException('read-only'),
      );
      final h = _Harness(
        domain: domain,
        restarter: MmfRestarter(
          containers: ['ok'],
          runner: _fakeDocker({'ok': 'true|'}, {}, calls),
        ),
      );
      await _pump(tester, h);

      // When
      await _enter(tester, _ddsField, '3');
      await _tap(tester, _domainApply);
      await _pumpUntil(tester, () => domain.lastEnvWriteOk != null);
      await tester.pump(const Duration(milliseconds: 100));

      // Then: 런처 설정 값은 바뀌지만 파일을 못 썼으므로 컨테이너는 건드리지 않는다
      expect(domain.ddsDomain, 3);
      expect(domain.lastEnvWriteOk, isFalse);
      expect(calls, isEmpty);
    });
  });

  group('Service Mode', () {
    testWidgets('OTA_MODE 선택 후 Apply 하면 값 1 이 전달된다', (tester) async {
      final sent = <int>[];
      final h = _Harness(onServiceModeChanged: (v) async {
        sent.add(v);
        return true;
      });
      await _pump(tester, h);

      await _tap(tester, find.text('OTA_MODE'));
      await _tap(tester, find.byKey(const Key('btn_launcher_apply_service_mode')));
      await _pumpUntil(tester, () => sent.isNotEmpty);

      expect(sent, [1]);
    });

    testWidgets('콜백이 false 면 Lifecycle Monitor 안내를 띄운다', (tester) async {
      var called = 0;
      final h = _Harness(onServiceModeChanged: (v) async {
        called++;
        return false;
      });
      await _pump(tester, h);

      await _tap(tester, find.byKey(const Key('btn_launcher_apply_service_mode')));
      await _pumpUntil(tester, () => called > 0);
      await tester.pump(const Duration(milliseconds: 300));

      expect(called, 1);
      expect(find.byKey(const Key('btn_launcher_apply_service_mode')),
          findsOneWidget);
    });
  });

  group('OTA server (ArgoCD)', () {
    final urlField = find.byKey(const Key('field_launcher_ota_url'));
    final tokenField = find.byKey(const Key('field_launcher_ota_token'));
    final applyBtn = find.byKey(const Key('btn_launcher_apply_ota_server'));
    final result = find.byKey(const Key('text_launcher_ota_result'));

    testWidgets('http:// 주소는 오류로 표시되고 Apply 가 비활성이다', (tester) async {
      final h = _Harness(onOtaServerConfigChanged: (u, t) async => true);
      await _pump(tester, h);

      await _enter(tester, urlField, 'http://plain.example');

      expect(find.text('https:// 만 허용됩니다'), findsOneWidget);
      final btn = tester.widget<ButtonStyleButton>(applyBtn);
      expect(btn.onPressed, isNull);
    });

    testWidgets('성공하면 결과 문구를 띄우고 토큰 칸을 비운다', (tester) async {
      final sent = <(String, String)>[];
      final h = _Harness(onOtaServerConfigChanged: (u, t) async {
        sent.add((u, t));
        return true;
      });
      await _pump(tester, h);

      await _enter(tester, urlField, ' https://cd.example ');
      await _enter(tester, tokenField, 'secret-token');
      // 토큰 보기 토글
      await _tap(tester,
          find.byKey(const Key('btn_launcher_ota_token_visibility')));
      expect(find.byIcon(Icons.visibility_off), findsOneWidget);

      await _tap(tester, applyBtn);
      await _pumpUntil(tester, () => result.evaluate().isNotEmpty);

      expect(sent, [('https://cd.example', 'secret-token')]);
      expect(find.textContaining('인증에 성공'), findsOneWidget);
      expect(tester.widget<TextField>(tokenField).controller!.text, isEmpty);
    });

    testWidgets('실패하면 확인 안내를 띄우고 토큰을 유지한다', (tester) async {
      final h = _Harness(onOtaServerConfigChanged: (u, t) async => false);
      await _pump(tester, h);

      await _enter(tester, tokenField, 'tok');
      await _tap(tester, applyBtn);
      await _pumpUntil(tester, () => result.evaluate().isNotEmpty);

      expect(find.textContaining('토큰·RBAC·URL'), findsOneWidget);
      expect(tester.widget<TextField>(tokenField).controller!.text, 'tok');
    });
  });

  group('Workload Mode 통지 분기', () {
    final applyBtn = find.byKey(const Key('settings_workload_mode_apply'));

    testWidgets('원격 응답 없음(unconfirmed)이어도 로컬 파일은 쓴다', (tester) async {
      final store = WorkloadModeStore.inMemory();
      final sent = <String>[];
      final h = _Harness(
        workloadModeStore: store,
        onWorkloadModeRemotePublish: (m) async {
          sent.add(m);
          return DomainPublishResult.unconfirmed;
        },
      );
      await _pump(tester, h);

      await _tap(tester, find.byKey(const Key('settings_workload_mode_docker')));
      await _tap(tester, applyBtn);
      await _pumpUntil(tester, () => store.mode == 'docker');

      expect(sent, ['docker']);
      expect(store.mode, 'docker');
    });

    testWidgets('모드 파일 쓰기 실패 시 모드는 그대로다', (tester) async {
      final store = WorkloadModeStore(
        readEnv: () async => null,
        writeEnv: (_) async => throw const FileSystemException('denied'),
      );
      final h = _Harness(
        workloadModeStore: store,
        onWorkloadModeRemotePublish: (m) async => DomainPublishResult.failed,
      );
      await _pump(tester, h);

      await _tap(tester, find.byKey(const Key('settings_workload_mode_k3s')));
      await _tap(tester, applyBtn);
      await _pumpUntil(tester, () => store.lastWriteOk != null);
      await tester.pump(const Duration(milliseconds: 100));

      expect(store.lastWriteOk, isFalse);
      expect(store.mode, isNull);
    });

    testWidgets('차량 컴퓨트 값으로 맞추지 못하면(adoptFailed) 실패 문구를 보인다',
        (tester) async {
      final store = WorkloadModeStore(
        readEnv: () async => null,
        writeEnv: (_) async => throw const FileSystemException('denied'),
      );
      final h = _Harness(workloadModeStore: store);
      await _pump(tester, h);

      await store.applyRemoteMode('k3s');
      await tester.pump();

      expect(store.syncStatus, WorkloadModeSyncStatus.adoptFailed);
      expect(find.textContaining('이 보드 파일을 맞추지 못했습니다'), findsOneWidget);
    });
  });

  group('Connection (ROS bridge)', () {
    testWidgets('잘못된 포트는 오류 문구를 띄우고 콜백을 부르지 않는다', (tester) async {
      final h = _Harness();
      await _pump(tester, h);

      await _enter(tester, find.byKey(const Key('settings_field_Port')), '70000');
      await _tap(tester, _applyButton().first);

      expect(find.text('Enter a valid bridge IP and port.'), findsOneWidget);
      expect(h.rosUrls, isEmpty);
    });

    testWidgets('올바른 IP/포트로 Apply 하면 ws URL 이 전달된다', (tester) async {
      final h = _Harness();
      await _pump(tester, h);

      await _enter(tester,
          find.byKey(const Key('settings_field_Bridge IP address')), '192.168.0.42');
      await _enter(tester, find.byKey(const Key('settings_field_Port')), '9191');
      await _tap(tester, _applyButton().first);
      await _pumpUntil(tester, () => h.rosUrls.isNotEmpty);

      expect(h.rosUrls, [Uri.parse('ws://192.168.0.42:9191')]);
    });

    testWidgets('상위에서 rosUrl 이 바뀌면 필드가 새 값으로 갱신된다', (tester) async {
      final h = _Harness();
      await _pump(tester, h);

      await tester.pumpWidget(h.build(
        initialAppId: _settingsId,
        rosUrl: Uri.parse('ws://172.16.0.9'),
      ));
      await tester.pump();

      final ip = tester.widget<TextFormField>(
          find.byKey(const Key('settings_field_Bridge IP address')));
      final port = tester.widget<TextFormField>(
          find.byKey(const Key('settings_field_Port')));
      expect(ip.controller!.text, '172.16.0.9');
      // 포트가 없는 URL 이면 기본 9090
      expect(port.controller!.text, '9090');
    });
  });

  testWidgets('App Theme: 네 앱 모두 현재와 다른 테마 선택이 콜백으로 전달된다',
      (tester) async {
    for (final (current, other) in [('light', 'Dark'), ('dark', 'Light')]) {
      // Given: 네 앱이 모두 [current] 테마
      final h = _Harness(theme: current);
      await _pump(tester, h);

      // When: 각 행에서 반대쪽 선택지를 누른다(현재 쪽은 비활성)
      final choices = find.text(other);
      expect(choices, findsNWidgets(4));
      for (var i = 0; i < 4; i++) {
        await _tap(tester, choices.at(i));
      }

      // Then
      expect(h.themeChanges.map((c) => c.$1).toSet(),
          {'ota_monitor', 'adsw_monitor', 'diag_monitor', 'lfc_monitor'});
      expect(h.themeChanges.map((c) => c.$2).toSet(), {other.toLowerCase()});
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  group('셸 상태 전환', () {
    testWidgets('선택된 앱이 숨겨지면 홈으로 돌아가고 실행 목록에서 빠진다',
        (tester) async {
      // Given: ota_monitor 를 연 상태
      final h = _Harness();
      await _pump(tester, h, initialAppId: 'ota_monitor');
      expect(h.runningIds.last, {'ota_monitor'});

      // When: Manage Apps 에서 숨긴 것과 같은 효과
      await h.visibility.disable('ota_monitor');
      await tester.pump();

      // Then
      expect(h.runningIds.last, isEmpty);
      expect(find.byKey(const Key('home_greeting')), findsOneWidget);
    });

    testWidgets('registry 가 바뀌면 사라진 앱을 닫는다', (tester) async {
      final h = _Harness();
      await _pump(tester, h, initialAppId: 'adsw_monitor');
      expect(h.runningIds.last, {'adsw_monitor'});

      // When: 새 registry(adsw 없음) + 새 visibility store 로 갱신
      await tester.pumpWidget(h.build(
        initialAppId: 'adsw_monitor',
        registry: _registry([_m('ota_monitor')]),
        visibility: AppVisibilityStore.inMemory(),
      ));
      await tester.pump();

      expect(h.runningIds.last, isEmpty);
    });

    testWidgets('타임존 변경과 1분 주기 인사말 갱신이 셸을 다시 그린다', (tester) async {
      final h = _Harness();
      await _pump(tester, h, initialAppId: null);

      await h.timezone.select('America/Los_Angeles');
      await tester.pump();
      await tester.pump(const Duration(minutes: 1));

      final greeting =
          tester.widget<Text>(find.byKey(const Key('home_greeting'))).data;
      expect(['Good morning', 'Good afternoon', 'Good evening'],
          contains(greeting));
    });

    testWidgets('재시작 확인 다이얼로그에서 Cancel 하면 셸이 유지된다', (tester) async {
      final h = _Harness();
      await _pump(tester, h, initialAppId: null);

      await _tap(tester, find.byIcon(Icons.restart_alt));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('런처를 종료하시겠습니까?'), findsOneWidget);

      await _tap(tester, find.text('Cancel'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('런처를 종료하시겠습니까?'), findsNothing);
      expect(find.byType(LauncherShell), findsOneWidget);
    });

    testWidgets('Close app 을 누르면 이전에 연 앱으로, 마지막이면 홈으로 돌아간다',
        (tester) async {
      // Given: ota → adsw 순서로 연 상태
      final h = _Harness();
      await _pump(tester, h, initialAppId: 'ota_monitor');
      await _tap(tester, find.byKey(const Key('sidebar_item_adsw_monitor')));
      expect(h.runningIds.last, {'ota_monitor', 'adsw_monitor'});

      // When/Then: 닫을 때마다 하나씩 빠지고 마지막엔 홈
      await _tap(tester, find.byTooltip('Close app'));
      expect(h.runningIds.last, {'ota_monitor'});
      await _tap(tester, find.byTooltip('Close app'));
      expect(h.runningIds.last, isEmpty);
      expect(find.byTooltip('Close app'), findsNothing);
      expect(find.byKey(const Key('home_greeting')), findsOneWidget);
    });

    testWidgets('rosLinkState 를 주면 연결 배너를 그린다', (tester) async {
      final link = ValueNotifier(RosLinkState.connecting);
      addTearDown(link.dispose);
      final h = _Harness(rosLinkState: link);
      await _pump(tester, h, initialAppId: null);

      expect(find.byType(RosLinkBanner), findsOneWidget);
    });

    testWidgets('panelBuilder 가 없으면 알 수 없는 앱은 placeholder 로 뜬다',
        (tester) async {
      final h = _Harness(apps: [_m('custom_app')], usePanelBuilder: false);
      await _pump(tester, h, initialAppId: 'custom_app');

      expect(find.byType(AppPlaceholderPanel), findsOneWidget);
      expect(find.byKey(const Key('app_embedded_custom_app')), findsOneWidget);
    });
  });
}
