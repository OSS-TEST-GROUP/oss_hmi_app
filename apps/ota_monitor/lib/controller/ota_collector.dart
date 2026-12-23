import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:ota_monitor/data/ota_data.dart';
import 'package:hmi_log/hmi_log.dart';

enum OtaRequestKind {
  getSettings,
  setSettings,
  getState,
  setUpdate,
}

/// F009: response event emitted whenever an Actor-service Response arrives
/// (success or business-level error). Lets the Actor tab (and future
/// consumers) react to individual requests without polling [topicData].
///
/// `id` is the request id that was assigned by [OtaCollector] when the
/// matching publish was issued; callers use it to match their own in-flight
/// request. `body` carries the raw decoded message so consumers can read
/// fields that are specific to a particular response kind.
class OtaResponseEvent {
  OtaResponseEvent({
    required this.kind,
    required this.id,
    required this.appName,
    required this.retCode,
    required this.body,
  });

  final OtaRequestKind kind;
  final int? id;
  final String? appName;
  final int? retCode;
  final Map<String, dynamic> body;
}

class PendingRequest {
  PendingRequest({
    required this.id,
    required this.appName,
    required this.kind,
    required this.sentAt,
  });

  final int id;
  final String appName;
  final OtaRequestKind kind;
  final DateTime sentAt;
}

class OtaCollector extends GetxController {
  final Topic Function(Ros ros, String name, String type) topicFactory;

  /// Request expiration window. Requests older than this are removed from
  /// [pendingRequests] with a warning log. Exposed for testing.
  final Duration requestTimeout;

  /// Sweep interval for [pendingRequests] expiration. Exposed for testing.
  final Duration timeoutSweepInterval;

  /// App names to seed the UI with at startup (F004). Settings and state
  /// requests are issued automatically for each entry once topics are
  /// advertised.
  final List<String> initialApps;

  /// Poll interval used to detect changes to the GetX-registered Ros.
  /// Exposed primarily so widget tests can disable the ticker.
  final Duration watchdogInterval;

  /// When false, onInit() skips the watchdog and timeout sweeper timers.
  /// Widget tests flip this off to avoid 'Timer is still pending' failures.
  final bool autoStartTimers;

  /// How often the App List re-queries the Manager while connected (GetAppList
  /// + GetAppUpdateState for every app), so new apps, removed clients and
  /// Synced/OutOfSync changes show up without pressing refresh.
  /// Duration.zero disables it. Needs [autoStartTimers].
  final Duration appListRefreshInterval;

  OtaCollector({
    Topic Function(Ros ros, String name, String type)? topicFactory,
    this.requestTimeout = const Duration(seconds: 30),
    this.timeoutSweepInterval = const Duration(seconds: 5),
    this.watchdogInterval = const Duration(seconds: 1),
    this.initialApps = const [],
    this.autoStartTimers = true,
    this.appListRefreshInterval = const Duration(seconds: 10),
  }) : topicFactory = topicFactory ??
            ((ros, name, type) => Topic(ros: ros, name: name, type: type)) {
    // Seed the app list immediately so the UI has something to show while
    // responses are still in flight. The entries' status stays 'Unknown'
    // until the first GetAppUpdateStateResponse arrives.
    for (final name in initialApps) {
      _updateAppList(name);
    }
  }

  Ros get _ros => Get.find<Ros>();

  // State data
  final RxMap<String, dynamic> topicData = <String, dynamic>{}.obs;
  final RxList<Map<String, dynamic>> appList = <Map<String, dynamic>>[].obs;

  // Request ID tracking
  int _nextRequestId = 1000;
  final Map<int, PendingRequest> _pendingRequests = <int, PendingRequest>{};

  /// Read-only view of in-flight requests (kept for diagnostics & tests).
  Map<int, PendingRequest> get pendingRequests =>
      Map.unmodifiable(_pendingRequests);

  int get pendingRequestCount => _pendingRequests.length;

  // Topic instances
  Topic? _settingsRespSub;
  Topic? _setSettingsRespSub;
  Topic? _stateRespSub;
  Topic? _updateRespSub;
  Topic? _notifyStatusSub;

  Topic? _settingsReqPub;
  Topic? _setSettingsReqPub;
  Topic? _stateReqPub;
  Topic? _updateReqPub;

  // F023 — GetAppList query (Manager 진실 소스 통합).
  Topic? _getAppListReqPub;
  Topic? _getAppListResSub;
  int _nextGetAppListId = 1;

