// WorkloadModeStore — 도메인 파일(domain.env)의 워크로드 실행 모드(k3s|docker) 줄 읽기·쓰기 계약.
//
// 파일 형식은 MMF adsw_manager(ReadWorkloadModeFile)와 domain_agent(RenderDomainEnv)가 함께
// 읽고 쓴다 — 키 이름이나 형식이 어긋나면 Settings 에서 바꿔도 보드가 조용히 따르지 않는다.
// 같은 파일을 DomainStore 와 나눠 쓰므로 서로의 줄을 지우지 않는 것도 계약이다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hmi_launcher/domain/domain_store.dart';
import 'package:hmi_launcher/domain/workload_mode_store.dart';

const _domainEnv = '# hmi_launcher Settings\nDDS_DOMAIN_ID=5\nROS_DOMAIN_ID=7\n';

void main() {
  group('parse', () {
    test('OSS_WORKLOAD_MODE 줄을 읽고 주석·공백은 무시한다', () {
      expect(WorkloadModeStore.parse('# c\n  OSS_WORKLOAD_MODE=k3s  \n'), 'k3s');
      expect(WorkloadModeStore.parse('OSS_WORKLOAD_MODE=docker\n'), 'docker');
    });

    test('파일·키가 없거나 알 수 없는 값이면 null (보드 기본을 따른다)', () {
      expect(WorkloadModeStore.parse(null), isNull);
      expect(WorkloadModeStore.parse('DDS_DOMAIN_ID=42\n'), isNull);
      expect(WorkloadModeStore.parse('OSS_WORKLOAD_MODE=\n'), isNull);
      expect(WorkloadModeStore.parse('OSS_WORKLOAD_MODE=dokcer\n'), isNull);
    });
  });

  group('upsert', () {
    test('모드 줄만 바꾸고 도메인 줄·주석은 그대로 둔다', () {
      final added = WorkloadModeStore.upsert(_domainEnv, 'k3s');
      expect(added, '${_domainEnv}OSS_WORKLOAD_MODE=k3s\n');
      expect(WorkloadModeStore.upsert(added, 'docker'),
          '${_domainEnv}OSS_WORKLOAD_MODE=docker\n');
    });

    test('파일이 없으면 모드 줄 하나', () {
      expect(WorkloadModeStore.upsert(null, 'k3s'), 'OSS_WORKLOAD_MODE=k3s\n');
    });
  });

  test('select 는 도메인 줄을 지우지 않고 load 가 다시 읽는다', () async {
    final store = WorkloadModeStore.inMemory(initialContent: _domainEnv);
    await store.load();
    expect(store.mode, isNull);

    expect(await store.select('k3s'), isTrue);
    expect(store.mode, 'k3s');
    expect(store.lastWriteOk, isTrue);
    expect(store.debugEnvSnapshot!(), contains('\nOSS_WORKLOAD_MODE=k3s\n'));
    expect(store.debugEnvSnapshot!(), contains('DDS_DOMAIN_ID=5\nROS_DOMAIN_ID=7\n'));

    final reread = WorkloadModeStore.inMemory(
        initialContent: store.debugEnvSnapshot!());
    await reread.load();
    expect(reread.mode, 'k3s');
  });

  test('도메인 파일에 키가 없으면 옛 workload.env 를 읽는다 — 도메인 파일이 이긴다', () async {
    final legacyOnly = WorkloadModeStore.inMemory(
        initialContent: _domainEnv, legacyContent: 'OSS_WORKLOAD_MODE=k3s\n');
    await legacyOnly.load();
    expect(legacyOnly.mode, 'k3s');

    final both = WorkloadModeStore.inMemory(
        initialContent: '${_domainEnv}OSS_WORKLOAD_MODE=docker\n',
        legacyContent: 'OSS_WORKLOAD_MODE=k3s\n');
    await both.load();
    expect(both.mode, 'docker');
  });

  test('도메인 변경(DomainStore)이 모드 줄을 지우지 않는다', () async {
    final domain = DomainStore.inMemory(
        initialEnvContent: '${_domainEnv}OSS_WORKLOAD_MODE=k3s\n');
    expect(await domain.select(dds: 9, ros: 9), isTrue);
    final env = domain.debugEnvSnapshot!()!;
    expect(env, contains('DDS_DOMAIN_ID=9\nROS_DOMAIN_ID=9\n'));
    expect(WorkloadModeStore.parse(env), 'k3s');

    // 모드가 없던 파일은 모드 줄 없이 쓴다 (= 보드 기본)
    final plain = DomainStore.inMemory(initialEnvContent: _domainEnv);
    await plain.select(dds: 1, ros: 1);
    expect(WorkloadModeStore.parse(plain.debugEnvSnapshot!()), isNull);
  });

  test('알 수 없는 모드는 거부하고 아무것도 쓰지 않는다', () async {
    final store = WorkloadModeStore.inMemory(
        initialContent: 'OSS_WORKLOAD_MODE=docker\n');
    await store.load();
    expect(await store.select('kubernetes'), isFalse);
    expect(store.mode, 'docker');
    expect(store.debugEnvSnapshot!(), 'OSS_WORKLOAD_MODE=docker\n');
  });

  test('쓰기에 실패하면 모드는 그대로 두고 이유를 남긴다', () async {
    final store = WorkloadModeStore(
      readEnv: () async => null,
      writeEnv: (_) async => throw const FileSystemException('denied'),
    );
    expect(await store.select('k3s'), isTrue);
    expect(store.mode, isNull);
    expect(store.lastWriteOk, isFalse);
    expect(store.lastError, contains('denied'));
  });

  test('file: 원자적으로 쓰고(임시 파일이 남지 않는다) 옛 파일은 건드리지 않는다', () async {
    final dir = await Directory.systemTemp.createTemp('workload_mode_');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/domain.env';
    final legacy = '${dir.path}/workload.env';
    File(path).writeAsStringSync(_domainEnv);
    File(legacy).writeAsStringSync('OSS_WORKLOAD_MODE=k3s\n');

    final before = WorkloadModeStore.file(path);
    await before.load();
    expect(before.mode, 'k3s'); // 옮기기 전: 옛 파일의 값

    await WorkloadModeStore.file(path).select('docker');
    expect(File(path).readAsStringSync(), '${_domainEnv}OSS_WORKLOAD_MODE=docker\n');
    expect(File(legacy).readAsStringSync(), 'OSS_WORKLOAD_MODE=k3s\n');
    expect(dir.listSync().map((e) => e.path).toSet(), {path, legacy});

    final store = WorkloadModeStore.file(path);
    await store.load();
    expect(store.mode, 'docker');
  });

  test('resolvePath: 도메인 파일(MMF_DOMAIN_ENV_FILE) > 기본', () {
    expect(
        WorkloadModeStore.resolvePath(
            {'MMF_DOMAIN_ENV_FILE': '/mmf-config/domain.env'}),
        '/mmf-config/domain.env');
    expect(WorkloadModeStore.resolvePath({}), kDefaultWorkloadEnvFile);
    expect(kDefaultWorkloadEnvFile, kDefaultDomainEnvFile);
  });

  // 차량 컴퓨트가 기준 — 값이 들어오면 이 보드를 맞추고(pull), 이 보드 값을 밀어 넣지는 않는다.
  // 151 실측(2026-12-01): 151 docker / 보드 k3s 로 한 달 어긋나 Settings 가 사실과 달랐다.
  group('applyRemoteMode (차량 컴퓨트 기준 동기화)', () {
    test('값을 모르면(null·?·알 수 없는 값) unknown — 이 보드 파일은 건드리지 않는다', () async {
      final store = WorkloadModeStore.inMemory(
          initialContent: '${_domainEnv}OSS_WORKLOAD_MODE=k3s\n');
      await store.load();
      for (final v in [null, '?', 'dokcer']) {
        await store.applyRemoteMode(v);
        expect(store.syncStatus, WorkloadModeSyncStatus.unknown);
        expect(store.remoteMode, isNull);
        expect(store.mode, 'k3s');
      }
      expect(store.debugEnvSnapshot!(), '${_domainEnv}OSS_WORKLOAD_MODE=k3s\n');
    });

    test('같으면 inSync — 쓰지 않는다', () async {
      var writes = 0;
      final store = WorkloadModeStore(
        readEnv: () async => 'OSS_WORKLOAD_MODE=docker\n',
        writeEnv: (_) async => writes++,
      );
      await store.load();
      await store.applyRemoteMode('docker');
      expect(store.syncStatus, WorkloadModeSyncStatus.inSync);
      expect(store.remoteMode, 'docker');
      expect(writes, 0);
    });

    test('다르면 차량 컴퓨트 값으로 이 보드 파일을 맞추고 adopted — 도메인 줄은 그대로', () async {
      final store = WorkloadModeStore.inMemory(
          initialContent: '${_domainEnv}OSS_WORKLOAD_MODE=k3s\n');
      await store.load();
      var notified = 0;
      store.addListener(() => notified++);

      await store.applyRemoteMode('docker');

      expect(store.mode, 'docker');
      expect(store.syncStatus, WorkloadModeSyncStatus.adopted);
      expect(store.debugEnvSnapshot!(), '${_domainEnv}OSS_WORKLOAD_MODE=docker\n');
      expect(notified, greaterThan(0));
    });

    test('이 보드 파일에 값이 없어도(보드 기본) 차량 컴퓨트 값을 받아 적는다', () async {
      final store = WorkloadModeStore.inMemory(initialContent: _domainEnv);
      await store.load();
      expect(store.mode, isNull);
      await store.applyRemoteMode('k3s');
      expect(store.mode, 'k3s');
      expect(store.syncStatus, WorkloadModeSyncStatus.adopted);
    });

    test('맞추다 쓰기에 실패하면 adoptFailed — 모드는 그대로, 이유를 남긴다', () async {
      final store = WorkloadModeStore(
        readEnv: () async => 'OSS_WORKLOAD_MODE=k3s\n',
        writeEnv: (_) async => throw const FileSystemException('Permission denied'),
      );
      await store.load();
      await store.applyRemoteMode('docker');
      expect(store.mode, 'k3s');
      expect(store.syncStatus, WorkloadModeSyncStatus.adoptFailed);
      expect(store.lastError, contains('Permission denied'));
    });

    test('이 보드에서 바꾼 값이 차량 컴퓨트와 다르면 mismatch — 되돌리지 않는다', () async {
      final store = WorkloadModeStore.inMemory(initialContent: 'OSS_WORKLOAD_MODE=docker\n');
      await store.load();
      await store.applyRemoteMode('docker');
      expect(store.syncStatus, WorkloadModeSyncStatus.inSync);

      await store.select('k3s'); // 원격 요청이 닿지 않은 경우
      expect(store.mode, 'k3s');
      expect(store.syncStatus, WorkloadModeSyncStatus.mismatch);

      await store.applyRemoteMode('k3s'); // 원격이 뒤늦게 반영을 알려 오면 일치
      expect(store.syncStatus, WorkloadModeSyncStatus.inSync);
    });

    test('연달아 들어온 값은 차례로 처리한다 — 마지막 값이 파일·상태 모두에 남는다', () async {
      // 리뷰 지적(2026-12-01): 앞 호출이 파일을 쓰는 사이 다음 값이 옛 mode 와 비교돼 "일치" 로
      // 판정되고, 앞 호출이 뒤늦게 파일을 덮어 (mode=docker, remote=k3s, inSync) 가 되던 순서.
      String env = 'OSS_WORKLOAD_MODE=k3s\n';
      final store = WorkloadModeStore(
        readEnv: () async => env,
        writeEnv: (c) async {
          await Future<void>.delayed(const Duration(milliseconds: 50)); // 느린 쓰기
          env = c;
        },
      );
      await store.load();

      final first = store.applyRemoteMode('docker');
      final second = store.applyRemoteMode('k3s');
      await Future.wait([first, second]);

      expect(store.remoteMode, 'k3s');
      expect(store.mode, 'k3s');
      expect(env, 'OSS_WORKLOAD_MODE=k3s\n');
      expect(store.syncStatus, WorkloadModeSyncStatus.adopted);
    });

    test('차량 컴퓨트 값을 모를 때 이 보드에서 바꾸면 상태는 unknown 그대로', () async {
      final store = WorkloadModeStore.inMemory(initialContent: 'OSS_WORKLOAD_MODE=docker\n');
      await store.load();
      await store.select('k3s');
      expect(store.syncStatus, WorkloadModeSyncStatus.unknown);
    });
  });
}
