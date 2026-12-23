import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:roslibdart/roslibdart.dart';
import 'package:get/get.dart';
import 'package:hmi_log/hmi_log.dart';

import '../domain/launcher_config.dart';

typedef RosFactory = Ros Function(String url);

/// L009: Unified ROS connection keeper for the launcher.
///
/// Simplified from ota_monitor's RosKeeper. Registers a single Ros instance
/// via GetX that all embedded plugin collectors share.
///
/// Creates and maintains a single `Ros` instance registered via GetX,
/// which embedded plugin collectors (OtaCollector, AdswCollector, etc.)
/// can access via `Get.find<Ros>()`.
/// 원격 호스트의 domain_agent 가 구독하는 토픽 (MMF ext_comm/domain_agent).
const String kDomainSetTopic = '/mmf/domain/set';

/// 원격 호스트의 domain_agent 가 결과를 latch 발행하는 토픽.
const String kDomainStateTopic = '/mmf/domain/state';

/// 런처가 rosbridge 왕복 확인에 쓰는 토픽. 자기가 보낸 것을 자기가 받는다.
const String kLinkProbeTopic = '/hmi_launcher/link_probe';

/// rosbridge(차량 컴퓨트)와의 연결 상태 — 화면 배너가 이것을 보여 준다.
enum RosLinkState {
  /// 아직 한 번도 연결되지 않았다(부팅 직후 등).
  connecting,

  /// 연결돼 있고 왕복도 확인됐다.
  up,

  /// 연결됐었으나 지금은 끊겼다(소켓 종료 또는 왕복 응답 없음).
  down,
}

/// 원격 전파 결과.
///
/// `sent` 와 `acked` 를 구분하는 이유: rosbridge 가 publish 를 받아 주는 것과 원격
/// 호스트의 agent 가 실제로 파일에 쓴 것은 다르다. 발행 직후 discovery 가 끝나기
/// 전이면 샘플이 유실될 수 있는데(실측: `ros2 topic pub --once` 가 그렇다), 그때
/// "전송 성공" 이라고 알리면 **조용한 거짓 성공**이 된다.
enum DomainPublishResult {
  /// agent 가 그 값으로 파일에 썼음을 상태 토픽으로 확인했다.
  acked,

  /// 발행은 했지만 확인 못 함 — agent 가 없거나(구버전 ext-ros2) 응답이 늦다.
  unconfirmed,

  /// 발행 자체가 실패 (ROS 미연결 등).
  failed,
}

class LauncherRosKeeper {
  LauncherRosKeeper(
    this.cfg, {
    RosFactory? rosFactory,
    DateTime Function()? clock,
  })  : _rosFactory = rosFactory ?? ((url) => Ros(url: url)),
        _now = clock ?? DateTime.now;

  final LauncherConfig cfg;
  final RosFactory _rosFactory;
  final DateTime Function() _now;

  /// 이 시간 동안 probe 가 돌아오지 않으면 끊긴 것으로 본다(heartbeat 주기마다 하나씩 보낸다).
  ///
  /// 왜 소켓 상태만으로는 부족한가: roslibdart 는 ping 이 없어서 케이블이 빠지거나 상대 보드가
  /// 멈추면 TCP 가 끊김을 알아챌 때까지(수 분) `Status.connected` 로 남는다. rosbridge 는 같은
  /// 연결이 보낸 publish 도 구독자에게 되돌려 주므로(223 실측 왕복 2~4 ms) 이것으로 생존을 잰다.
  static const Duration probeTimeout = Duration(seconds: 5);

  /// 실제로 쓰는 기한 — probe 는 heartbeat 주기마다 하나씩 나가므로, 주기를 길게 설정해도
  /// 박동 사이에 끊김으로 보이지 않게 주기의 3 배 이상으로 잡는다(기본 1 초 → 5 초).
  Duration get _effectiveProbeTimeout {
    final byHeartbeat = Duration(seconds: cfg.heartbeatIntervalSec * 3);
    return byHeartbeat > probeTimeout ? byHeartbeat : probeTimeout;
  }