  // DeleteOtaClientRegistration — operator-driven removal of a client
  // and all its apps, addressed by client_id. Tracked separately from
  // the Actor pending-request map because it doesn't carry an app_name.
  Topic? _deleteClientReqPub;
  Topic? _deleteClientResSub;
  int _nextDeleteClientId = 1;

  /// Source label for the App List (F023).
  /// 'local' until the first GetAppListResponse arrives, then 'manager'.
  final RxString appListSource = 'local'.obs;

  /// (client_id -> client_name) lookup populated from
  /// GetAppListResponse.owner_client_names. The tree view on the App
  /// List panel uses this to label each client node. Names are
  /// best-effort: if the Manager hasn't published one for a given id,
  /// the entry is just absent and the UI falls back to the id alone.
  final RxMap<int, String> clientNamesById = <int, String>{}.obs;

  /// Monotonic counter incremented on every successful
  /// GetAppListResponse. Lets the UI's refresh button observe whether a
  /// response arrived inside its 5 s window without itself owning
  /// subscription bookkeeping.
  final RxInt appListGeneration = 0.obs;

  bool _setup = false;
  Ros? _boundRos;
  StreamSubscription<Status>? _boundStatusSub;
  Timer? _watchdog;
  Timer? _timeoutSweeper;
  Timer? _appListRefresher;

  /// F009 SHOULD #1: flips to `true` once `_start` has finished subscribing
  /// and advertising the Actor topics. The Actor tab listens to this so its
  /// Send buttons stay disabled until the rosbridge round-trip is wired —
  /// wireframe §4 "미연결 → Send disabled" requirement.
  final ValueNotifier<bool> readyNotifier = ValueNotifier<bool>(false);

  bool get isReady => readyNotifier.value;

  // F007: surface user-facing error events to the UI via a broadcast stream.
  final StreamController<String> _errorCtrl =
      StreamController<String>.broadcast();

  /// Emits short, user-facing error messages (displayed as SnackBars).
  Stream<String> get errors => _errorCtrl.stream;

  // F009: per-request response events for the Actor tab's raw UI. Each
  // event fires after [_matchAndRemove] succeeds (or is skipped for
  // unsolicited notifications), so `id` is safe to use for request-reply
  // correlation on the listener side.
  final StreamController<OtaResponseEvent> _responseCtrl =
      StreamController<OtaResponseEvent>.broadcast();

  /// Emits each Actor-service response as it arrives. Broadcast stream;
  /// late subscribers miss past events.
  Stream<OtaResponseEvent> get responses => _responseCtrl.stream;

  @override
  void onInit() {
    super.onInit();
    if (!autoStartTimers) return;
    // Poll until Ros instance is available in GetX (set by RosKeeper on connect)
    _watchdog = Timer.periodic(watchdogInterval, (_) {
      if (!Get.isRegistered<Ros>()) return;
      final r = _ros;
      if (_boundRos == r && _setup) return;
      // Rebinding on a dead link would only fail (or look ready while it isn't)
      if (r.status != Status.connected) return;
      _start(r);
    });

    // Periodic sweeper for expired pending requests.
    _timeoutSweeper = Timer.periodic(timeoutSweepInterval, (_) {
      sweepExpiredRequests();
    });

    if (appListRefreshInterval > Duration.zero) {
      _appListRefresher = Timer.periodic(appListRefreshInterval, (_) {
        // 연결이 없으면 건너뛴다 — _publish 가 끊긴 상태마다 SnackBar 를 띄운다
        if (isReady) requestAppList();
      });
    }
  }

  @override
  void onClose() {
    _watchdog?.cancel();
    _timeoutSweeper?.cancel();
    _appListRefresher?.cancel();
    _boundStatusSub?.cancel();
    _errorCtrl.close();
    _responseCtrl.close();
    readyNotifier.dispose();
    super.onClose();
  }

  // Called by watchdog when Ros instance changes; exposed for testing.
  Future<void> startTopics(Ros r) => _start(r);

