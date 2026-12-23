# Settings (System setup) 사용 가이드

> 대상: 운영자. hmi_launcher 홈의 **"Settings / System setup"** 카드로 진입하는 런처 내장
> 설정 화면 + 상단바의 **Manage Apps** 사용법. (런처 전반 구조는 런처 셸 문서 참조)

## 1. 개요

Settings 는 HMI 를 차량 백엔드에 연결하고 외관/현지화를 조정하는 **런처 내장 제어판**입니다. 한 화면에서:
- **rosbridge 연결**(브리지 IP + 포트)
- **DDS / ROS Domain 설정**(두 평면 분리, 로컬 저장, 컨테이너 재시작, 원격 호스트 전파)
- **Workload Mode**(워크로드 실행 모드 — k3s / docker, 컨테이너 재생성 없이 반영)
- **임베드 모니터 4앱(OTA/ADSW/Diagnostic/Lifecycle)의 라이트/다크 테마**
- **Service Mode**(NORMAL / OTA_MODE 일괄 적용)
- **OTA server**(ArgoCD 엔드포인트 + API 토큰 주입)
- **표시 시간대(time zone)**
를 설정하고, **런타임 상태**(ROS bridge / 입력기)를 읽기전용으로 확인합니다. 별도의 **Manage Apps**(상단바) 화면에서 발견된 앱을 홈/사이드바에 표시/숨김 할 수 있습니다.

**진입**: 홈의 "Settings / System setup" 카드 탭. **닫기**: 상단바 X 버튼.

## 2. Connection (연결)

| 항목 | 설명 |
|---|---|
| **Bridge IP address** | rosbridge WebSocket 의 호스트 |
| **Port** | 포트 (기본 9090) |
| **Vehicle profile** | ⚠️ **표시용(cosmetic)** — 입력해도 저장/사용되지 않음 |
| **Apply** | 검증(호스트 비어있지 않음, 포트 1–65535) 후 `ws://<ip>:<port>` 로 연결 |

- **저장**: `config.json` 의 `rosbridge.url`. 위치: `$HMI_LAUNCHER_CONFIG` → `$XDG_CONFIG_HOME/hmi_launcher/config.json` → `~/.config/hmi_launcher/config.json` → `/var/lib/hmi_launcher/config.json`.
- **반영**: **즉시** — 기존 ROS 연결을 끊고 새 URL 로 재연결("Reconnecting"→"Configured"). 앱 재시작 불필요.
- 잘못된 입력: "Enter a valid bridge IP and port." (빨강).

## 3. DDS / ROS Domain (도메인 평면 설정)

MMF 의 두 통신 평면(DDS 버스 vs ROS2/rmw 그래프)의 도메인을 설정합니다:

| 항목 | 기본값 | 설명 |
|---|---|---|
| **DDS domain** | `42` | 순수 Fast-DDS 버스 (`ota_mgr`, `lifecycle_mgr`, `adsw_manager`, `diagnostics`, `vehicle_info_mgr`) |
| **ROS domain** | `42` | ROS2/rmw 그래프 (`rviz2`, `Autoware`, `rosbridge_server`) |
| **Save domains** | — | 유효 범위(0~232) 검증 후 로컬 도메인 파일 기록 + 컨테이너 재시작/원격 전파 |

- **두 도메인 분리 경고**: DDS domain 과 ROS domain 이 다르면 화면에 경고(⚠️)가 표시됩니다. 두 평면 간 통신은 `dds_bridge` 를 경유해서만 전달됩니다.
- **저장 위치**: `/opt/mmf/config/domain.env` (또는 환경변수 지정 경로).
- **적용 및 원격 전파**:
  1. 도메인은 프로세스 시작 시점에 읽히므로, 설정 저장 후 **MMF 컨테이너 재시작 또는 재생성**이 필요합니다(`docker restart` 로 불충분한 경우 재생성 알림 표시).
  2. 원격 호스트(차량 컴퓨트 등)가 분리되어 있는 경우, rosbridge 를 통해 원격의 `domain_agent` 에 도메인 갱신 요청을 전달하고 반영 확인(`acked` / `unconfirmed` / `failed`) 상태를 스낵바로 피드백합니다.

## 4. App Theme (앱 테마)

임베드 모니터별 라이트/다크 토글 4개:
- **OTA Monitor**, **ADSW Monitor**, **Diagnostic Monitor**, **Lifecycle Monitor**