  /// 연결 상태. 소켓이 열려 있고(정착 후) probe 왕복이 [probeTimeout] 안에 있을 때만 [RosLinkState.up].
  final ValueNotifier<RosLinkState> linkState =
      ValueNotifier<RosLinkState>(RosLinkState.connecting);

  // 다른 런처(같은 rosbridge 에 붙은 테스트 런처 등)의 probe 와 섞이지 않게 인스턴스마다 다른 값.
  final String _probeNonce =
      '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 32)}';
  int _probeSeq = 0;
  Topic? _probeTopic;
  DateTime? _lastProbeEchoAt;
  // 현재 Ros 에서 probe 가 한 번이라도 돌아왔는가. 돌아온 적이 없으면(되돌려 주지 않는 브리지)
  // 왕복을 판정에 쓰지 않는다 — 그런 환경에서 영원히 "끊김" 으로 보이면 안 된다.
  bool _probeEchoSeen = false;
  bool _everUp = false;

  Ros? _ros;
  Topic? _statusTopic;
  Topic? _domainSetTopic;
  Topic? _domainStateTopic;
  String? _lastDomainState;
  final Map<String, Topic> _appStatusTopics = {};
  Set<String> _runningAppIds = {};
  Timer? _reconnectPoll;
  Timer? _heartbeatTimer;
  StreamSubscription<Status>? _statusSub;

  bool _stopping = false;
  bool _reconnecting = false;
  // 현재 Ros 인스턴스가 한 번이라도 connected 였는가 — 끊긴 뒤 재접속이면 인스턴스를 새로 만든다.
  bool _hadConnection = false;
  Timer? _settleTimer;
  // Held true from a reconnect kick until the connection actually settles
  // (_onConnected) or a safety timeout fires — prevents the 2s watchdog from
  // firing overlapping connect() calls that close+reopen the socket (churn).
  Timer? _reconnectGuardTimer;

  Ros get ros => _ros ?? (throw StateError('ROS not initialized'));

  /// Number of consecutive reconnect failures.
  final ValueNotifier<int> consecutiveFailures = ValueNotifier<int>(0);

  /// 차량 컴퓨트 domain_agent 가 상태 토픽으로 알려 온 워크로드 모드(`file_mode=`).
  /// null = 모른다(미연결 · agent 없음 · `?`). 연결이 붙으면 latch 값이 한 번 들어온다.
  final ValueNotifier<String?> remoteWorkloadMode = ValueNotifier<String?>(null);

  /// 상태 본문(`file_dds=..;file_ros=..;file_mode=..;...`)에서 모드 값을 꺼낸다. 없으면 null.
  /// 값 검증(k3s|docker)은 받는 쪽(`WorkloadModeStore.applyRemoteMode`)이 한다.
  static String? parseFileMode(String state) {
    for (final part in state.split(';')) {
      final kv = part.trim();
      if (kv.startsWith('file_mode=')) {
        final v = kv.substring('file_mode='.length).trim();
        return v.isEmpty ? null : v;
      }
    }
    return null;
  }

  /// 상태 토픽 수신 — 반영 확인([_publishHostConfig])과 모드 동기화가 같이 쓴다.
  ///
  /// roslibdart 의 Topic 은 구독을 한 번만 보낸다(두 번째 subscribe 의 handler 는 붙지 않는다).
  /// 그래서 handler 를 이 하나로 두고 [_onSettled] 에서 먼저 구독한다.
  Future<void> _onDomainState(Map<String, dynamic> msg) async {
    final d = msg['data'];
    if (d is! String) return;
    _lastDomainState = d;
    remoteWorkloadMode.value = parseFileMode(d);
  }

  Future<void> start() async {
    await stop();
    _stopping = false;

    _createRos();

    // Watchdog poll
    _reconnectPoll?.cancel();
    _reconnectPoll = Timer.periodic(
        Duration(seconds: cfg.rosReconnectIntervalSec), (_) async {
      final r = _ros;
      if (_stopping || r == null) return;
      if (_reconnecting) return;
      if (await _isStableConnected(r)) return;
      _kickReconnect();
    });

    // Heartbeat timer
    _heartbeatTimer?.cancel();
    _heartbeatTimer =
        Timer.periodic(Duration(seconds: cfg.heartbeatIntervalSec), (_) async {
      _publishHeartbeats();
    });

    _kickReconnect();
  }