  Future<void> _start(Ros r) async {
    _setup = false;
    readyNotifier.value = false;
    _boundRos = r;

    try {
      // ── Subscribe: response topics ───────────────────────────────────────
      _settingsRespSub = topicFactory(
          r, otaResponseTopics[0], otaRosResponseTypes[0]);
      _setSettingsRespSub = topicFactory(
          r, otaResponseTopics[1], otaRosResponseTypes[1]);
      _stateRespSub = topicFactory(
          r, otaResponseTopics[2], otaRosResponseTypes[2]);
      _updateRespSub = topicFactory(
          r, otaResponseTopics[3], otaRosResponseTypes[3]);
      _notifyStatusSub = topicFactory(
          r, otaResponseTopics[4], otaRosResponseTypes[4]);

      await _settingsRespSub?.subscribe((m) async => onSettingsResponse(m));
      await _setSettingsRespSub?.subscribe((m) async => onSetSettingsResponse(m));
      await _stateRespSub?.subscribe((m) async => onStateResponse(m));
      await _updateRespSub?.subscribe((m) async => onUpdateResponse(m));
      await _notifyStatusSub?.subscribe((m) async => onNotifyStatus(m));

      // ── Advertise: request topics ────────────────────────────────────────
      _settingsReqPub = topicFactory(
          r, otaRequestTopics[0], otaRosRequestTypes[0]);
      _setSettingsReqPub = topicFactory(
          r, otaRequestTopics[1], otaRosRequestTypes[1]);
      _stateReqPub = topicFactory(
          r, otaRequestTopics[2], otaRosRequestTypes[2]);
      _updateReqPub = topicFactory(
          r, otaRequestTopics[3], otaRosRequestTypes[3]);

      await _settingsReqPub?.advertise();
      await _setSettingsReqPub?.advertise();
      await _stateReqPub?.advertise();
      await _updateReqPub?.advertise();

      // F023 — GetAppList query channel.
      _getAppListReqPub = topicFactory(
          r, otaGetAppListReqTopic, otaGetAppListReqType);
      _getAppListResSub = topicFactory(
          r, otaGetAppListResTopic, otaGetAppListResType);
      await _getAppListReqPub?.advertise();
      await _getAppListResSub?.subscribe(
          (m) async => onGetAppListResponse(m));

      // DeleteOtaClientRegistration channel — used by the App List tree
      // trash icon to ask the Manager to forget a client + its apps.
      _deleteClientReqPub = topicFactory(
          r, otaDeleteClientReqTopic, otaDeleteClientReqType);
      _deleteClientResSub = topicFactory(
          r, otaDeleteClientResTopic, otaDeleteClientResType);
      await _deleteClientReqPub?.advertise();
      await _deleteClientResSub?.subscribe(
          (m) async => onDeleteClientResponse(m));

      _setup = true;
      readyNotifier.value = true;
      HmiLog.i('ota', 'OTA Topics subscribed & advertised');

      // F004: auto-request settings/state for each initialApps entry.
      for (final name in initialApps) {
        requestAppSettings(name);
        requestAppState(name);
      }
      if (initialApps.isNotEmpty) {
        HmiLog.i('ota', 'OTA Auto-requested initial apps: $initialApps');
      }

      // A drop on the bound Ros clears ready at once. Before, Send stayed
      // enabled until the watchdog noticed a *new* Ros, so a request sent right
      // after a reconnect went out on the dead binding and timed out — and a
      // reconnect on the same Ros instance (rosbridge restarted, subscriptions
      // gone) was never rebound at all (2026-10-31).
      await _boundStatusSub?.cancel();
      _boundStatusSub = r.statusStream.listen((s) {
        if (s == Status.connected || !identical(_boundRos, r)) return;
        _setup = false;
        readyNotifier.value = false;
      });
    } catch (e) {
      HmiLog.e('ota', 'OTA _start error: $e');
    }
  }

  // ── Response handlers ────────────────────────────────────────────────────

  void onSettingsResponse(Map<String, dynamic> msg) {
    HmiLog.d('ota', 'OTA GetAppUpdateSettingsResponse: $msg');
    final matched = _matchAndRemove(msg, OtaRequestKind.getSettings);
    final appName = (msg['app_name'] as String?) ?? matched?.appName;
    final appSettings = msg['app_settings'] as String?;
    final retCode = msg['ret_code'] as int?;

    if (appName != null) {
      topicData['${appName}_settings'] = appSettings ?? '';
      topicData['${appName}_settings_ret'] = ReturnValue.fromInt(retCode);
      _updateAppList(appName, settings: appSettings);
    }
    _emitResponse(OtaRequestKind.getSettings, msg, matched?.id, appName,
        retCode);
  }