- **변경 대상**: 해당 모니터 앱의 팔레트만(런처 셸 자체 테마 아님).
- **저장**: `config.json` 의 `otaTheme` / `adswTheme` / `diagTheme` / `lfcTheme`.
- **반영**: **즉시**(각 앱 팔레트에 라이브 반영). 현재값 버튼은 하이라이트/비활성.

## 5. Service Mode (전체 서비스 모드 제어)

모든 등록된 Lifecycle 서비스에 대해 동작 모드를 일괄 적용합니다:
- **NORMAL**: 통상 주행/서비스 동작 모드 (기본값 `0`)
- **OTA_MODE**: OTA 업데이트 전용 모드 (`1`)
- **Apply**: 라이브 `LifecycleCollector` 를 통해 전 서비스 일괄 모드 변경 요청 전송.

## 6. Workload Mode (워크로드 실행 모드)

> Settings 화면 왼쪽 열에 표시. `WorkloadModeStore` 가 주입된 경우에만 나타남(docker-compose-domain-host.override.yaml 으로 올린 컴퓨트 보드).

| 항목 | 설명 |
|---|---|
| **선택 값** | `docker` (기본) / `k3s` |
| **Apply mode** | 선택한 모드를 로컬 도메인 파일에 기록하고 차량 컴퓨트(원격)에 전파 |
| **현재 / 차량 컴퓨트 일치 상태** | Settings 화면에 한 줄로 표시 (일치 / 불일치 / 확인 불가) |

**동작 방식**:
- `docker` — `adsw_manager` 가 docker 로 직접 워크로드를 기동한다. ArgoCD Pod 가 배치돼도 대기만 하고, 돌던 Pod 는 docker 에 넘겨진다.
- `k3s` — ArgoCD(OTA) 가 배치한 Pod 가 먼저 뜬다. 차량 클러스터가 없어 Pod 가 못 뜨면 `adsw_manager` 가 docker 로 대신 기동한다.
- **즉시 반영**: `adsw_manager` 가 매 주기 도메인 파일의 `OSS_WORKLOAD_MODE` 키를 읽으므로 컨테이너 재생성 없이 수십 초 안에 넘겨받는다.
- **저장 위치**: `/opt/mmf/config/domain.env` (`OSS_WORKLOAD_MODE=<docker|k3s>`). 환경변수 `MMF_DOMAIN_ENV_FILE` 로 경로를 바꿀 수 있다.
- **영속성**: 도메인 파일이 보드에 남아 있으면 재부팅 후에도 유지된다. 단, 컴퓨트 보드 compose 가 `docker-compose-domain-host.override.yaml` 을 포함해야 도메인 파일이 컨테이너에 마운트된다. 포함하지 않으면 모드 파일을 쓸 수 없어 Apply 가 실패한다.
- **차량 컴퓨트 기준**: 차량 컴퓨트(Autoware 가 도는 호스트)의 모드가 이 보드와 다르면 차량 컴퓨트 값으로 이 보드를 맞춘다(자동 동기화). 반대 방향(이 보드 → 차량 컴퓨트 덮어쓰기)은 하지 않는다.

## 7. OTA server (ArgoCD 엔드포인트 설정)

> Settings 화면 오른쪽 열에 표시. `onOtaServerConfigChanged` 콜백이 주입된 경우에만 나타남.

| 항목 | 설명 |
|---|---|
| **Server URL** | ArgoCD API 주소. `https://` 로 시작해야 한다(`http://` 거부). 빈 칸이면 현재 URL 유지. |
| **API token** | ArgoCD API 토큰. 변경할 때만 입력; 빈 칸이면 현재 토큰 유지. 화면에서 마스킹됨. Apply 성공 시 필드 자동 삭제. |
| **Apply** | URL + 토큰을 MMF OTA Manager(`SetOtaServerConfig`)로 전송 |

