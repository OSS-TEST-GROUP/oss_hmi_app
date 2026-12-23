import 'dart:io';

import 'package:flutter/foundation.dart';

/// 도메인 파일에 기록하는 워크로드 실행 모드 키 (MMF adsw_manager 가 읽는다).
const String kWorkloadModeEnvKey = 'OSS_WORKLOAD_MODE';

/// 고를 수 있는 모드. 순서는 화면 버튼 순서다 — docker 가 MMF 기본이라 앞에 둔다.
const List<String> kWorkloadModes = ['docker', 'k3s'];

/// 모드를 두는 파일 기본 경로 — Domain ID 와 같은 도메인 파일이다
/// (`/opt/mmf/config` → 컨테이너 `/mmf-config`).
const String kDefaultWorkloadEnvFile = '/opt/mmf/config/domain.env';

/// 옛 모드 파일 (2026-10-27 한 날만 쓰던 위치). 도메인 파일에 키가 없을 때 읽기만 한다 —
/// adsw_manager 와 같은 순서라 화면이 보드가 실제로 따르는 값을 보여 준다.
const String kLegacyWorkloadEnvFileName = 'workload.env';

/// 차량 컴퓨트(Autoware 가 도는 호스트)와 이 보드의 모드가 맞는지.
enum WorkloadModeSyncStatus {
  /// 차량 컴퓨트 값을 아직 모른다 (rosbridge 미연결 · domain_agent 없음 · 값 판독 불가).
  unknown,

  /// 두 값이 같다.
  inSync,

  /// 달라서 차량 컴퓨트 값으로 이 보드 파일을 맞췄다.
  adopted,

  /// 다르다 — 이 보드에서 바꿨지만 차량 컴퓨트에 반영되지 않았다(요청 실패·무응답).
  mismatch,

  /// 차량 컴퓨트 값으로 맞추려 했지만 이 보드 파일을 쓰지 못했다.
  adoptFailed,
}

/// 보드의 **워크로드 실행 모드**(k3s | docker)를 MMF 도메인 파일(`domain.env`)에 둔다.
///
/// 무엇을 고르는가: `k3s_workload` 가 있는 서비스(hmi_launcher, autoware 3종)를 누가 돌리는가.
///   - **k3s**    — ArgoCD(OTA) 가 배치한 Pod 가 먼저 돈다. 차량 클러스터가 없어 Pod 가 못 뜨면
///                  adsw_manager 가 docker 로 대신 띄운다.
///   - **docker** — adsw_manager 가 docker 로 바로 띄운다. Pod 가 배치돼도 기다리기만 하고,
///                  돌던 Pod 는 내려가 docker 에 넘긴다(guard.sh).
///
/// 도메인([DomainStore])과 같은 파일이지만 반영 방식이 다르다: adsw_manager 가 이 키를 **매 주기**
/// 읽는다 — 컨테이너 재생성 없이 수십 초 안에 넘겨받는다(도메인이 그대로면 oss-domain-apply 도
/// 재생성을 건너뛴다). 우선순위는 이 키 > 보드 env(board.env 의 OSS_WORKLOAD_MODE) > 서비스 목록
/// 항목 > docker 이므로, 키가 없으면 보드 기본을 따른다([mode] == null).
///
/// 한 파일을 [DomainStore] 와 나눠 쓰므로 쓸 때마다 현재 파일을 읽어 **모드 줄만** 바꾸고 나머지
/// 줄(도메인 두 키·주석)은 그대로 둔다.
///
/// 런처는 **자기 호스트의 파일만** 쓴다. 차량 컴퓨트 쪽은 rosbridge → domain_agent 로 따라간다
/// (도메인과 같은 경로, `LauncherRosKeeper.publishWorkloadModeRequest`).
///
/// **차량 컴퓨트가 기준이다** ([applyRemoteMode]). 모드는 차량 단위 설정 하나이고, Autoware 를
/// 실제로 띄우는 것은 차량 컴퓨트의 adsw_manager 다. 그쪽 파일이 따로 바뀌면(151 실측 2026-12-01:
/// 151 은 docker, 이 보드는 k3s 로 한 달간 어긋나 Settings 가 k3s 를 보여 주는데 Autoware 는
/// docker 모드로 대기했다) 이 보드가 그 값을 **가져온다**. 반대 방향(이 보드 값을 밀어 넣기)은
/// 하지 않는다 — 부팅한 런처가 옛 값으로 차량 컴퓨트의 의도된 변경을 덮어쓰게 된다.
/// 차량 컴퓨트에 닿지 않으면(server 다운 → docker 대체 상황) 이 보드 값을 그대로 쓴다.
///
/// I/O 는 주입받는다([DomainStore] 와 동일 관례) — 테스트는 [inMemory] 를 쓴다.
class WorkloadModeStore extends ChangeNotifier {
  WorkloadModeStore({
    required Future<String?> Function() readEnv,
    required Future<void> Function(String content) writeEnv,
    Future<String?> Function()? readLegacyEnv,
    this.envFilePath = kDefaultWorkloadEnvFile,
  })  : _readEnv = readEnv,
        _writeEnv = writeEnv,
        _readLegacyEnv = readLegacyEnv;