  void onSetSettingsResponse(Map<String, dynamic> msg) {
    HmiLog.d('ota', 'OTA SetAppUpdateSettingsResponse: $msg');
    final matched = _matchAndRemove(msg, OtaRequestKind.setSettings);
    final retCode = msg['ret_code'] as int?;
    final appName = (msg['app_name'] as String?) ?? matched?.appName;
    final result = ReturnValue.fromInt(retCode);
    topicData['last_set_settings_result'] = result;
    if (appName != null) {
      topicData['${appName}_set_settings_result'] = result;
    }
    _emitResponse(OtaRequestKind.setSettings, msg, matched?.id, appName,
        retCode);
  }

  void onStateResponse(Map<String, dynamic> msg) {
    HmiLog.d('ota', 'OTA GetAppUpdateStateResponse: $msg');
    final matched = _matchAndRemove(msg, OtaRequestKind.getState);
    final appName = (msg['app_name'] as String?) ?? matched?.appName;
    final appStateInfo = msg['app_state_info'] as String?;
    final retCode = msg['ret_code'] as int?;

    if (appName != null) {
      topicData['${appName}_state'] = appStateInfo ?? '';
      topicData['${appName}_state_ret'] = ReturnValue.fromInt(retCode);
      _updateAppList(appName,
          state: appStateInfo, status: syncStatusOf(appStateInfo));
    }
    _emitResponse(OtaRequestKind.getState, msg, matched?.id, appName, retCode);
  }

  void onUpdateResponse(Map<String, dynamic> msg) {
    HmiLog.d('ota', 'OTA SetAppUpdateResponse: $msg');
    final matched = _matchAndRemove(msg, OtaRequestKind.setUpdate);
    final appName = (msg['app_name'] as String?) ?? matched?.appName;
    final retCode = msg['ret_code'] as int?;

    if (appName != null) {
      topicData['${appName}_update_result'] = ReturnValue.fromInt(retCode);
    }
    _emitResponse(OtaRequestKind.setUpdate, msg, matched?.id, appName,
        retCode);
  }

  /// NotifyAppUpdateStatus handler — status-only. Populates the app
  /// list's per-app status field so the left-panel tiles can show the
  /// live state ("downloading", "complete", "error", …) instead of
  /// the default "Unknown".
  ///
  /// We intentionally keep this lean: no update history, no
  /// per-client filtering. The Client section (lib/view/client_page.dart)
  /// owns its own dedicated subscription via ClientServiceController for
  /// the App Update Status card.
  void onNotifyStatus(Map<String, dynamic> msg) {
    HmiLog.d('ota', 'OTA NotifyAppUpdateStatus: $msg');
    final appName = msg['app_name'] as String?;
    final status = msg['status'] as String?;
    if (appName != null && status != null) {
      topicData['${appName}_status'] = status;
      _updateAppList(appName, status: status);
      // 알림의 status 는 sync 작업 단계(Running/Succeeded/…)다. 끝나면 실제 sync 상태
      // (Synced/OutOfSync)를 다시 물어 목록이 그 값으로 남게 한다.
      if (status != 'Running') requestAppState(appName);
    }
  }

  /// Sync status ("Synced", "OutOfSync", …) from a GetAppUpdateStateResponse
  /// app_state_info JSON, or null when it has none. Without this the App List
  /// tiles stayed "Unknown" until a NotifyAppUpdateStatus arrived — which only
  /// happens after a SetAppUpdate.
  static String? syncStatusOf(String? appStateInfo) {
    if (appStateInfo == null || appStateInfo.isEmpty) return null;
    try {
      final decoded = jsonDecode(appStateInfo);
      if (decoded is Map && decoded['status'] is String) {
        final status = decoded['status'] as String;
        return status.isEmpty ? null : status;
      }
    } on FormatException {
      // 매니저가 JSON 이 아닌 값을 주면 상태는 그대로 둔다
    }
    return null;
  }

  // ── F023: GetAppList query ───────────────────────────────────────────────
  //
  // Issues a GetAppList request to the Manager and lets onGetAppListResponse
  // overwrite [appList] with the authoritative snapshot. Returns the
  // request id so a caller (Apps tab refresh button, integration test)
  // can correlate the response.
  int requestAppList() {
    final id = _nextGetAppListId++;
    _publish(_getAppListReqPub, {'id': id});
    HmiLog.i('ota', 'OTA GetAppList request id=$id');
    return id;
  }