**동작 방식**:
- Settings 의 Apply 는 rosbridge 를 통해 MMF core 의 OTA Manager(`SetOtaServerConfig`)로 설정을 전송한다.
- MMF core 는 수신한 설정을 컨테이너 내 `/oss/bin/config/otam_server_runtime.json` 에 저장한다.
- **우선순위**: 런타임 파일(`otam_server_runtime.json`) > 환경변수(`OTAM_SERVER_URL` / `OTAM_SERVER_TOKEN`) > 정적 설정(`otam_config.json`).
- **영속성 주의**: 런타임 파일은 MMF core 컨테이너 안에만 존재한다. 컨테이너가 재생성되면 런타임 파일이 사라지고 환경변수 값으로 돌아간다. **영속적인 OTA 서버 설정은 컴퓨트 보드 compose 의 `OTAM_SERVER_URL` / `OTAM_SERVER_TOKEN` 환경변수로 지정한다.**
- **URL 제약**: `https://` 로 시작하는 URL 만 허용. OTA Manager 는 리다이렉트를 따르지 않으므로 `http://` 엔드포인트는 모든 후속 호출이 실패한다.
- **TLS 검증**: Settings UI 에서는 조정할 수 없다. 자체 서명 인증서를 사용하는 테스트 서버는 컴퓨트 보드 compose 에 `OTAM_SERVER_TLS_VERIFY=0` 환경변수를 추가한다.
- **토큰 보안**: rosbridge/DDS 는 평문이므로 같은 네트워크에서 패킷이 관측될 수 있다. `applications get/sync` 범위만 허용하는 전용 계정의 토큰을 사용하고 admin 토큰은 절대 사용하지 않는다.

## 8. Localization (현지화)

- **Time zone** 드롭다운: Korea KST(UTC+9, 기본), Japan JST, China CST, India IST, Central Europe CET, UTC, US Eastern EST, US Pacific PST.
- **변경 대상**: 홈의 시계·인사말(Good morning/afternoon/evening). 호스트 시간대와 무관하게 `UTC+offset` 로 계산.
- **저장**: `timezone.json`(`hmi_launcher` config 디렉토리). 고정 표준시(DST/IANA 미적용). **반영 즉시**.

## 9. Runtime (읽기 전용 상태)

- **ROS bridge**: Configured / Reconnecting / Disabled.
- **Input method**: "Shared"(고정).

> 여기서는 **상태 표시만** 합니다(편집 불가).

## 10. Manage Apps (앱 표시/숨김)

**진입**: 상단바 **Manage Apps** 버튼(툴팁 "Manage Apps").

- 발견된 **모든 앱**을 목록으로 표시(아이콘·이름·`category · v버전`), 우측 **스위치**로 표시/숨김.
- 스위치 토글 = **즉시** 반영·저장(홈 그리드 + 사이드바 레일에 바로 반영). 숨긴 앱 이름은 회색.
- 현재 열려있는 앱을 숨기면 홈으로 이동.

### 기본 표시 정책
- 신규 설치(상태파일 없음) 시 **모든 앱이 기본 표시**된다 (`kDefaultDisabled` 는 비어 있음).
  OTA Monitor 는 2026-12-21(v0.3.0)부터 기본 표시 — 그 전에는 기본 숨김이었다.
- 사용자가 Manage Apps 에서 숨기거나 켠 상태는 이후 재시작에도 유지(상태파일이 기본값을 대체).
- **이미 상태파일이 있는 보드는 기본값 변경의 영향을 받지 않는다** — 예전 기본값
  `{"disabled":["ota_monitor"]}` 이 저장된 보드는 Manage Apps 에서 OTA Monitor 를 켜거나
  `app_visibility.json` 을 지우면 보인다.
- **저장**: 숨김 집합만 `app_visibility.json`(`{"disabled":[...]}`, `hmi_launcher` config 디렉토리). 파일 손상 시 기본 숨김 집합으로 폴백.

## 11. Settings 에 없는 것 (위치 안내)

- **reconnect / heartbeat 간격**(`rosReconnectIntervalSec` 기본 2s, `heartbeatIntervalSec` 기본 1s): UI 편집 불가 — `config.json` 직접 수정.

## 12. 기타 상단바 조작

- **Restart Launcher**(툴팁 "Restart launcher"): 확인 다이얼로그("런처를 종료하시겠습니까?") → OK 시 `exit(0)`. config 변경이 완전 재시작을 요할 때 사용.

## 13. 조작 요약

- Settings 열기: 홈 "Settings" 카드 탭 / 닫기: 상단바 X.
- 텍스트 필드(IP/Port/Vehicle profile): 화면 키보드 → **Apply** 로 연결 반영.
- 도메인 설정: DDS / ROS domain 숫자 입력 → **Save domains** (로컬 반영 + 원격 전파).
- 워크로드 모드: docker / k3s 선택 → **Apply mode** (즉시 반영 — 컨테이너 재생성 불필요).
- 서비스 모드: NORMAL / OTA_MODE 선택 → **Apply**.
- OTA server: URL(`https://` 필수) + 토큰 입력 → **Apply** (런타임에만 반영; 영속적 설정은 compose 환경변수 사용).
- 테마·시간대: 탭/선택 시 즉시 반영.
- Manage Apps: 상단바 버튼 → 스위치 토글(즉시) → Back 으로 복귀.