  /// Ros 인스턴스와 런처 소유 토픽을 새로 만들고 상태 스트림을 붙인다.
  ///
  /// roslibdart 의 Topic 은 subscribe/advertise id 를 한 번 잡으면 같은 Ros 로 재접속해도
  /// 다시 보내지 않는다. 그래서 끊겼다 붙으면 rosbridge(새 프로세스)에는 구독·advertise 가
  /// 하나도 없다 — lfc 목록이 비고 Start/Stop 이 "unregistered topic" 으로 버려졌다(151 실측
  /// 2026-10-28, rosbridge 재기동 뒤). 재접속 때 이 함수로 **새 인스턴스**를 만들면 임베디드
  /// 앱 collector 들이 GetX 의 Ros 가 바뀐 것을 보고 스스로 다시 구독한다.
  void _createRos() {
    _ros = _rosFactory(cfg.rosUrl.toString());
    _hadConnection = false;

    _statusTopic = Topic(
      ros: _ros!,
      name: cfg.statusTopic,
      type: 'std_msgs/String',
      reconnectOnClose: true,
    );
    // 도메인 토픽은 **미리** advertise 한다. Apply 시점에 새로 만들면 discovery 가
    // 끝나기 전에 발행돼 첫 샘플이 유실될 수 있다(실측). 연결 직후 만들어 두면
    // 사용자가 Settings 를 열 때쯤엔 이미 매칭돼 있다.
    _domainSetTopic = Topic(
      ros: _ros!,
      name: kDomainSetTopic,
      type: 'std_msgs/String',
      reconnectOnClose: true,
    );
    _domainStateTopic = Topic(
      ros: _ros!,
      name: kDomainStateTopic,
      type: 'std_msgs/String',
      reconnectOnClose: true,
    );
    _probeTopic = Topic(
      ros: _ros!,
      name: kLinkProbeTopic,
      type: 'std_msgs/String',
      reconnectOnClose: true,
    );
    _lastProbeEchoAt = null;
    _probeEchoSeen = false;
    _appStatusTopics.clear(); // 옛 인스턴스에 묶인 토픽은 버리고 새로 만든다
    _syncAppStatusTopics();

    _statusSub = _ros!.statusStream.listen(
      (s) async {
        HmiLog.i('launcher', 'ROS status=$s');
        if (s == Status.connected) _onConnected();
        _updateLinkState();
      },
      onError: (e, st) => HmiLog.w('launcher', 'ROS statusStream error: $e'),
      onDone: () => HmiLog.i('launcher', 'ROS statusStream done'),
    );
  }

  /// 한 번 붙었던 연결이 끊긴 뒤면 옛 인스턴스를 닫고 새로 만든다([_createRos] 참고).
  /// 첫 연결을 기다리는 중(rosbridge 가 아직 안 뜸)에는 인스턴스를 유지한다 — 매번 새로
  /// 만들면 GetX 의 Ros 가 계속 바뀌어 collector 들이 헛되이 재구독한다.
  Future<void> _renewRosAfterDrop() async {
    if (!_hadConnection) return;
    HmiLog.w('launcher', 'ROS connection dropped — new Ros instance so apps resubscribe');
    await _statusSub?.cancel();
    _statusSub = null;
    final old = _ros;
    _createRos();
    // 끊긴 소켓의 close 는 끝나지 않을 수 있다 — 기다리지 않는다.
    unawaited(old?.close().timeout(const Duration(seconds: 2)).catchError(
        (Object e) => HmiLog.w('launcher', 'ROS old Ros close error: $e')));
  }

  Future<void> stop() async {
    _stopping = true;
    _reconnectPoll?.cancel();
    _reconnectPoll = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _reconnectGuardTimer?.cancel();
    _reconnectGuardTimer = null;
    _settleTimer?.cancel();
    _settleTimer = null;
    _reconnecting = false;
    await _statusSub?.cancel();
    _statusSub = null;
    _ros?.close();
    _ros = null;
    _statusTopic = null;
    _domainSetTopic = null;
    _domainStateTopic = null;
    final probe = _probeTopic;
    if (probe != null) {
      unawaited(probe.unsubscribe().catchError((Object e) =>
          HmiLog.w('launcher', 'ROS link probe unsubscribe error: $e')));
    }
    _probeTopic = null;
    _lastDomainState = null;
    remoteWorkloadMode.value = null;
    _appStatusTopics.clear();
  }