  // ── DeleteOtaClientRegistration ──────────────────────────────────────────
  //
  // Asks the Manager to forget the given client_id (and all its apps).
  // The Manager persists the change, so a successful delete also takes
  // effect across Manager restarts. Returns the request id; the
  // response arrives asynchronously via onDeleteClientResponse, which
  // automatically re-issues a GetAppList so the App List tree refreshes
  // without an extra round-trip in the UI layer.
  int deleteClient(int clientId) {
    final id = _nextDeleteClientId++;
    _publish(_deleteClientReqPub, {'id': id, 'client_id': clientId});
    HmiLog.i('ota', 'OTA DeleteOtaClientRegistration request id=$id client_id=$clientId');
    return id;
  }

  /// Public for unit tests; called by the rosbridge subscription in
  /// production.
  void onDeleteClientResponse(Map<String, dynamic> msg) {
    final retCode = msg['ret_code'] as int?;
    final clientId = (msg['client_id'] as num?)?.toInt();
    HmiLog.i('ota', 'OTA DeleteOtaClientRegistrationResponse client_id=$clientId ret=$retCode');
    if (retCode == ReturnValue.success.value) {
      // Refresh the tree by re-querying the authoritative app list.
      requestAppList();
    }
  }

  /// Public for unit tests; called by the rosbridge subscription in
  /// production.
  void onGetAppListResponse(Map<String, dynamic> msg) {
    final names = (msg['app_names'] as List?)
            ?.whereType<String>()
            .toList(growable: false) ??
        const <String>[];
    final owners = (msg['owner_client_ids'] as List?)
            ?.map((v) => (v as num).toInt())
            .toList(growable: false) ??
        const <int>[];
    final ownerNames = (msg['owner_client_names'] as List?)
            ?.whereType<String>()
            .toList(growable: false) ??
        const <String>[];

    HmiLog.i('ota', 'OTA GetAppListResponse apps=${names.length}');

    // F023 ac3: replace appList wholesale, but preserve any per-app
    // status/settings/state cached from prior responses. The cache key is
    // (ownerClientId, appName): app NAMES are NOT unique across hosts — the
    // same name registered by two clients (e.g. a ros2 board and an agl
    // board) is two distinct installations, so each must keep its own
    // cached state and its own list entry.
    String cacheKey(int owner, String name) => '$owner $name';
    final preserved = <String, Map<String, dynamic>>{};
    for (final entry in appList) {
      final owner = (entry['ownerClientId'] as int?) ?? -1;
      preserved[cacheKey(owner, entry['name'] as String)] =
          Map<String, dynamic>.from(entry);
    }
    appList.clear();
    final newClientNames = <int, String>{};
    for (var i = 0; i < names.length; i++) {
      final n = names[i];
      final owner = i < owners.length ? owners[i] : -1;
      final cached = preserved[cacheKey(owner, n)] ?? <String, dynamic>{
        'name': n,
        'settings': '',
        'state': '',
        'status': 'Unknown',
      };
      cached['name'] = n;
      // Owner travels on the entry so the App List can group by client even
      // when the same app name appears under multiple owners.
      cached['ownerClientId'] = owner;
      appList.add(cached);
      if (owner >= 0 && i < ownerNames.length && ownerNames[i].isNotEmpty) {
        newClientNames[owner] = ownerNames[i];
      }
    }
    clientNamesById.assignAll(newClientNames);
    appListSource.value = 'manager';
    appListGeneration.value = appListGeneration.value + 1;
    // 목록만으로는 상태가 없다 — 앱마다 sync 상태를 물어 "Unknown" 대신 채운다
    for (final n in names.toSet()) {
      requestAppState(n);
    }
  }

  // ── Publish helpers ──────────────────────────────────────────────────────
  //
  // F009: each of these returns the assigned request id so the caller
  // (Actor tab cards, tests) can match the corresponding response event.

  int requestAppSettings(String appName) {
    final id = _registerRequest(appName, OtaRequestKind.getSettings);
    _publish(_settingsReqPub, {'id': id, 'app_name': appName});
    HmiLog.i('ota', 'OTA Requested settings for $appName (id=$id)');
    return id;
  }

  int setAppSettings(String appName, String settingsJson) {
    final id = _registerRequest(appName, OtaRequestKind.setSettings);
    _publish(_setSettingsReqPub,
        {'id': id, 'app_name': appName, 'app_settings': settingsJson});
    HmiLog.i('ota', 'OTA Set settings for $appName (id=$id)');
    return id;
  }

