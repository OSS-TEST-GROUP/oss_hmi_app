// OTA Manager topic and message type definitions for rosbridge (websocket)
// OTA Manager publishes responses and subscribes requests on rt/mmf/... DDS topics
// which correspond to /mmf/... ROS2 topic names used by rosbridge.

const String _pkg = 'otamanager/msg';

// Response topics (subscribe via rosbridge)
const List<String> otaResponseTopics = [
  '/mmf/otamanager/otaactor_service/GetAppUpdateSettingsResponse',
  '/mmf/otamanager/otaactor_service/SetAppUpdateSettingsResponse',
  '/mmf/otamanager/otaactor_service/GetAppUpdateStateResponse',
  '/mmf/otamanager/otaactor_service/SetAppUpdateResponse',
  '/mmf/otamanager/otaclient_service/NotifyAppUpdateStatus',
];

// Request topics (publish via rosbridge)
const List<String> otaRequestTopics = [
  '/mmf/otamanager/otaactor_service/GetAppUpdateSettings',
  '/mmf/otamanager/otaactor_service/SetAppUpdateSettings',
  '/mmf/otamanager/otaactor_service/GetAppUpdateState',
  '/mmf/otamanager/otaactor_service/SetAppUpdate',
];

// ROS2 message type names (otamanager/msg/TypeName)
const List<String> otaRosResponseTypes = [
  '$_pkg/GetAppUpdateSettingsResponse',
  '$_pkg/SetAppUpdateSettingsResponse',
  '$_pkg/GetAppUpdateStateResponse',
  '$_pkg/SetAppUpdateResponse',
  '$_pkg/NotifyAppUpdateStatus',
];

const List<String> otaRosRequestTypes = [
  '$_pkg/GetAppUpdateSettings',
  '$_pkg/SetAppUpdateSettings',
  '$_pkg/GetAppUpdateState',
  '$_pkg/SetAppUpdate',
];

// GetAppList query topics. Relocated from otaclient_service to
// otaactor_service so ota_monitor talks to actor exclusively for
// these queries. IDL definition now lives in OtamActorServiceMsg.idl.
const String otaGetAppListReqTopic =
    '/mmf/otamanager/otaactor_service/GetAppList';
const String otaGetAppListResTopic =
    '/mmf/otamanager/otaactor_service/GetAppListResponse';
const String otaGetAppListReqType = '$_pkg/GetAppList';
const String otaGetAppListResType = '$_pkg/GetAppListResponse';

// DeleteOtaClientRegistration — operator-driven removal of an entire
// client (and all its apps) from the Manager's persisted registry.
// Addressed by client_id.
const String otaDeleteClientReqTopic =
    '/mmf/otamanager/otaactor_service/DeleteOtaClientRegistration';
const String otaDeleteClientResTopic =
    '/mmf/otamanager/otaactor_service/DeleteOtaClientRegistrationResponse';
const String otaDeleteClientReqType = '$_pkg/DeleteOtaClientRegistration';
const String otaDeleteClientResType = '$_pkg/DeleteOtaClientRegistrationResponse';

// ReturnValue enum (matches otamanager/msg/ReturnValue)
enum ReturnValue {
  unknown(0),
  success(1),
  fail(2);

  const ReturnValue(this.value);
  final int value;

  static ReturnValue fromInt(int? val) {
    switch (val) {
      case 1:
        return ReturnValue.success;
      case 2:
        return ReturnValue.fail;
      default:
        return ReturnValue.unknown;
    }
  }
}

// Status text mapping
const Map<int, String> returnValueText = {
  0: 'UNKNOWN',
  1: 'SUCCESS',
  2: 'FAIL',
};

/// SetAppUpdateSettings 입력칸의 흐린 예시(hint) — 칸에 채우지 않는다. 채워 두면 Send 한 번에
/// 자동 sync 가 켜진다(2026-12-15). 운영자가 직접 입력해야 보낼 수 있다.
/// OtaManager 는 GetAppUpdateSettings 가 돌려주는 것과 같은 모양(ArgoCD
/// .spec.syncPolicy.automated)을 받는다: prune/selfHeal/allowEmpty 불리언.
/// (oss_multisw_framework feat/ota-settings-json — 그 이전 OtaManager 는 on/off 만 받는다)
const String kAppSettingsExample = '{\n  "prune": true,\n  "selfHeal": true\n}';

/// SetAppUpdateSettings 입력칸 아래 안내.
const String kAppSettingsHelp =
    '자동 sync 켜기: {"prune": true, "selfHeal": true}  ·  끄기: {}  ·  on / off 도 가능';