  /// Updates app heartbeat topics for embedded apps currently kept alive by
  /// the launcher. Each app publishes std_msgs/String(data: running) on
  /// `/app_status/{appId}` while it remains open.
  /// 원격 호스트(차량 컴퓨트)의 도메인 파일을 갱신해 달라고 요청한다.
  ///
  /// 런처는 **자기 호스트의** domain.env 만 쓴다. Autoware·MMF core·ext-ros2 가 다른
  /// 호스트에 있으면 그쪽은 옛 값으로 남으므로(실측 2026-09-04: 81 을 5/5 로 저장했으나
  /// 151 은 42/42), 그 호스트의 `domain_agent` 에게 rosbridge 로 요청을 보낸다.
  ///
  /// 페이로드는 domain.env 와 같은 `KEY=VALUE` 형식이다 — 사람이 로그만 봐도 무엇이
  /// 오갔는지 안다. agent 는 값만 취해 정규 형식으로 다시 쓴다(원격이 보낸 임의
  /// 텍스트가 그 호스트의 설정 파일이 되지 않도록).
  ///
  /// ⚠ 이 요청은 **도메인을 바꾸기 전** 도메인으로 전달된다(바꾼 뒤엔 서로 안 보인다).
  /// 그래서 rosbridge 가 아직 옛 ROS 도메인에 있는 이 시점에 보내는 것이 맞다.
  /// 반영에는 그 호스트의 컨테이너 재생성이 필요하다 — agent 는 파일만 쓴다.
  ///
  /// 연결이 없으면 false. 호출부는 이 값으로 "원격 반영 요청됨/못 보냄" 을 알린다.
  Future<DomainPublishResult> publishDomainRequest(
          {required int dds, required int ros}) =>
      _publishHostConfig(
        what: 'domain',
        payload: 'DDS_DOMAIN_ID=$dds\nROS_DOMAIN_ID=$ros\n',
        // agent 가 파일에 쓴 값을 상태로 되돌려 준다 — 그 값이 보낸 것과 같으면 반영 확인이다.
        want: 'file_dds=$dds;file_ros=$ros',
      );

  /// 원격 호스트(차량 컴퓨트)의 워크로드 실행 모드(k3s|docker)를 바꿔 달라고 요청한다.
  ///
  /// 도메인과 같은 토픽·같은 agent·같은 도메인 파일(domain.env)이다 — 런처가 쓸 수 있는 것은 자기
  /// 호스트 것뿐이라는 사정도 같다. 다른 점은 재생성이 필요 없다는 것이다: 그 호스트의
  /// adsw_manager 가 매 주기 파일을 읽고, oss-domain-apply 는 도메인이 그대로라 재생성을 건너뛴다.
  ///
  /// 구버전 domain_agent 는 이 요청을 "도메인 키 없음" 으로 거부한다 → [DomainPublishResult.unconfirmed].
  Future<DomainPublishResult> publishWorkloadModeRequest(String mode) =>
      _publishHostConfig(
        what: 'workload mode',
        payload: 'OSS_WORKLOAD_MODE=$mode\n',
        want: 'file_mode=$mode;',
      );

