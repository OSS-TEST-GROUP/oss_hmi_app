import 'dart:async';
import 'dart:convert';

import 'package:get/get.dart';
import 'package:hmi_log/hmi_log.dart';
import 'package:roslibdart/roslibdart.dart';

import '../config/app_config.dart';
import '../data/lifecycle_data.dart';

typedef TopicFactory = Topic Function(Ros ros, String name, String type);

/// Wires the lfc_monitor UI to lifecycle_mgr via rosbridge.
///
/// Subscribes to:
///   - NotifyServiceState              (real-time state transitions; crash events)
///   - NotifyContainerState            (F013: container start/stop transitions)
///   - GetServiceStateResponse         (poll cycle; full snapshot)
///   - UpdateServiceListResponse       (registry confirms)
///   - LifecycleDiagReport             (periodic richer status)
///   - ctrl/{StartService,StopService,SetServiceMode,StartContainer,
///          StopContainer}Response     (F013: ctrl/* gate acks)
///
/// Publishes:
///   - GetServiceStateRequest          (poll triggered by [pollIntervalSec])
///   - ctrl/{StartService,StopService,SetServiceMode,StartContainer,
///          StopContainer}             (F013: user-initiated mutations go
///                                       through lifecycle_mgr's policy gate
///                                       rather than the actuator topics
///                                       directly)
///
/// State is exposed as Rx maps/lists so the view can rebuild via Obx().
class LifecycleCollector extends GetxController {
  LifecycleCollector({
    required this.cfg,
    required this.topicFactory,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  final AppConfig cfg;
  final TopicFactory topicFactory;
  final DateTime Function() _now;

  /// 이 시간 동안 아무 메시지도 받지 못하면 연결이 끊긴 것으로 본다.
  ///
  /// 왜 소켓 상태만으로는 부족한가: roslibdart 는 ping 을 쓰지 않아서, 케이블이 빠지거나
  /// 상대 보드가 꺼지면 TCP 가 끊김을 알아챌 때까지(수 분) `Status.connected` 로 남는다.
  /// 정상일 때 lifecycle_mgr 는 LifecycleDiagReport·NotifyContainerState 를 15 초마다,
  /// UpdateServiceListResponse 를 10 초마다 보낸다(223 실측 2026-12-10). 그 두 배를 넘겨 잡는다.
  static const Duration staleAfter = Duration(seconds: 35);

  // ─── Public observable state ────────────────────────────────────────────
  /// service_name → ServiceInfo (state, recovery, exit_code, containerName).
  final RxMap<String, ServiceInfo> services = <String, ServiceInfo>{}.obs;

  /// F013: container_name → ContainerInfo (state, exit_code, ...).
  /// Currently populated incrementally from NotifyContainerState arrivals.
  /// image/deploy_file/namespace stay blank until the inventory channel
  /// reaches us — see TODO at the subscription site.
  final RxMap<String, ContainerInfo> containers = <String, ContainerInfo>{}.obs;

  /// Newest-first ring of recent lifecycle events.
  final RxList<LifecycleEvent> events = <LifecycleEvent>[].obs;

  /// Echo of the last command's return code (per command kind).
  final RxnString lastError = RxnString();

  /// rosbridge 와 실제로 통신 중인가 — 소켓이 열려 있고 [staleAfter] 안에 메시지를 받았을 때만 true.
  /// false 인 동안 Start/Stop 같은 명령은 보내지 않는다(보낸 것처럼 보이면 안 된다).
  final RxBool connected = false.obs;

  /// 마지막으로 어떤 lifecycle 토픽이든 메시지를 받은 시각(바인딩 시각으로 시작).
  final Rxn<DateTime> lastReceivedAt = Rxn<DateTime>();

  /// Non-null when dds_bridge reports a bridged lifecycle topic has >1 distinct
  /// publisher — i.e. a duplicate core/adsw is on this DDS domain (the exact
  /// condition behind the autoware RUNNING↔NOT_RUNNING flapping). The view
  /// shows this as a warning banner. Cleared when the bridge reports it resolved.
  final RxnString multiSourceWarning = RxnString();
  final RxSet<String> _multiSourceTopics = <String>{}.obs;

  /// Q3: in-flight Start commands. The matching card's Start button shows a
  /// "처리중" spinner and is disabled to block duplicate taps — autoware Start
  /// can take up to ~30 s to reflect RUNNING (via the 30 s LifecycleDiagReport),
  /// during which an operator would otherwise re-tap and fire duplicate
  /// ctrl/Start commands. Cleared when the item reaches RUNNING (authoritative
  /// state), or by a timeout backstop so a failed/slow start never leaves the
  /// button permanently disabled.
  final RxSet<String> pendingContainers = <String>{}.obs;
  final RxSet<String> pendingServices = <String>{}.obs;
  // Stop-side pending (mirrors the Start sets): a Stop is in flight -> the
  // button shows the spinner + is disabled, cleared when the target reaches
  // STOPPED / NOT_RUNNING or the pending timeout fires.
  final RxSet<String> pendingStopContainers = <String>{}.obs;
  final RxSet<String> pendingStopServices = <String>{}.obs;
  final Map<String, Timer> _pendingTimers = {};
  static const Duration _pendingTimeout = Duration(seconds: 45);

  static const int _eventCapacity = 100;

  // ─── Internal subscriptions / publishers ────────────────────────────────
  Topic? _notifyStateSub;
  Topic? _notifyContainerStateSub;
  Topic? _getStateRespSub;
  Topic? _updateListRespSub;
  Topic? _diagReportSub;
  Topic? _bridgeSourceDiagSub;
  // F013: ctrl/* response subscriptions (one per command shape).
  Topic? _ctrlStartServiceRespSub;
  Topic? _ctrlStopServiceRespSub;
  Topic? _ctrlSetServiceModeRespSub;
  Topic? _ctrlStartContainerRespSub;
  Topic? _ctrlStopContainerRespSub;
  // F014 follow-up: recovery policy
  Topic? _ctrlSetRecoveryPolicyRespSub;

  Topic? _getStateReqPub;
  // F013: ctrl/* request publishers — replace direct Start/Stop/SetMode
  // publishers from the F012 baseline.  All mutations now route through
  // lifecycle_mgr's policy gate.
  Topic? _ctrlStartServiceReqPub;
  Topic? _ctrlStopServiceReqPub;
  Topic? _ctrlSetServiceModeReqPub;
  Topic? _ctrlStartContainerReqPub;
  Topic? _ctrlStopContainerReqPub;
  // F014 follow-up
  Topic? _ctrlSetRecoveryPolicyReqPub;

  /// 로그 태그 — 런처 안에서는 여러 앱 로그가 한 곳에 모이므로 앱을 구분한다.
  static const String logTag = 'lfc';

  Timer? _rosWatchdog;
  Timer? _pollTimer;
  final List<Worker> _logWorkers = [];
  Ros? _boundRos;
  StreamSubscription<Status>? _boundStatusSub;

  @override
  void onInit() {
    super.onInit();
    // 화면 배너에 뜨는 오류와 연결 상태 변화를 로그에도 남긴다 — 배너는 닫으면 사라진다.
    _logWorkers.add(ever<String?>(lastError, (msg) {
      if (msg != null) HmiLog.w(logTag, msg);
    }));
    _logWorkers.add(ever<bool>(connected, (isUp) {
      if (isUp) {
        HmiLog.i(logTag, 'rosbridge link OK');
      } else {
        HmiLog.w(logTag, 'rosbridge link lost (last received ${lastReceivedAt.value ?? '-'})');
      }
    }));
    _rosWatchdog = Timer.periodic(const Duration(milliseconds: 500), (_) {
      refreshConnection();
      if (!Get.isRegistered<Ros>()) return;
      final r = Get.find<Ros>();
      if (identical(r, _boundRos) && _boundRos != null) return;
      _bind(r);
    });

    // cfg.knownServices seed deliberately dropped: the UI only shows
    // services adsw_manager has registered (i.e. those carrying a
    // container_name in LifecycleDiagReport).  Pre-seeded ghost entries
    // would never match a container and clutter the panel.
  }

  @override
  void onClose() {
    _pollTimer?.cancel();
    _rosWatchdog?.cancel();
    _boundStatusSub?.cancel();
    for (final w in _logWorkers) {
      w.dispose();
    }
    for (final t in _pendingTimers.values) {
      t.cancel();
    }
    _pendingTimers.clear();
    super.onClose();
  }

  /// [connected] 를 소켓 상태와 마지막 수신 시각으로 다시 계산한다. watchdog 이 500 ms 마다 부른다.
  void refreshConnection() {
    final r = _boundRos;
    final last = lastReceivedAt.value;
    final isLive = r != null &&
        r.status == Status.connected &&
        last != null &&
        _now().difference(last) < staleAfter;
    if (connected.value != isLive) connected.value = isLive;
  }

  void _markReceived() {
    lastReceivedAt.value = _now();
  }

  /// 구독 핸들러를 감싸 메시지가 올 때마다 수신 시각을 갱신한다.
  Future<void> _subscribe(Topic? t, Future<void> Function(Map<String, dynamic>) handler) {
    return t!.subscribe((m) async {
      _markReceived();
      refreshConnection();
      await handler(m);
    });
  }

  Future<void> _bind(Ros r) async {
    // 재접속(런처가 새 Ros 로 교체)이면 진행 중이던 재전송을 취소한다. 재전송 타이머는 옛 Ros 의
    // Topic 을 들고 있어서, 새 연결이 살아 있어도 닫힌 소켓으로 보내고 보낸 것처럼 기록된다.
    // 끊기기 전 명령을 재접속 뒤 자동으로 다시 보내지도 않는다 — pending 은 타임아웃으로 풀린다.
    for (final key in _pendingTimers.keys.where((k) => k.contains(':resend')).toList()) {
      _pendingTimers.remove(key)?.cancel();
    }
    _boundRos = r;
    // 바인딩 시점을 첫 수신으로 친다 — 첫 주기 메시지(최대 15 초)를 기다리는 동안
    // 끊김으로 보이지 않게. 그 뒤로 [staleAfter] 안에 아무것도 오지 않으면 끊김이 된다.
    _markReceived();
    await _boundStatusSub?.cancel();
    _boundStatusSub = r.statusStream.listen((_) => refreshConnection());
    refreshConnection();

    // ── Subscribe (lifecycle_mgr / adsw_manager → us) ─────────────────────
    _notifyStateSub          = topicFactory(r, LifecycleTopics.notifyServiceState,    LifecycleTypes.notifyServiceState);
    _notifyContainerStateSub = topicFactory(r, LifecycleTopics.notifyContainerState,  LifecycleTypes.notifyContainerState);
    _getStateRespSub         = topicFactory(r, LifecycleTopics.getStateResponse,      LifecycleTypes.getStateResponse);
    _updateListRespSub       = topicFactory(r, LifecycleTopics.updateListResponse,    LifecycleTypes.updateListResponse);
    _diagReportSub           = topicFactory(r, LifecycleTopics.diagReport,            LifecycleTypes.diagReport);
    _bridgeSourceDiagSub     = topicFactory(r, LifecycleTopics.bridgeSourceDiag,      LifecycleTypes.stdString);

    // F013: ctrl/* response acks. All five payloads share CtrlResponse, so
    // the dart-side handler is just a `kind → label` switch.
    _ctrlStartServiceRespSub    = topicFactory(r, LifecycleTopics.ctrlStartServiceResp,    LifecycleTypes.ctrlResponse);
    _ctrlStopServiceRespSub     = topicFactory(r, LifecycleTopics.ctrlStopServiceResp,     LifecycleTypes.ctrlResponse);
    _ctrlSetServiceModeRespSub  = topicFactory(r, LifecycleTopics.ctrlSetServiceModeResp,  LifecycleTypes.ctrlResponse);
    _ctrlStartContainerRespSub  = topicFactory(r, LifecycleTopics.ctrlStartContainerResp,  LifecycleTypes.ctrlResponse);
    _ctrlStopContainerRespSub   = topicFactory(r, LifecycleTopics.ctrlStopContainerResp,   LifecycleTypes.ctrlResponse);
    _ctrlSetRecoveryPolicyRespSub = topicFactory(r, LifecycleTopics.ctrlSetRecoveryPolicyResp, LifecycleTypes.ctrlResponse);

    await _subscribe(_notifyStateSub, _onNotifyServiceState);
    await _subscribe(_notifyContainerStateSub, _onNotifyContainerState);
    await _subscribe(_getStateRespSub, _onGetStateResponse);
    await _subscribe(_updateListRespSub, _onUpdateListResponse);
    await _subscribe(_diagReportSub, _onDiagReport);
    await _subscribe(_bridgeSourceDiagSub, _onBridgeSourceDiag);
    await _subscribe(_ctrlStartServiceRespSub, 
        (m) async => _onCommandResponse(LifecycleEventKind.ctrlStartServiceResponse, m));
    await _subscribe(_ctrlStopServiceRespSub, 
        (m) async => _onCommandResponse(LifecycleEventKind.ctrlStopServiceResponse, m));
    await _subscribe(_ctrlSetServiceModeRespSub, 
        (m) async => _onCommandResponse(LifecycleEventKind.ctrlSetServiceModeResponse, m));
    await _subscribe(_ctrlStartContainerRespSub, 
        (m) async => _onCommandResponse(LifecycleEventKind.ctrlStartContainerResponse, m));
    await _subscribe(_ctrlStopContainerRespSub, 
        (m) async => _onCommandResponse(LifecycleEventKind.ctrlStopContainerResponse, m));
    await _subscribe(_ctrlSetRecoveryPolicyRespSub, 
        (m) async => _onCommandResponse(LifecycleEventKind.ctrlSetRecoveryPolicyResponse, m));

    // ── Publish (us → lifecycle_mgr) ──────────────────────────────────────
    _getStateReqPub          = topicFactory(r, LifecycleTopics.getStateRequest,         LifecycleTypes.getStateRequest);
    _ctrlStartServiceReqPub  = topicFactory(r, LifecycleTopics.ctrlStartServiceReq,     LifecycleTypes.ctrlStartServiceReq);
    _ctrlStopServiceReqPub   = topicFactory(r, LifecycleTopics.ctrlStopServiceReq,      LifecycleTypes.ctrlStopServiceReq);
    _ctrlSetServiceModeReqPub= topicFactory(r, LifecycleTopics.ctrlSetServiceModeReq,   LifecycleTypes.ctrlSetServiceModeReq);
    _ctrlStartContainerReqPub= topicFactory(r, LifecycleTopics.ctrlStartContainerReq,   LifecycleTypes.ctrlStartContainerReq);
    _ctrlStopContainerReqPub = topicFactory(r, LifecycleTopics.ctrlStopContainerReq,    LifecycleTypes.ctrlStopContainerReq);
    _ctrlSetRecoveryPolicyReqPub = topicFactory(r, LifecycleTopics.ctrlSetRecoveryPolicyReq, LifecycleTypes.ctrlSetRecoveryPolicyReq);
    try { await _getStateReqPub?.advertise();             } catch (_) {}
    try { await _ctrlStartServiceReqPub?.advertise();     } catch (_) {}
    try { await _ctrlStopServiceReqPub?.advertise();      } catch (_) {}
    try { await _ctrlSetServiceModeReqPub?.advertise();   } catch (_) {}
    try { await _ctrlStartContainerReqPub?.advertise();   } catch (_) {}
    try { await _ctrlStopContainerReqPub?.advertise();    } catch (_) {}
    try { await _ctrlSetRecoveryPolicyReqPub?.advertise();} catch (_) {}

    // Kick off the poll timer
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(
      Duration(seconds: cfg.pollIntervalSec.clamp(1, 60)),
      (_) => pollAllServices(),
    );
    // One eager poll so the UI populates fast.
    pollAllServices();
  }

  // ─── Subscribers ────────────────────────────────────────────────────────
  Future<void> _onNotifyServiceState(Map<String, dynamic> msg) async {
    final list = (msg['service_list'] as List?)?.cast<dynamic>() ?? const [];
    final states = (msg['service_state_list'] as List?)?.cast<dynamic>() ?? const [];
    final n = list.length < states.length ? list.length : states.length;
    for (int i = 0; i < n; i++) {
      final name = list[i].toString();
      final newState = ServiceState.fromInt((states[i] as num?)?.toInt());
      final info = services[name] ?? ServiceInfo(name: name);
      final prevState = info.state;
      info.state = newState;
      info.lastChangedAt = DateTime.now();
      services[name] = info;
      if (prevState != newState) {
        _pushEvent(LifecycleEvent(
          timestamp: DateTime.now(),
          serviceName: name,
          from: prevState,
          to: newState,
          source: EventSource.notified,
          details: _serviceDetails(info),
        ));
      }
    }
    services.refresh();
  }

  Future<void> _onGetStateResponse(Map<String, dynamic> msg) async {
    // Intentionally ignored.
    //
    // GetServiceStateResponse arrives over rosbridge via dds_bridge, which
    // forwards every raw-topic sample it sees. A stray publisher writing
    // NOT_RUNNING to mmf/lifecyclemgr/GetServiceStateResponse on the same
    // DDS domain therefore reaches the UI and makes the service state
    // visibly oscillate between RUNNING and NOT_RUNNING even when
    // adsw_manager is steadily reporting RUNNING. dds_bridge's per-listener
    // trust-on-first-use guard can race-lose to that phantom and pin the
    // wrong publisher on this topic, so we don't trust this stream here.
    //
    // The two remaining sources are sufficient and authoritative:
    //   - NotifyServiceState: state-change events from adsw_manager, fast.
    //   - LifecycleDiagReport: periodic snapshot from lifecycle_mgr (which
    //     applies its own sender-GID guard before relaying state into the
    //     report), accurate.
    // Both flow through dds_bridge as well but their phantom incidence is
    // low to none in practice; if either starts oscillating, apply the
    // same fix there.
  }

  // F013: NotifyContainerState arrives whenever ContainerHealthMonitor sees
  // a container transition. Payload is parallel arrays
  // {container_list, container_state_list, exit_code_list}, same shape as
  // NotifyServiceState but for the container surface.
  Future<void> _onNotifyContainerState(Map<String, dynamic> msg) async {
    final list   = (msg['container_list']       as List?)?.cast<dynamic>() ?? const [];
    final states = (msg['container_state_list'] as List?)?.cast<dynamic>() ?? const [];
    final exits  = (msg['exit_code_list']       as List?)?.cast<dynamic>() ?? const [];
    final n = list.length < states.length ? list.length : states.length;
    for (int i = 0; i < n; i++) {
      final name = list[i].toString();
      final newState = ContainerState.fromInt((states[i] as num?)?.toInt());
      final info = containers[name] ?? ContainerInfo(name: name);
      final prevState = info.state;
      info.state = newState;
      info.exitCode = (i < exits.length) ? (exits[i] as num?)?.toInt() : info.exitCode;
      info.lastChangedAt = DateTime.now();
      containers[name] = info;
      if (newState == ContainerState.running) {
        _endPending(pendingContainers, 'c', name); // Start pending: clear on RUNNING
      }
      if (newState == ContainerState.stopped) {
        _endPending(pendingStopContainers, 'cs', name); // Stop pending: clear on STOPPED
      }
      if (prevState != newState) {
        _pushEvent(LifecycleEvent(
          timestamp: DateTime.now(),
          serviceName: name,           // overloaded — could split to a dedicated
                                       // `target` field; keep tight for now.
          from: ServiceState.unknown,  // container state ≠ service state; use
                                       // unknown sentinels in the legacy field.
          to: ServiceState.unknown,
          kind: LifecycleEventKind.containerStateChange,
          detail: '${prevState.label} → ${newState.label}',
          source: EventSource.notified,
          details: _containerDetails(info),
        ));
      }
    }
    containers.refresh();
  }

  /// 직전에 남긴 update list 이벤트의 결과·개수. 같으면 다시 남기지 않는다.
  String? _lastUpdateListSignature;

  Future<void> _onUpdateListResponse(Map<String, dynamic> msg) async {
    final ret = (msg['ret_code'] as num?)?.toInt() ?? -1;
    // MMF 는 이 응답을 10 초마다 보낸다. 매번 남기면 최근 100 개뿐인 Events 를 금세 밀어내고
    // 로그도 10 초마다 쌓이므로, 결과나 알고 있는 서비스·컨테이너 목록이 바뀔 때만 남긴다.
    final knownServices = _countWithNames(services.keys);
    final knownContainers = _countWithNames(containers.keys);
    final signature = '$ret/$knownServices/$knownContainers';
    if (signature == _lastUpdateListSignature) return;
    _lastUpdateListSignature = signature;
    _pushEvent(LifecycleEvent(
      timestamp: DateTime.now(),
      serviceName: '(registry)',
      from: ServiceState.unknown,
      to: ServiceState.unknown,
      kind: LifecycleEventKind.updateList,
      detail: ret == 0 ? 'SUCCESS' : 'ret=$ret',
      source: EventSource.reported,
      details: {
        'result': ret == 0 ? 'SUCCESS' : 'FAILED (ret=$ret)',
        'known services': knownServices,
        'known containers': knownContainers,
      },
    ));
  }

  /// `3 (a, b, c)` — 개수와 이름(정렬)을 함께 보여 준다. 비어 있으면 `0`.
  static String _countWithNames(Iterable<String> names) {
    final sorted = names.toList()..sort();
    return sorted.isEmpty ? '0' : '${sorted.length} (${sorted.join(', ')})';
  }

  Future<void> _onCommandResponse(LifecycleEventKind kind, Map<String, dynamic> msg) async {
    final ret = (msg['ret_code'] as num?)?.toInt() ?? -1;
    // 대상 이름은 응답에 없다 — 우리가 보낸 요청과 짝지어 되찾는다.
    // 짝이 없으면 우리 요청이 아니다(외부 발신자/유령 참가자) → 그 사실을 표시.
    final request = _takeCtrlRequest(kind);
    final target = request?.target;
    final unsolicited = request == null;
    final now = DateTime.now();
    _pushEvent(LifecycleEvent(
      timestamp: now,
      serviceName: target ?? '(unsolicited)',
      from: ServiceState.unknown,
      to: ServiceState.unknown,
      kind: kind,
      detail: ret == 0
          ? 'SUCCESS'
          : unsolicited
              ? 'FAILED (ret=$ret) — not requested by this monitor'
              : 'FAILED (ret=$ret)',
      source: EventSource.responded,
      details: {
        'result': ret == 0 ? 'SUCCESS' : 'FAILED (ret=$ret)',
        if (request != null) ...{
          'latency': '${now.difference(request.sentAt).inMilliseconds} ms',
          'attempt': '${request.attempt}',
          if (request.value != null) 'value': request.value!,
        },
        if (unsolicited)
          'note': 'no matching request from this monitor — '
              'another publisher on the DDS domain may have sent it',
        // CtrlResponse 는 ret_code(SUCCESS/FAILED) 한 필드뿐이라 실패 이유를 알 수 없다.
        if (ret != 0) 'reason': 'not reported by MMF (CtrlResponse has ret_code only)',
      },
    ));
    // 우리가 요청하지 않은 실패는 조작 결과가 아니므로 배너를 덮어쓰지 않는다.
    // (도메인을 공유하는 다른 발신자의 응답이 화면 상단 오류를 계속 점유하던 문제)
    if (ret != 0 && !unsolicited) {
      lastError.value = '${kind.name}($target): ret=$ret';
    }
  }

  /// dds_bridge multi-source diagnostic (std_msgs/String).
  /// msg = {data: '{"topic":"...","publishers":N,"multi":true|false}'}.
  /// Tracks which bridged topics currently have duplicate publishers and
  /// composes a single warning banner string (or null when all clear).
  Future<void> _onBridgeSourceDiag(Map<String, dynamic> msg) async {
    final raw = msg['data'];
    if (raw is! String || raw.isEmpty) return;
    Map<String, dynamic> d;
    try {
      d = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return; // malformed — ignore
    }
    final topic = (d['topic'] as String?) ?? 'lifecycle';
    final multi = d['multi'] == true;
    final publishers = d['publishers'];

    if (multi) {
      _multiSourceTopics.add(topic);
    } else {
      _multiSourceTopics.remove(topic);
    }

    if (_multiSourceTopics.isEmpty) {
      multiSourceWarning.value = null;
    } else {
      final n = (publishers is int) ? publishers : _multiSourceTopics.length + 1;
      multiSourceWarning.value =
          '⚠ 같은 DDS domain 에 발행자 $n개 감지 — core/adsw 가 중복 실행 중일 수 있습니다 '
          '(${_multiSourceTopics.join(", ")}). 서비스 상태가 실제와 다르게 보일 수 있음.';
    }
  }

  Future<void> _onDiagReport(Map<String, dynamic> msg) async {
    final list = (msg['service_list'] as List?) ?? const [];
    for (final entry in list) {
      if (entry is! Map) continue;
      final name = (entry['name'] ?? entry['service_name'] ?? '').toString();
      if (name.isEmpty) continue;
      final info = services[name] ?? ServiceInfo(name: name);
      final prevState = info.state;
      // service_state matches the IDL field name; legacy `state` retained
      // as a fallback in case the bridge sends a flattened payload.
      final stateInt =
          (entry['service_state'] as num?)?.toInt() ?? (entry['state'] as num?)?.toInt();
      if (stateInt != null) info.state = ServiceState.fromInt(stateInt);
      final recovery = entry['recovery_policy'];
      if (recovery is num) info.recoveryPolicy = _recoveryLabel(recovery.toInt());
      final ec = entry['exit_code'];
      if (ec is num) info.exitCode = ec.toInt();
      // F013/F014 follow-up: ServiceStatus now carries container_name from
      // lifecycle_mgr, so the ServicesPanel filter against a selected
      // container actually has something to match against.
      final cn = entry['container_name'];
      if (cn is String) info.containerName = cn;
      if (info.state == ServiceState.running) {
        _endPending(pendingServices, 's', name); // Start pending: clear on RUNNING
      }
      if (info.state == ServiceState.notRunning) {
        _endPending(pendingStopServices, 'ss', name); // Stop pending: clear on NOT_RUNNING
      }
      services[name] = info;
      // NotifyServiceState 는 rosbridge 를 거치며 자주 빠진다 — 주기 보고로만 알게 된
      // 변화도 Events 에 남긴다. 처음 보는 서비스(unknown)는 등록일 뿐이라 남기지 않는다.
      if (prevState != ServiceState.unknown && prevState != info.state) {
        info.lastChangedAt = DateTime.now();
        _pushEvent(LifecycleEvent(
          timestamp: DateTime.now(),
          serviceName: name,
          from: prevState,
          to: info.state,
          source: EventSource.reported,
          details: _serviceDetails(info),
        ));
      }
    }
    services.refresh();
  }

  /// 서비스 이벤트의 펼친 상세 — 소속 컨테이너·모드·복구 정책·종료 코드.
  static Map<String, String> _serviceDetails(ServiceInfo info) => {
        'container': info.containerName.isEmpty ? '(none)' : info.containerName,
        'mode': info.mode.label,
        if (info.recoveryPolicy.isNotEmpty) 'recovery': info.recoveryPolicy,
        if (visibleExitCode(info.exitCode) != null)
          'exit code': describeExitCode(info.exitCode!),
      };

  /// 컨테이너 이벤트의 펼친 상세 — 종류·종료 코드·이미지.
  static Map<String, String> _containerDetails(ContainerInfo info) => {
        'type': info.type.label,
        // 왼쪽 패널과 같은 규칙 — -1(모름)·0(정상 실행 중 고정값)은 숨긴다.
        if (visibleExitCode(info.exitCode) != null)
          'exit code': describeExitCode(info.exitCode!),
        if (info.image.isNotEmpty) 'image': info.image,
      };

  static String _recoveryLabel(int v) {
    // IDL declaration order:
    // R_DEFAULT, ALWAYS, ON_FAILURE, ON_SUCCESS, ON_NOT_RESPONDING, MANUAL
    const names = [
      'DEFAULT', 'ALWAYS', 'ON_FAILURE', 'ON_SUCCESS', 'ON_NOT_RESPONDING', 'MANUAL'
    ];
    return (v >= 0 && v < names.length) ? names[v] : 'UNKNOWN($v)';
  }

  void _pushEvent(LifecycleEvent e) {
    // Events 는 최근 [_eventCapacity] 개만 메모리에 두고 재시작하면 사라진다 —
    // 같은 내용을 공용 로그(로그 창·파일)에도 남겨 나중에 추적할 수 있게 한다.
    HmiLog.log(e.isFailure ? LogLevel.warn : LogLevel.info, logTag, e.toLogLine());
    events.insert(0, e);
    if (events.length > _eventCapacity) {
      events.removeRange(_eventCapacity, events.length);
    }
  }

  // Q3: pending-set helpers — mark a Start in-flight (button → 처리중 + disabled,
  // blocks duplicate taps) with a timeout backstop; clear when RUNNING arrives.
  void _beginPending(RxSet<String> set, String kind, String name) {
    _pendingTimers.remove('$kind:$name')?.cancel();
    set.add(name); // RxSet.add notifies Obx
    _pendingTimers['$kind:$name'] = Timer(_pendingTimeout, () {
      _pendingTimers.remove('$kind:$name');
      set.remove(name);
    });
  }

  void _endPending(RxSet<String> set, String kind, String name) {
    if (!set.remove(name)) return; // not pending → nothing to do
    _pendingTimers.remove('$kind:$name')?.cancel();
    for (final d in _resendAfter) {
      _pendingTimers.remove('$kind:$name:resend${d.inSeconds}')?.cancel();
    }
  }

  // Start/Stop 요청을 보낸 뒤 [_resendAfter] 시점에도 아직 처리 중(pending)이면 같은 요청을 다시 보낸다.
  //
  // 왜: 런처가 막 (재)시작해 rosbridge 에 토픽을 advertise 한 직후의 첫 요청은 rosbridge 의 새
  // publisher 와 dds_bridge reader 의 DDS 매칭이 끝나기 전이라 **조용히 사라진다**(VOLATILE —
  // 63/151 실측 2026-10-28: Stop 3번 중 첫 번째가 bridge 에 닿지 않았다). 응답(CtrlResponse)에는
  // 대상 이름이 없어 "그 요청이 처리됐는가" 를 직접 알 수 없으므로, 상태 변화로 pending 이 풀리지
  // 않은 경우에만 다시 보낸다. Start/Stop 은 멱등이라 중복 수신은 무해하다(adsw_manager).
  // 간격: 런처 재시작 직후 매칭이 약 15 초 걸린 실측(151 2026-10-28 — 3·8 초 재전송까지 모두 유실)이
  // 있어 25 초까지 늘렸다. pending 상한(_pendingTimeout 45 초) 안에서 끝난다.
  static const List<Duration> _resendAfter = [
    Duration(seconds: 3), Duration(seconds: 8), Duration(seconds: 15), Duration(seconds: 25),
  ];

  void _publishUntilSettled(Topic? t, String label, Map<String, dynamic> payload,
      RxSet<String> pending, String kind, String name) {
    _publish(t, label, payload);
    for (final (i, d) in _resendAfter.indexed) {
      final key = '$kind:$name:resend${d.inSeconds}';
      _pendingTimers.remove(key)?.cancel();
      _pendingTimers[key] = Timer(d, () {
        _pendingTimers.remove(key);
        if (!pending.contains(name)) return; // 이미 반영됐다
        _logCall('$label.resend', '$name (+${d.inSeconds}s, still pending)');
        _publish(t, label, payload, attempt: i + 2);
      });
    }
  }

  // ─── Public command API ─────────────────────────────────────────────────
  /// Polls every known service. Empty `is_all_service=false` + names list, so
  /// lifecycle_mgr returns a snapshot tailored to our tracked set.
  void pollAllServices() {
    if (_getStateReqPub == null) return;
    final names = services.keys.toList(growable: false);
    if (names.isEmpty) return;
    try {
      _getStateReqPub!.publish({
        'mw_type': MwType.ros2.value,
        'service_list': names,
        'is_all_service': false,
      });
    } catch (e) {
      lastError.value = 'poll failed: $e';
    }
  }

  // F013: all mutation commands route through ctrl/* so lifecycle_mgr can
  // policy-gate (e.g. reject if a service is in OTA_MODE). The actuator
  // topic shape (with mw_type / is_group) is no longer used from here —
  // lifecycle_mgr's StateManager re-derives those from its registry.

  void startService(String name) {
    // F014 follow-up instrumentation: log every call site so we can
    // tell whether a real button click is fired or some Flutter
    // re-render path is re-invoking us.  Stack trace cut short so the
    // operator-visible logs stay readable.
    _logCall('startService', name);
    if (!_ensureConnected('startService', name)) return;

    // Client-side guard: a service can't run without its hosting container.
    // If the service is mapped to a container that is NOT running, refuse the
    // Start here (return early) and tell the operator to start the container
    // first — instead of firing ctrl/StartService + optimistically flipping to
    // INITIALIZING only for the server (adsw) to gate it. The server still
    // gates as a backstop; this is immediate UX feedback + avoids a bogus
    // optimistic state flip. Unknown container (not yet in the map) → allow,
    // so we never over-block on a stale/absent state.
    final containerName = services[name]?.containerName ?? '';
    if (containerName.isNotEmpty) {
      final ci = containers[containerName];
      if (ci != null && ci.state != ContainerState.running) {
        final msg = "Cannot start '$name' — container '$containerName' is not "
            "running. Start the container first.";
        lastError.value = msg;
        _logCall('startService.blocked',
            "$name: container '$containerName' not running (${ci.state.label})");
        _pushEvent(LifecycleEvent(
          timestamp: DateTime.now(),
          serviceName: name,
          from: ServiceState.unknown,
          to: ServiceState.unknown,
          kind: LifecycleEventKind.ctrlStartServiceResponse,
          detail: "BLOCKED — container '$containerName' not running; "
              "start the container first",
          source: EventSource.blocked,
          details: {
            'reason': "container '$containerName' is ${ci.state.label}",
            'container': containerName,
          },
        ));
        return;
      }
    }

    // Optimistic UI update — paint INITIALIZING immediately, push an
    // Events row so the operator sees their click landed, then the real
    // NotifyServiceState / next DiagReport overwrites with the confirmed
    // state (RUNNING on success, back to NOT_RUNNING on failure). Without
    // this the badge would stay at NOT_RUNNING until the next
    // LifecycleDiagReport (~30 s) because we deliberately ignore
    // GetServiceStateResponse to dodge phantom samples and
    // NotifyServiceState's bridged delivery is currently unreliable.
    // Q3: block duplicate taps while a start is already in flight.
    if (pendingServices.contains(name)) {
      _logCall('startService.ignored', '$name already pending (processing)');
      return;
    }
    _beginPending(pendingServices, 's', name); // button → 처리중 (RUNNING/timeout 시 해제)
    _optimisticServiceState(name, ServiceState.initializing);
    _publishUntilSettled(_ctrlStartServiceReqPub, 'ctrlStartService', {
      'service_list': [name],
    }, pendingServices, 's', name);
  }

  void stopService(String name) {
    _logCall('stopService', name);
    if (!_ensureConnected('stopService', name)) return;
    // Block duplicate taps while a stop is already in flight (mirror of Start).
    if (pendingStopServices.contains(name)) {
      _logCall('stopService.ignored', '$name already pending (processing)');
      return;
    }
    _beginPending(pendingStopServices, 'ss', name); // button -> spinner; cleared on NOT_RUNNING/timeout
    // Same optimistic flip as startService — see commentary there.
    _optimisticServiceState(name, ServiceState.notRunning);
    _publishUntilSettled(_ctrlStopServiceReqPub, 'ctrlStopService', {
      'service_list': [name],
    }, pendingStopServices, 'ss', name);
  }

  // Repaint the local ServiceInfo + push an Events row so the operator
  // sees the click registered. The next authoritative source
  // (NotifyServiceState if it arrives, otherwise DiagReport) corrects any
  // divergence — if the actuator rejected the change, the badge will flip
  // back and a second Events row will follow.
  void _optimisticServiceState(String name, ServiceState newState) {
    final info = services[name];
    if (info == null) return;
    final prevState = info.state;
    if (prevState == newState) return;
    info.state = newState;
    info.lastChangedAt = DateTime.now();
    services[name] = info;
    services.refresh();
    _pushEvent(LifecycleEvent(
      timestamp: DateTime.now(),
      serviceName: name,
      from: prevState,
      to: newState,
      source: EventSource.requested,
      details: _serviceDetails(info),
    ));
  }

  // Container-side mirror of _optimisticServiceState. Repaint the local
  // ContainerInfo to STOPPED + push an Events row the instant the Stop tap
  // fires, instead of waiting for the authoritative NotifyContainerState —
  // which trails docker stop's grace period + the health poll + aggregation.
  // The next authoritative report corrects any divergence: if the container
  // failed to stop it flips back to running and a second Events row follows.
  void _optimisticContainerState(String name, ContainerState newState) {
    final info = containers[name];
    if (info == null) return;
    final prevState = info.state;
    if (prevState == newState) return;
    info.state = newState;
    info.lastChangedAt = DateTime.now();
    containers[name] = info;
    containers.refresh();
    _pushEvent(LifecycleEvent(
      timestamp: DateTime.now(),
      serviceName: name,
      from: ServiceState.unknown,
      to: ServiceState.unknown,
      kind: LifecycleEventKind.containerStateChange,
      detail: '${prevState.label} → ${newState.label}',
      source: EventSource.requested,
      details: _containerDetails(info),
    ));
  }

  void _logCall(String label, String arg) {
    final stack = StackTrace.current.toString().split('\n');
    // Skip frames 0-1 (this helper + the caller itself); keep next 4
    // so we see the click handler (or whatever invoked it).
    final relevant = stack.skip(2).take(4).join('\n  ');
    // 막히거나 무시된 명령은 사용자가 누른 게 전달되지 않은 것이므로 경고로 남긴다.
    final isRefused = label.endsWith('.blocked') || label.endsWith('.ignored');
    HmiLog.log(isRefused ? LogLevel.warn : LogLevel.info, logTag,
        '$label($arg) caller:\n  $relevant');
  }

  void setServiceMode(String name, ServiceMode mode) {
    _logCall('setServiceMode', '$name:${mode.label}');
    if (!_ensureConnected('setServiceMode', name)) return;
    _publish(_ctrlSetServiceModeReqPub, 'ctrlSetServiceMode', {
      'service_list': [name],
      'service_mode': mode.value,
    });
  }

  /// Apply [mode] to every currently-registered service in a single
  /// ctrl/SetServiceMode publish. Used by the Settings dialog's global
  /// NORMAL/OTA toggle so an operator can flip the whole vehicle to OTA
  /// mode without touching each service individually.
  void setAllServicesMode(ServiceMode mode) {
    _logCall('setAllServicesMode', mode.label);
    if (!_ensureConnected('setAllServicesMode', 'all')) return;
    final names = services.keys.toList(growable: false);
    if (names.isEmpty) {
      lastError.value = 'no registered services to apply mode to';
      return;
    }
    _publish(_ctrlSetServiceModeReqPub, 'ctrlSetServiceMode(all)', {
      'service_list': names,
      'service_mode': mode.value,
    });
  }

  // F013: container-level commands. Container is identified by name only;
  // lifecycle_mgr's StateManager looks the type up in its registry to know
  // which docker / docker-compose / k3s op to issue via adsw_manager.
  void startContainer(String name) {
    _logCall('startContainer', name);
    if (!_ensureConnected('startContainer', name)) return;
    // Q3: block duplicate taps while a start is already in flight.
    if (pendingContainers.contains(name)) {
      _logCall('startContainer.ignored', '$name already pending (processing)');
      return;
    }
    _beginPending(pendingContainers, 'c', name); // button → 처리중 (RUNNING/timeout 시 해제)
    _publishUntilSettled(_ctrlStartContainerReqPub, 'ctrlStartContainer', {
      'container_list': [name],
    }, pendingContainers, 'c', name);
  }

  void stopContainer(String name) {
    _logCall('stopContainer', name);
    if (!_ensureConnected('stopContainer', name)) return;
    // Block duplicate taps while a stop is already in flight (mirror of Start).
    if (pendingStopContainers.contains(name)) {
      _logCall('stopContainer.ignored', '$name already pending (processing)');
      return;
    }
    _beginPending(pendingStopContainers, 'cs', name); // button -> spinner; cleared on STOPPED/timeout
    // Same optimistic flip as stopService — paint STOPPED now so the badge
    // reacts on tap; the authoritative NotifyContainerState corrects it if the
    // stop was rejected or failed.
    _optimisticContainerState(name, ContainerState.stopped);
    _publishUntilSettled(_ctrlStopContainerReqPub, 'ctrlStopContainer', {
      'container_list': [name],
    }, pendingStopContainers, 'cs', name);
  }

  /// F014 follow-up: change a single service's recovery policy.
  /// lifecycle_mgr policy-gates + forwards to adsw_manager which
  /// persists to saved-service-list.yaml.
  void setServiceRecoveryPolicy(String name, RecoveryPolicy policy) {
    _logCall('setServiceRecoveryPolicy', '$name:${policy.label}');
    if (!_ensureConnected('setServiceRecoveryPolicy', name)) return;
    // Optimistic update: paint the new policy onto the local ServiceInfo
    // immediately so the dropdown reflects the choice without waiting for
    // the ~30s LifecycleDiagReport heartbeat. If the actuator rejects the
    // change (CtrlResponse.ret_code != 0), _onCommandResponse surfaces
    // lastError and the next DiagReport overwrites this back to the
    // server-side truth.
    final info = services[name];
    if (info != null) {
      info.recoveryPolicy = policy.label;
      services[name] = info;
      services.refresh();
    }
    _publish(_ctrlSetRecoveryPolicyReqPub, 'ctrlSetRecoveryPolicy', {
      'service_list': [name],
      'recovery_policy': policy.value,
    });
  }

  /// 연결이 끊긴 상태면 명령을 보내지 않고 이유를 [lastError] 에 남긴다.
  ///
  /// 왜 미리 막는가: 끊긴 소켓으로도 publish 는 예외 없이 끝나고, Start/Stop 은 응답 전에 화면을
  /// 먼저 바꾸므로(낙관적 갱신) 운영자에게는 명령이 먹힌 것처럼 보였다.
  bool _ensureConnected(String label, String target) {
    refreshConnection();
    if (connected.value) return true;
    lastError.value = "Could not send $label for '$target' — rosbridge is disconnected.";
    _logCall('$label.blocked', '$target (disconnected)');
    final kind = _commandKind[label];
    if (kind != null) {
      _pushEvent(LifecycleEvent(
        timestamp: DateTime.now(),
        serviceName: target,
        from: ServiceState.unknown,
        to: ServiceState.unknown,
        kind: kind,
        detail: 'BLOCKED — rosbridge disconnected',
        source: EventSource.blocked,
        details: {
          'reason': 'rosbridge disconnected',
          if (lastReceivedAt.value != null)
            'last received': lastReceivedAt.value!.toIso8601String(),
        },
      ));
    }
    return false;
  }

  /// 공개 명령 이름 → 그 명령의 Events 종류 (막혔을 때 같은 종류 줄로 남긴다).
  static const Map<String, LifecycleEventKind> _commandKind = {
    'startService': LifecycleEventKind.ctrlStartServiceResponse,
    'stopService': LifecycleEventKind.ctrlStopServiceResponse,
    'setServiceMode': LifecycleEventKind.ctrlSetServiceModeResponse,
    'setAllServicesMode': LifecycleEventKind.ctrlSetServiceModeResponse,
    'startContainer': LifecycleEventKind.ctrlStartContainerResponse,
    'stopContainer': LifecycleEventKind.ctrlStopContainerResponse,
    'setServiceRecoveryPolicy': LifecycleEventKind.ctrlSetRecoveryPolicyResponse,
  };

  void _publish(Topic? t, String label, Map<String, dynamic> payload,
      {int attempt = 1}) {
    if (t == null || !connected.value) {
      lastError.value = 'Could not send $label — rosbridge is disconnected.';
      return;
    }
    try {
      t.publish(payload);
      _recordCtrlRequest(label, payload, attempt);
    } catch (e) {
      lastError.value = '$label failed: $e';
    }
  }

  // ─── ctrl request ↔ response 상관관계 ──────────────────────────────────
  //
  // `CtrlResponse` 는 `ret_code` **한 필드뿐**이다 (idl/dds/lifecycle/
  // LifecycleCtrlRequest.idl). 대상 이름도, 요청 식별자도 실려 오지 않는다.
  // 그래서 예전엔 Events 행이 `ctrl start svc  FAILED (ret=1)` 로만 찍혔고
  // **어느 서비스가 실패했는지 알 길이 없었다**.
  //
  // 프로토콜을 바꾸지 않고(= 컨테이너 업데이트만으로 배포 가능) 이름을 되찾는
  // 방법: 우리가 방금 무엇을 요청했는지는 우리가 안다. 종류별 FIFO 에 이름을
  // 넣어 두고 응답이 오면 하나 꺼낸다.
  //
  // 꺼낼 게 없다면 그 응답은 **우리 요청에서 나온 게 아니다.** 그 경우를
  // `(unsolicited)` 로 드러낸다 — 조용히 아무 이름이나 붙이는 것보다, 외부
  // 발신자/유령 참가자가 있다는 사실 자체가 운영자에게 필요한 정보다.
  static const Map<String, LifecycleEventKind> _ctrlLabelKind = {
    'ctrlStartService': LifecycleEventKind.ctrlStartServiceResponse,
    'ctrlStopService': LifecycleEventKind.ctrlStopServiceResponse,
    'ctrlSetServiceMode': LifecycleEventKind.ctrlSetServiceModeResponse,
    'ctrlSetServiceMode(all)': LifecycleEventKind.ctrlSetServiceModeResponse,
    'ctrlStartContainer': LifecycleEventKind.ctrlStartContainerResponse,
    'ctrlStopContainer': LifecycleEventKind.ctrlStopContainerResponse,
    'ctrlSetRecoveryPolicy': LifecycleEventKind.ctrlSetRecoveryPolicyResponse,
  };

  final Map<LifecycleEventKind, List<_CtrlRequest>> _ctrlInflight = {};

  void _recordCtrlRequest(
      String label, Map<String, dynamic> payload, int attempt) {
    final kind = _ctrlLabelKind[label];
    if (kind == null) return; // ctrl/* 요청이 아닌 발행 (poll 등)
    final names = (payload['service_list'] ?? payload['container_list']) as List?;
    final joined = (names == null || names.isEmpty)
        ? '(empty list)' // lifecycle_mgr 가 무조건 FAILED 로 답하는 요청 — 그대로 보이게 둔다
        : names.join(', ');
    final mode = payload['service_mode'];
    final policy = payload['recovery_policy'];
    final value = mode is int
        ? ServiceMode.fromInt(mode).label
        : policy is int
            ? _recoveryLabel(policy)
            : null;
    final q = _ctrlInflight.putIfAbsent(kind, () => <_CtrlRequest>[]);
    // 응답이 유실돼도 큐가 무한정 자라지 않게 상한을 둔다. 넘치면 가장 오래된
    // 것부터 버린다 — 오래된 항목일수록 이미 응답이 유실됐을 가능성이 높다.
    if (q.length >= 16) q.removeAt(0);
    q.add(_CtrlRequest(
        target: joined, sentAt: DateTime.now(), attempt: attempt, value: value));
  }

  /// 이 종류의 가장 오래된 in-flight 요청을 꺼낸다. 없으면 null.
  _CtrlRequest? _takeCtrlRequest(LifecycleEventKind kind) {
    final q = _ctrlInflight[kind];
    if (q == null || q.isEmpty) return null;
    return q.removeAt(0);
  }
}

/// 응답을 기다리는 ctrl 요청 하나 — 응답이 오면 대상·지연·몇 번째 전송인지를 Events 상세로 보인다.
class _CtrlRequest {
  _CtrlRequest({
    required this.target,
    required this.sentAt,
    required this.attempt,
    this.value,
  });

  /// 대상 이름(여럿이면 쉼표로 이음).
  final String target;

  /// 보낸 시각 — 응답 지연 계산용.
  final DateTime sentAt;

  /// 1 = 첫 전송, 2 이상 = 재전송 순번.
  final int attempt;

  /// 보낸 값(모드·복구 정책). 없는 명령이면 null.
  final String? value;
}