  /// [envFilePath] 에 원자적으로 쓴다(임시 파일 → rename) — adsw_manager 와
  /// oss-domain-apply.path(PathChanged)가 반쯤 쓴 파일을 읽지 않게.
  factory WorkloadModeStore.file(String envFilePath) {
    Future<String?> read(String path) async {
      final f = File(path);
      if (!await f.exists()) return null;
      return f.readAsString();
    }

    final slash = envFilePath.lastIndexOf('/');
    final legacyPath = slash < 0
        ? kLegacyWorkloadEnvFileName
        : '${envFilePath.substring(0, slash)}/$kLegacyWorkloadEnvFileName';
    return WorkloadModeStore(
      readEnv: () => read(envFilePath),
      readLegacyEnv: () => read(legacyPath),
      writeEnv: (content) async {
        final f = File(envFilePath);
        await f.parent.create(recursive: true);
        final tmp = File('$envFilePath.tmp.$pid');
        await tmp.writeAsString(content, flush: true);
        await tmp.rename(envFilePath);
      },
      envFilePath: envFilePath,
    );
  }

  /// 테스트용 — 파일 I/O 없이 메모리에만 보관한다.
  factory WorkloadModeStore.inMemory(
      {String? initialContent, String? legacyContent}) {
    String? env = initialContent;
    return WorkloadModeStore(
      readEnv: () async => env,
      readLegacyEnv: () async => legacyContent,
      writeEnv: (content) async => env = content,
    )..debugEnvSnapshot = () => env;
  }

  /// 도메인 파일 경로 — [DomainStore] 와 같은 `MMF_DOMAIN_ENV_FILE`, 없으면
  /// [kDefaultWorkloadEnvFile]. 런처 컨테이너는 `/mmf-config` 로 마운트한다.
  static String resolvePath(Map<String, String> env) {
    final domain = env['MMF_DOMAIN_ENV_FILE'];
    if (domain != null && domain.isNotEmpty) return domain;
    return kDefaultWorkloadEnvFile;
  }

  final Future<String?> Function() _readEnv;
  final Future<void> Function(String content) _writeEnv;
  final Future<String?> Function()? _readLegacyEnv;

  /// 도메인 파일 경로 (UI 표시용).
  final String envFilePath;

  /// 테스트가 파일 내용을 확인할 때 쓰는 훅([inMemory] 에서만 설정된다).
  String? Function()? debugEnvSnapshot;

  String? _mode;

  /// 보드가 따르는 Settings 모드. null 이면 파일에 값이 없다 → 보드 기본(board env / 서비스 목록)을 따른다.
  String? get mode => _mode;

  /// 마지막 쓰기 성공 여부. null = 아직 시도 안 함.
  bool? get lastWriteOk => _lastWriteOk;
  bool? _lastWriteOk;

  /// 쓰기 실패 이유(권한/경로). 성공이면 null.
  String? get lastError => _lastError;
  String? _lastError;

  /// 차량 컴퓨트(domain_agent 상태 토픽)가 알려 온 모드. null = 모른다.
  String? get remoteMode => _remoteMode;
  String? _remoteMode;

  /// 차량 컴퓨트와의 일치 상태.
  WorkloadModeSyncStatus get syncStatus => _syncStatus;
  WorkloadModeSyncStatus _syncStatus = WorkloadModeSyncStatus.unknown;

  /// 모드 값이 유효한지.
  static bool isValidMode(String? v) => v != null && kWorkloadModes.contains(v);

  /// 파일 본문에서 모드를 읽는다. 없거나 알 수 없는 값이면 null.
  static String? parse(String? content) {
    if (content == null) return null;
    for (final raw in content.split('\n')) {
      final line = raw.trim();
      if (!line.startsWith('$kWorkloadModeEnvKey=')) continue;
      final v = line.substring(kWorkloadModeEnvKey.length + 1).trim();
      return isValidMode(v) ? v : null;
    }
    return null;
  }