  /// domain_agent 에 KEY=VALUE 요청을 보내고, 상태 토픽에 [want] 가 보이면 반영 확인이다.
  Future<DomainPublishResult> _publishHostConfig({
    required String what,
    required String payload,
    required String want,
  }) async {
    final set = _domainSetTopic;
    final state = _domainStateTopic;
    if (set == null) return DomainPublishResult.failed;

    // agent 의 응답을 받기 위해 먼저 구독한다. 상태 토픽은 latch(TRANSIENT_LOCAL)
    // 라 구독 직후 현재 값이 한 번 온다 — 그건 아직 옛 값일 수 있으므로 우리가
    // 보낸 값과 일치하는지로 판정한다.
    _lastDomainState = null;
    try {
      await state?.subscribe(_onDomainState); // 이미 구독 중이면 no-op
    } catch (e) {
      HmiLog.w('launcher', 'ROS $what state subscribe failed: $e');
    }

    try {
      await set.advertise();
      await set.publish({'data': payload});
      HmiLog.i('launcher', 'ROS $what request published: ${payload.trim()}');
    } catch (e) {
      HmiLog.w('launcher', 'ROS $what request failed: $e');
      return DomainPublishResult.failed;
    }

    // 최대 3 초(0.25s × 12) 기다린다. 마운트가 없는 배포에선 agent 가 docker 헬퍼로
    // 읽고 쓰느라 1~2 초 걸린다.
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final st = _lastDomainState;
      if (st != null && st.contains(want)) {
        HmiLog.i('launcher', 'ROS $what request acked: $st');
        return DomainPublishResult.acked;
      }
    }
    HmiLog.w('launcher', 'ROS $what request unconfirmed (state=$_lastDomainState)');
    return DomainPublishResult.unconfirmed;
  }

  void setRunningAppIds(Iterable<String> appIds) {
    final normalized = {
      for (final id in appIds)
        if (id.trim().isNotEmpty) id.trim(),
    };
    if (setEquals(_runningAppIds, normalized)) return;
    _runningAppIds = normalized;
    HmiLog.i('launcher', "ROS running apps=${_runningAppIds.join(', ')}");
    _syncAppStatusTopics();
    _publishHeartbeats();
  }

  void _syncAppStatusTopics() {
    final r = _ros;
    if (r == null) return;

    _appStatusTopics.removeWhere((appId, _) => !_runningAppIds.contains(appId));
    for (final appId in _runningAppIds) {
      _appStatusTopics.putIfAbsent(
        appId,
        () {
          final topic = Topic(
            ros: r,
            name: '/app_status/$appId',
            type: 'std_msgs/String',
            reconnectOnClose: true,
          );
          HmiLog.i('launcher', 'ROS app status topic=/app_status/$appId');
          if (_hadConnection && r.status == Status.connected) {
            unawaited(topic.advertise());
          }
          return topic;
        },
      );
    }
  }

  void _publishHeartbeats() {
    final r = _ros;
    if (r == null || r.status != Status.connected) {
      _updateLinkState();
      return;
    }
    try {
      _statusTopic?.publish({'data': 'running'});
      for (final entry in _appStatusTopics.entries) {
        entry.value.publish({'data': 'running'});
      }
      if (_hadConnection) {
        _probeTopic?.publish({'data': '$_probeNonce:${_probeSeq++}'});
      }
    } catch (e) {
      HmiLog.w('launcher', 'ROS heartbeat publish error: $e');
    }
    _updateLinkState();
  }

  Future<void> _onProbeEcho(Map<String, dynamic> msg) async {
    final d = msg['data'];
    if (d is! String || !d.startsWith('$_probeNonce:')) return; // 다른 런처의 probe
    _lastProbeEchoAt = _now();
    _probeEchoSeen = true;
    _updateLinkState();
  }

  /// [linkState] 를 다시 계산한다 — heartbeat 주기, 소켓 상태 변화, probe 수신 때 부른다.
  void _updateLinkState() {
    final r = _ros;
    final last = _lastProbeEchoAt;
    final isUp = r != null &&
        _hadConnection &&
        r.status == Status.connected &&
        (!_probeEchoSeen ||
            (last != null && _now().difference(last) < _effectiveProbeTimeout));
    if (isUp) _everUp = true;
    // 한 번 붙었던 뒤로는 재접속을 시도하는 동안에도 down 으로 둔다 — 화면에는 "끊겼습니다,
    // 다시 연결하는 중" 이 계속 보여야 운영자가 지금 명령이 전달되지 않는다는 것을 안다.
    final next = isUp
        ? RosLinkState.up
        : (_everUp ? RosLinkState.down : RosLinkState.connecting);
    if (linkState.value != next) {
      HmiLog.log(next == RosLinkState.down ? LogLevel.warn : LogLevel.info,
          'launcher', 'ROS link ${linkState.value.name} -> ${next.name}');
      linkState.value = next;
    }
  }

  Future<bool> _isStableConnected(Ros r) async {
    return r.status == Status.connected;
  }

  Future<void> _kickReconnect() async {
    if (_reconnecting) return;

    if (_ros == null) return;

    if (_ros!.status == Status.connected) {
      consecutiveFailures.value = 0;
      return;
    }

    // Hold the guard across the async connect: cleared by _onConnected on
    // success, or by the safety timer if the attempt never settles. Previously
    // the guard was released synchronously, so the next 2s watchdog tick fired
    // another connect() mid-handshake — closing + reopening the socket in a
    // ~2s churn loop that reset every shared-Ros subscription.
    _reconnecting = true;
    consecutiveFailures.value++;
    HmiLog.i('launcher', 'ROS reconnect attempt ${consecutiveFailures.value}');

    _reconnectGuardTimer?.cancel();
    _reconnectGuardTimer = Timer(const Duration(seconds: 8), () {
      _reconnecting = false;
    });

    await _renewRosAfterDrop();
    if (_stopping) return;
    _ros?.connect();
  }

  void _onConnected() {
    // roslibdart 는 connect() 직후 소켓이 열리기도 전에 connected 를 낸다(rosbridge 가 없어도).
    // 그 순간 GetX 에 넘기거나 advertise 하면 죽은 소켓으로 나가 버리고, Topic 은 advertise 됐다고
    // 기억해 진짜 연결에서 다시 보내지 않는다(151 실측: 재접속 뒤 /app_status·요청 토픽이 매번
    // "unregistered topic"). 3 초 동안 끊기지 않아야 실제로 붙은 것으로 보고 그때 넘긴다.
    final r = _ros;
    consecutiveFailures.value = 0;
    // Connection reported — release the reconnect guard + cancel the safety timer.
    _reconnecting = false;
    _reconnectGuardTimer?.cancel();
    _reconnectGuardTimer = null;
    _settleTimer?.cancel();
    _settleTimer = Timer(const Duration(seconds: 3), () {
      if (_stopping || !identical(r, _ros) || r?.status != Status.connected) return;
      unawaited(_onSettled());
    });
  }

  /// 연결이 3 초 유지됐다 — Ros 를 앱들에 넘기고 런처 토픽을 advertise 한다.
  Future<void> _onSettled() async {
    _hadConnection = true;
    HmiLog.i('launcher', 'ROS connection settled');

    // Register the global Ros ONCE. Replace only when the instance actually
    // changed (e.g. a reconnect after a drop recreated it). Replacing with the
    // SAME instance on every reconnect churns GetX and orphaned the shared-Ros
    // subscriptions of lfc_monitor / adsw_monitor (diagnostics tab).
    if (!Get.isRegistered<Ros>()) {
      Get.put<Ros>(_ros!);
      HmiLog.i('launcher', 'ROS registered in GetX');
    } else if (!identical(Get.find<Ros>(), _ros)) {
      Get.replace<Ros>(_ros!);
      HmiLog.i('launcher', 'ROS replaced in GetX (instance changed)');
    }

    try {
      await _statusTopic?.advertise();
      for (final topic in _appStatusTopics.values) {
        await topic.advertise();
      }
    } catch (e) {
      HmiLog.w('launcher', 'ROS status advertise error: $e');
    }

    // 연결 확인 probe — 정착 시점을 첫 수신으로 친다(첫 왕복 전에 끊김으로 보이지 않게).
    _lastProbeEchoAt = _now();
    try {
      await _probeTopic?.subscribe(_onProbeEcho);
    } catch (e) {
      HmiLog.w('launcher', 'ROS link probe subscribe error: $e');
    }
    _updateLinkState();

    // 차량 컴퓨트의 현재 모드를 받아 둔다 — 상태 토픽은 latch 라 구독 직후 현재 값이 온다.
    // 새 Ros 인스턴스(재접속)면 새 Topic 이라 다시 구독된다.
    try {
      await _domainStateTopic?.subscribe(_onDomainState);
    } catch (e) {
      HmiLog.w('launcher', 'ROS domain state subscribe error: $e');
    }
  }
}