  int requestAppState(String appName) {
    final id = _registerRequest(appName, OtaRequestKind.getState);
    _publish(_stateReqPub, {'id': id, 'app_name': appName});
    HmiLog.i('ota', 'OTA Requested state for $appName (id=$id)');
    return id;
  }

  int requestUpdate(String appName) {
    final id = _registerRequest(appName, OtaRequestKind.setUpdate);
    _publish(_updateReqPub, {'id': id, 'app_name': appName});
    HmiLog.i('ota', 'OTA Requested update for $appName (id=$id)');
    return id;
  }

  void _publish(Topic? topic, Map<String, dynamic> fields) {
    // 토픽이 남아 있어도 연결이 끊겼으면(readyNotifier=false) 보내지 않는다. 끊긴 소켓으로도
    // publish 는 예외 없이 끝나서, 요청이 나간 것처럼 보이고 응답만 오지 않았다.
    if (topic == null || !isReady) {
      HmiLog.w('ota', 'OTA publish skipped: not connected');
      if (!_errorCtrl.isClosed) {
        _errorCtrl.add('ROS에 연결되지 않음 — 잠시 후 다시 시도하세요');
      }
      return;
    }
    try {
      topic.publish(fields);
    } catch (e) {
      HmiLog.w('ota', 'OTA publish error: $e');
      if (!_errorCtrl.isClosed) {
        _errorCtrl.add('요청 전송 실패: $e');
      }
    }
  }

  // ── Request / response correlation ───────────────────────────────────────

  int _registerRequest(String appName, OtaRequestKind kind) {
    final id = _nextRequestId++;
    _pendingRequests[id] = PendingRequest(
      id: id,
      appName: appName,
      kind: kind,
      sentAt: DateTime.now(),
    );
    return id;
  }

  /// F009: emit an [OtaResponseEvent] on the broadcast [responses] stream.
  /// Tolerates a closed controller (guards against events arriving after
  /// onClose during widget disposal).
  void _emitResponse(
    OtaRequestKind kind,
    Map<String, dynamic> msg,
    int? matchedId,
    String? appName,
    int? retCode,
  ) {
    if (_responseCtrl.isClosed) return;
    final msgId = _extractInt(msg['id']);
    _responseCtrl.add(OtaResponseEvent(
      kind: kind,
      id: msgId ?? matchedId,
      appName: appName,
      retCode: retCode,
      body: msg,
    ));
  }

  /// Look up the pending request referenced by [msg]'s `id` field (if any)
  /// and remove it when the [expectedKind] matches. Returns the matched
  /// [PendingRequest] on success, or null otherwise.
  PendingRequest? _matchAndRemove(
      Map<String, dynamic> msg, OtaRequestKind expectedKind) {
    final id = _extractInt(msg['id']);
    if (id == null) return null;
    final pending = _pendingRequests[id];
    if (pending == null) {
      HmiLog.w('ota', 'OTA orphan response id=$id (no pending request)');
      return null;
    }
    if (pending.kind != expectedKind) {
      HmiLog.w('ota',
          'OTA id=$id kind mismatch (pending=${pending.kind} response=$expectedKind)');
      return null;
    }
    _pendingRequests.remove(id);
    return pending;
  }

  static int? _extractInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  /// Remove requests older than [requestTimeout]. Returns the number of
  /// expired entries removed. Public for tests.
  int sweepExpiredRequests() {
    if (_pendingRequests.isEmpty) return 0;
    final now = DateTime.now();
    final expired = <int>[];
    _pendingRequests.forEach((id, req) {
      if (now.difference(req.sentAt) >= requestTimeout) {
        expired.add(id);
      }
    });
    for (final id in expired) {
      final p = _pendingRequests.remove(id);
      HmiLog.w('ota',
          'OTA request id=$id timed out after ${requestTimeout.inSeconds}s '
          '(app=${p?.appName}, kind=${p?.kind})');
    }
    return expired.length;
  }

  // ── Internal helpers ─────────────────────────────────────────────────────

  void _updateAppList(String appName,
      {String? settings, String? state, String? status}) {
    final idx = appList.indexWhere((a) => a['name'] == appName);
    if (idx != -1) {
      final app = Map<String, dynamic>.from(appList[idx]);
      if (settings != null) app['settings'] = settings;
      if (state != null) app['state'] = state;
      if (status != null) app['status'] = status;
      appList[idx] = app;
    } else {
      appList.add({
        'name': appName,
        'settings': settings ?? '',
        'state': state ?? '',
        'status': status ?? 'Unknown',
      });
    }
  }

}