  /// [content] 의 모드 줄을 [mode] 로 바꾼 본문. 없으면 끝에 붙인다. 다른 줄은 그대로 둔다.
  static String upsert(String? content, String mode) {
    final line = '$kWorkloadModeEnvKey=$mode';
    final lines = (content ?? '').split('\n');
    if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
    final at = lines.indexWhere((l) => l.trim().startsWith('$kWorkloadModeEnvKey='));
    if (at >= 0) {
      lines[at] = line;
    } else {
      lines.add(line);
    }
    return '${lines.join('\n')}\n';
  }

  /// 파일을 읽어 온다. 도메인 파일에 없으면 옛 모드 파일. 없거나 깨졌으면 null(보드 기본) — 경계 방어.
  Future<void> load() async {
    try {
      var next = parse(await _readEnv());
      if (next == null && _readLegacyEnv != null) {
        next = parse(await _readLegacyEnv());
      }
      if (next != _mode) {
        _mode = next;
        notifyListeners();
      }
    } catch (_) {
      // 읽을 수 없는 파일 → 보드 기본으로 계속.
    }
  }

  /// 모드를 도메인 파일에 기록한다. 알 수 없는 값이면 아무것도 바꾸지 않고 false.
  ///
  /// 쓰기가 실패해도(권한 등) true 를 돌려주고 실패는 [lastWriteOk]/[lastError] 로 노출한다 —
  /// [DomainStore.select] 와 같은 관례다. 이 경우 [mode] 는 바꾸지 않는다(파일이 정본이다).
  Future<bool> select(String next) async {
    if (!isValidMode(next)) return false;
    await _write(next);
    if (_remoteMode != null) {
      _syncStatus = _mode == _remoteMode
          ? WorkloadModeSyncStatus.inSync
          : WorkloadModeSyncStatus.mismatch;
    }
    notifyListeners();
    return true;
  }

  /// 차량 컴퓨트가 알려 온 모드를 받는다 — 다르면 이 보드 파일을 그 값으로 맞춘다.
  ///
  /// 차량 컴퓨트 값이 **바뀌어 들어올 때만** 맞춘다(연결 직후의 latch 값 포함). 이 보드에서
  /// 바꾼 값이 차량 컴퓨트에 닿지 못한 경우는 [select] 가 [WorkloadModeSyncStatus.mismatch] 로
  /// 표시할 뿐 되돌리지 않는다 — 사용자가 방금 고른 값을 말없이 뒤집지 않기 위해서다.
  /// [load] 가 끝난 뒤에 불러야 한다(읽기 전 값과 비교해 헛되이 쓰지 않도록).
  ///
  /// 호출은 차례로 처리한다 — 앞 호출이 파일을 쓰는 동안 다음 값(요청 반영 · 파일 변경 재발행)이
  /// 들어오면, 아직 옛 [mode] 와 비교해 "일치" 로 판정하고 앞 호출이 뒤늦게 파일을 덮는다.
  Future<void> applyRemoteMode(String? remote) =>
      _remoteChain = _remoteChain.then((_) => _applyRemoteMode(remote));
  Future<void> _remoteChain = Future<void>.value();

  Future<void> _applyRemoteMode(String? remote) async {
    if (!isValidMode(remote)) {
      _remoteMode = null;
      _syncStatus = WorkloadModeSyncStatus.unknown;
      notifyListeners();
      return;
    }
    _remoteMode = remote;
    if (_mode == remote) {
      _syncStatus = WorkloadModeSyncStatus.inSync;
    } else {
      await _write(remote!);
      _syncStatus = _lastWriteOk == true
          ? WorkloadModeSyncStatus.adopted
          : WorkloadModeSyncStatus.adoptFailed;
    }
    notifyListeners();
  }

  /// 모드 줄만 바꿔 쓴다. 실패해도 예외를 올리지 않고 [lastWriteOk]/[lastError] 에 남긴다 —
  /// 실패하면 [mode] 는 그대로다(파일이 정본이다).
  Future<void> _write(String next) async {
    try {
      await _writeEnv(upsert(await _readEnv(), next));
      _mode = next;
      _lastWriteOk = true;
      _lastError = null;
    } catch (e) {
      _lastWriteOk = false;
      _lastError = e.toString();
    }
  }
}
