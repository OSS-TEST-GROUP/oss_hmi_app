# GOASP V2.4.0 SWD.6 HMIApp 블랙박스 수동 검증 실행 가이드

| 항목 | 내용 |
|---|---|
| **문서 ID** | `GOASP-SWD6-RUNBOOK-HMI-V2.4.0` |
| **기준일** | `2026-12-16` |
| **대상 범위** | **HMIApp** SWD.6 순수 블랙박스 적격성 검증 **총 21개 항목** (`TC 19건 + Review 2건`: `20 PASS / 0 FAIL / 1 BLOCKED`) |
| **실행 위치** | `oss_hmi_app` 저장소 루트 |
| **수동 모의 서버·X11 헬퍼** | [swd6_hmi_mock.py](../tests/swd6/swd6_hmi_mock.py) (`hmi-rosbridge`, `hmi-x11`) |

### 검증 범위 및 기준 판정 요약 (21건)

| 모듈 | 총 항목 | PASS | FAIL | BLOCKED | N/A | 주요 비고 |
|---|---:|---:|---:|---:|---:|---|
| **HMIApp** | 21 | 20 | 0 | 1 | 0 | `TC_HMI_SW_QUAL_004` `viss_bridge.py --source synthetic` gRPC 실측 포함, `TC_HMI_SW_QUAL_019` AGL Shell gRPC(:14005) 부재로 BLOCKED (물리 CAN/OBD·`rviz2-agl` 실컨테이너 2단계 이연) |

---

## 1. 사전 준비(필수 도구 설치) 및 수동 헬퍼 안내

### 1.1 호스트 필수 소프트웨어·도구 설치 요구사항

`oss_hmi_app` 저장소 루트에서 본 가이드의 수동 검증 절차를 중단 없이 수행하려면 아래 도구가 설치되어 있어야 합니다.

| 구분 | 필수 도구 / 패키지 | 용도 | 확인 명령 |
|---|---|---|---|
| **컨테이너 런타임** | `docker.io` (또는 `docker-ce`) | HMI 런처(기본: `registry.obigo.com/oss/oss-hmi-launcher:v0.3.0` / 개발 로컬: `oss-hmi-launcher:local`) 및 Flutter 빌더 컨테이너 실행 | `docker info` |
| **Docker 소켓 권한** | 현재 계정의 `docker` 그룹 소속 (`/var/run/docker.sock`) | 비루트 빌더·런처 실행 | `id -nG \| grep -w docker` |
| **Python 3 및 Pillow** | `python3` (3.10+), `Pillow` (`python3-pil`) | `tests/swd6/swd6_hmi_mock.py` 모의 rosbridge 서버·스크린샷 pixel diff | `python3 -c "import PIL"` |
| **VISSv3.0 gRPC 브리지 의존성** | `grpcio`, `grpcio-tools` (`/tmp/swd6_viss_venv` 격리 설치 권장) | `TC_HMI_SW_QUAL_004` `viss_bridge.py --source synthetic (:50052)` 실행 및 Protobuf 스텁 생성 | `/tmp/swd6_viss_venv/bin/python -c "import grpc, grpc_tools"` |
| **헤드리스 X11 / 캡처** | `xvfb`, `imagemagick` (`import`), `x11-utils` (`xwininfo`), `libxtst6`, `libx11-6` | HMIApp `Xvfb :99 (1920x1080x24)` 기동, 화면 캡처, `hmi-x11` 클릭/스크롤/diff | `command -v Xvfb import xwininfo && ldconfig -p \| grep libXtst` |
| **기본 CLI 유틸리티** | `curl`, `bash` (4.0+) | Mock 제어 API(`:9091`) 조회·브로드캐스트 및 쉘 실행 | `command -v curl bash` |

**준비 1단계. 필수 패키지 설치** — 호스트에 필요한 패키지가 누락된 경우 아래 명령으로 설치합니다.
```bash
sudo apt-get update && sudo apt-get install -y \
  python3 python3-pil xvfb imagemagick x11-utils libxtst6 curl
```

---

## 2. HMIApp 수동 테스트 절차 (21건)

### 2.0 공통 사전 준비 (`Xvfb 1920x1080x24` · Mock rosbridge `:9090`/`:9091` · `viss_bridge.py :50052` · 런처 기동)

> 1. **고정 해상도 `1920x1080x24` 필수**: 모든 UI 클릭 좌표는 `Xvfb :99 -screen 0 1920x1080x24 -ac` 위에 실행된 `1280x720` 런처 창 기준입니다. 다른 해상도에서는 버튼 위치가 어긋납니다.
> 2. **오프라인 기동 순서**: `TC_HMI_SW_QUAL_008`·`013`(`DISCONNECTED`)까지 한 흐름으로 테스트하려면 아래 준비 2단계의 `--start-offline`으로 `:9090`을 닫아 둔 채 런처를 먼저 띄우세요.

#### Mock rosbridge 제어 HTTP API (`127.0.0.1:9091`) 치트시트

| 엔드포인트 | 동작 | 연관 주요 TC |
|---|---|---|
| `GET /status` | WS 리스닝 상태, 접속 수, 누적 세션 수, 수신된 `sub_topics`·`pub_topics` JSON 조회 | `001`~`002`, `005`, `007`~`018` |
| `POST /start` · `POST /stop` | `:9090` WS 리스너 시작 / 중지 (`--start-offline` 기동 후 연결 전이 유발) | `008`~`010`, `013`~`015` |
| `POST /disconnect?sec=4.5` | `:9090` 중지 → `4.5초` 대기 → 재기동 (`RECONNECTING` 및 자동 재구독 검증) | `002`, `011`, `016`~`017` |
| `POST /broadcast/nominal` | `/mmf/domain/state`, `LifecycleDiagReport(4/4)`, `NotifyOtaMgrHeartbeat` 동시 송신 | `004`, `010`, `015` |
| `POST /broadcast/lfc` | `NotifyContainerState(swd6_workload_ros2=RUNNING)` + `LifecycleDiagReport(1/1)` 송신 | `004` |
| `POST /broadcast/fatal` | `/mmf/diagnosticmgr/DiagnosticNotification` (`status: 2` FATAL) 송신 → `ERROR_NOTICE` 배너 | `012` |

#### X11 (`1920x1080`) UI 자동화 좌표 매핑 (`swd6_hmi_mock.py hmi-x11`)

| 화면 요소 | 클릭 좌표 (`x, y`) | 연관 TC |
|---|---|---|
| **AppRail (좌측 고정)** | Home `(41,110)` · ADSW `(41,169)` · Diag `(41,228)` · LFC `(41,286)` · RViz2 `(41,344)` · Vehicle `(41,402)` | `001`, `004`, `012` (Diag 아코디언 `(400,115)`) |
| **Vehicle Data 패널** | `SUBSCRIBE` 버튼 `(1173,120)` (기본 `127.0.0.1:50052` 연결) | `004` |
| **Manage Apps & Settings** | 상단 `[:::]` `(1235,33)` · OTA 스위치 `(1225,318)` · Back `(40,33)` · Settings 카드 `(845,385)` · 입력 필드 `(300,316)` | `003` |
| **한글 가상 키보드 (`'한'`)** | 한/영 `(302,675)` → `'ㅎ'` `(640,547)` → `'ㅏ'` `(1046,547)` → `'ㄴ'` `(233,547)` | `003` |
| **OTA Monitor 패널** | Home OTA 카드 `(1145,236)` · Refresh `(137,255)` · `sample-app` `(240,385)` · 스크롤 `(1050,400)` · Send `(765,568)` | `005` |

**준비 1단계. HMI 환경변수·임시 XDG 설정·`launcher_config.json` 생성** — 이미지 변수와 스크린샷 디렉터리, 런처 설정 JSON을 준비합니다.
```bash
export HMI_IMG="${HMI_LAUNCHER_IMAGE:-registry.obigo.com/oss/oss-hmi-launcher:v0.3.0}"
# ↑ 기본값: v0.3.0 릴리즈 이미지. 로컬 빌드를 쓰려면:
#   HMI_LAUNCHER_IMAGE=oss-hmi-launcher:local <이 스크립트>
#   로컬 이미지 빌드: cd apps && docker build -f docker/dockerfile/Dockerfile \
#     -t oss-hmi-launcher:local .   (상세: apps/docker/docs/DOCKER_GUIDE.md §1-3)
# 빌드 및 REV_HMI_QUAL_001 정적분석 전용 툴체인 (런타임 UI 테스트는 Linux x86_64 Xvfb / oss-hmi-launcher 사용)
export HMI_BUILDER_IMG="${HMI_BUILDER_IMAGE:-registry.obigo.com/oss/oss-hmi-builder:x86-flutter3.32.5}"
export HMI_SHOT="/tmp/swd6_hmi_shots"
export HMI_XDG="$(mktemp -d /tmp/swd6_hmi_xdg.XXXXXX)"
rm -rf "${HMI_SHOT}" && mkdir -p "${HMI_SHOT}" && chmod 777 "${HMI_XDG}"

cat > /tmp/swd6_launcher_cfg.json <<'JSON'
{
  "rosbridge": { "url": "ws://127.0.0.1:9090" },
  "statusTopic": "/app_status/hmi_launcher",
  "rosReconnectIntervalSec": 2,
  "heartbeatIntervalSec": 1
}
JSON
```

**준비 2단계. `Xvfb :99 (1920x1080x24)` 및 Mock rosbridge(`--start-offline`) 백그라운드 기동** — 기존 Xvfb·WS 모의 서버를 정리하고 고정 해상도 X11과 제어 HTTP `:9091`을 시작합니다.
```bash
docker rm -f swd6_hmi_launcher 2>/dev/null || true
pkill -f "(^|/)Xvfb :99" 2>/dev/null || true
pkill -f "(^|/)python3 .*swd6_hmi_mock\.py hmi-rosbridge" 2>/dev/null || true

Xvfb :99 -screen 0 1920x1080x24 -ac >/dev/null 2>&1 &
python3 tests/swd6/swd6_hmi_mock.py hmi-rosbridge --start-offline >/tmp/swd6_hmi_ws.log 2>&1 &
sleep 1
curl -s http://127.0.0.1:9091/status && echo
```

**준비 2-1단계. VISSv3.0 gRPC 스텁 생성(`/tmp/swd6_viss_stubs`) 및 `viss_bridge.py --source synthetic (:50052)` 백그라운드 기동** — `apps/` 트리에 생성 파일이 남지 않도록 `/tmp`에 격리 가상환경과 VISSv3.0 스텁(`VISSv3_0_pb2*.py`)을 준비하고 합성 차량 신호 gRPC 서버를 기동합니다.
```bash
if [ ! -x /tmp/swd6_viss_venv/bin/python ]; then
  if command -v uv >/dev/null 2>&1; then
    uv venv /tmp/swd6_viss_venv
    uv pip install --python /tmp/swd6_viss_venv/bin/python grpcio grpcio-tools
  else
    python3 -m venv /tmp/swd6_viss_venv
    /tmp/swd6_viss_venv/bin/pip install -q grpcio grpcio-tools
  fi
fi

mkdir -p /tmp/swd6_viss_stubs
cp apps/vehicle_data_app/protos/VISSv3.0.proto /tmp/swd6_viss_stubs/VISSv3_0.proto
/tmp/swd6_viss_venv/bin/python -m grpc_tools.protoc -I/tmp/swd6_viss_stubs \
  --python_out=/tmp/swd6_viss_stubs --grpc_python_out=/tmp/swd6_viss_stubs /tmp/swd6_viss_stubs/VISSv3_0.proto
touch /tmp/swd6_viss_stubs/__init__.py

pkill -f "viss_bridge\.py --source synthetic" 2>/dev/null || true
PYTHONPATH=/tmp/swd6_viss_stubs /tmp/swd6_viss_venv/bin/python -u \
  apps/tools/viss-bridge/viss_bridge.py \
  --source synthetic --listen 127.0.0.1:50052 --rate 10 --shutdown-park-timeout 0 -v \
  >/tmp/swd6_viss_bridge.log 2>&1 &
python3 -c 'import socket,time; e=time.time()+5
while time.time()<e:
    try: socket.create_connection(("127.0.0.1",50052),1).close(); print("VISS_BRIDGE_50052_READY"); break
    except OSError: time.sleep(0.15)'
```

**준비 3단계. `swd6_hmi_launcher` 컨테이너 기동 및 생존 확인** — X11 디스플레이 `:99`에 HMI 런처를 띄우고 4초 후 `Running == true`를 확인합니다.
```bash
docker run -d --name swd6_hmi_launcher --network host \
  -e DISPLAY=:99 -e LIBGL_ALWAYS_SOFTWARE=1 -e HOME=/tmp -e XDG_CONFIG_HOME=/cfg \
  -v /tmp/.X11-unix:/tmp/.X11-unix -v "${HMI_XDG}:/cfg:rw" \
  -v /tmp/swd6_launcher_cfg.json:/app/config/launcher_config.json:ro \
  "${HMI_IMG}"
sleep 4
echo "HMI_LAUNCHER_RUNNING=$(docker inspect -f '{{.State.Running}}' swd6_hmi_launcher)"
```

### 2.1 HMIApp 21건 한눈에 보기 요약 표

| ID | SWRS ID | 핵심 검증 내용 | 주요 도구 / API | 판정 기준 |
|---|---|---|---|---:|
| `TC_HMI_SW_QUAL_001` | `SWRS_HMI_FR_001` | 자율주행 토픽 시각화 및 RViz2 패널 전환 (1단계 Xvfb; `rviz2-agl` 실컨테이너 2단계 이연) | `hmi-x11` + `:9091/status` | PASS |
| `TC_HMI_SW_QUAL_002` | `SWRS_HMI_FR_002` | rosbridge WS 단절 시 2초 재연결·3초 settle·재구독 | `:9091/disconnect` | PASS |
| `TC_HMI_SW_QUAL_003` | `SWRS_HMI_FR_003` | FourZoneLayout·앱 가시성 토글·한글 가상 키보드 | `hmi-x11` + `app_visibility.json` | PASS |
| `TC_HMI_SW_QUAL_004` | `SWRS_HMI_FR_005, IF_003` | 수명주기·진단·차량 데이터 대시보드·VISSv3.0 gRPC 합성 스트림 구독 | `hmi-x11` + `viss_bridge(:50052)` | PASS |
| `TC_HMI_SW_QUAL_005` | `SWRS_HMI_FR_006, IF_002` | OTA Monitor 앱 목록 조회 및 업데이트 실행 | `hmi-x11` + `:9091/status` | PASS |
| `TC_HMI_SW_QUAL_006` | `SWRS_HMI_FR_004` | 표준 Flutter Android APK 패키징 호환 *(TODO 보류)* | Python 정적 검사 | PASS |
| `TC_HMI_SW_QUAL_007` | `SWRS_HMI_ST_001` | 상태 검증: `INIT` | `hmi-x11 shot` | PASS |
| `TC_HMI_SW_QUAL_008` | `SWRS_HMI_ST_002` | 상태 검증: `DISCONNECTED` | 오프라인 기동 + `shot` | PASS |
| `TC_HMI_SW_QUAL_009` | `SWRS_HMI_ST_003` | 상태 검증: `CONNECTING` | `:9091/start` + `/status` | PASS |
| `TC_HMI_SW_QUAL_010` | `SWRS_HMI_ST_004` | 상태 검증: `CONNECTED` | `:9091/broadcast/nominal` | PASS |
| `TC_HMI_SW_QUAL_011` | `SWRS_HMI_ST_005` | 상태 검증: `RECONNECTING` | `:9091/disconnect?sec=4.5` | PASS |
| `TC_HMI_SW_QUAL_012` | `SWRS_HMI_ST_006` | 상태 검증: `ERROR_NOTICE` | `:9091/broadcast/fatal` + `diff` | PASS |
| `TC_HMI_SW_QUAL_013` | `SWRS_HMI_TR_001` | 전이: `INIT → DISCONNECTED` | 오프라인 기동 확인 | PASS |
| `TC_HMI_SW_QUAL_014` | `SWRS_HMI_TR_002` | 전이: `DISCONNECTED → CONNECTING` | `:9091/start` + `/status` | PASS |
| `TC_HMI_SW_QUAL_015` | `SWRS_HMI_TR_003` | 전이: `CONNECTING → CONNECTED` | 3초 settle + `sub_topics` | PASS |
| `TC_HMI_SW_QUAL_016` | `SWRS_HMI_TR_004` | 전이: `CONNECTED → RECONNECTING` | `:9091/disconnect` | PASS |
| `TC_HMI_SW_QUAL_017` | `SWRS_HMI_TR_005` | 전이: `RECONNECTING → CONNECTED` | 재구독 확인 | PASS |
| `TC_HMI_SW_QUAL_018` | `SWRS_HMI_IF_001` | 외부 인터페이스: `IF_ROSBRIDGE_WS` | MMF/HMI 토픽 교집합 | PASS |
| `TC_HMI_SW_QUAL_019` | `SWRS_HMI_IF_004` | 외부 인터페이스: `IF_AGL_SHELL` | ARM64 실보드 전용 | BLOCKED |
| `REV_HMI_QUAL_001` | `SWRS_HMI_NFR_001` | 7대 핵심 Flutter 앱 정적 분석·`pubspec.lock` 감사 | `pub-get.sh` + `flutter analyze` | PASS |
| `REV_HMI_QUAL_002` | `SWRS_HMI_ST_007, TR_006` | HMI 런처 종료 안전성·크래시 0건·소켓 정리 | `docker stop` + 로그 + 정리 | PASS |

---

### 2.2 HMIApp 개별 테스트 케이스 상세 절차 및 실행 명령 (21건)

#### `TC_HMI_SW_QUAL_001` — 자율주행 토픽 시각화 및 RViz2 패널 제어

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_001` / `SWRS_HMI_FR_001` |
| **사전 조건** | 2.0 준비 1~3단계 완료 (`Xvfb :99 1920x1080x24`, `swd6_hmi_launcher` 실행 중; 1단계 x86_64 Xvfb 범위이며 `rviz2-agl` 실컨테이너 제어는 2단계 AGL 타깃 이연) |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: ① `diff_ratio(Home→ADSW) > 0.01` AND ② `diff_ratio(ADSW→RViz2) > 0.01` AND ③ `len(sub_topics) >= 4` *(1단계 x86_64 Xvfb 패널 전환·토픽 수신 범위; `rviz2-agl` 실컨테이너 제어는 2단계 AGL 타깃 이연)*<br>**FAIL**: 패널 화면 미전환(`diff_ratio <= 0.01`) 또는 구독 토픽 4종 미만 |

**1단계. Mock WS `:9090` 연결·노미널 브로드캐스트 및 홈 기준 스크린샷 캡처** — WS 리스너를 켜고 4.2초 안정화 후 홈 화면(`hmi_home.png`)을 캡처합니다.
```bash
curl -s -X POST http://127.0.0.1:9091/start >/dev/null && sleep 4.2
curl -s -X POST http://127.0.0.1:9091/broadcast/nominal >/dev/null
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_home.png"
```

**2단계. ADSW Monitor 패널 `(41, 169)` 클릭 전환 및 화면 diff(`> 0.01`) 계측** — AppRail ADSW 아이콘 클릭 후 홈 화면과 픽셀 변화율을 확인합니다.
```bash
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 41 --y 169 --pause 1.2
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_05_adsw_panel.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 diff \
  --before "${HMI_SHOT}/hmi_home.png" --after "${HMI_SHOT}/hmi_05_adsw_panel.png"
```

**3단계. RViz2 Panel `(41, 344)` 클릭 전환·diff 계측 및 구독 토픽 `>= 4종` 확인** — RViz2 전환 diff와 `:9091/status` 내 구독 토픽 개수를 검증합니다.
```bash
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 41 --y 344 --pause 1.2
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_06_rviz2_panel.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 diff \
  --before "${HMI_SHOT}/hmi_05_adsw_panel.png" --after "${HMI_SHOT}/hmi_06_rviz2_panel.png"
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print("sub_count=",len(d["sub_topics"])); assert len(d["sub_topics"])>=4'
```

#### `TC_HMI_SW_QUAL_002` — rosbridge WS 단절 시 2초 폴링 재연결·3초 settle·재구독

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_002` / `SWRS_HMI_FR_002` |
| **사전 조건** | Mock rosbridge(`:9090`) 연결 완료 (`CONNECTED`) |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `session_count >= 2` AND `connected_clients >= 1` AND 재연결 후 `len(sub_topics) >= 1`<br>**FAIL**: 재연결 실패(`connected_clients == 0`) 또는 세션 수 증가 없음 |

**1단계. 4.5초 단절·재기동(`/disconnect?sec=4.5`) 트리거** — 기존 세션 확인 후 `:9090`을 4.5초 끊었다가 다시 열고 4.2초 settle 대기합니다.
```bash
curl -s http://127.0.0.1:9091/status && echo
curl -s -X POST "http://127.0.0.1:9091/disconnect?sec=4.5" && echo
sleep 4.2
```

**2단계. 재연결 세션 수(`>= 2`) 및 자동 재구독 검증** — `:9091/status`를 조회해 세션 증가와 토픽 재구독을 확인합니다.
```bash
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d); assert d["session_count"]>=2 and d["connected_clients"]>=1 and len(d["sub_topics"])>=1'
```

#### `TC_HMI_SW_QUAL_003` — FourZoneLayout 셸, 앱 가시성 토글 및 한글 가상 키보드

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_003` / `SWRS_HMI_FR_003` |
| **사전 조건** | `CONNECTED` 상태, `Xvfb :99 (1920x1080x24)`, `${HMI_XDG}` 컨테이너 `/cfg`에 rw 마운트됨 |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: ① 토글 1회 후 `ota_monitor` 가시성이 반전되어 `app_visibility.json`에 즉시 반영 AND ② 토글 복원 후 최종 상태가 초기 상태와 일치 AND ③ `diff_vkb_open > 0.005` AND ④ `diff_vkb_hangul > 0.001`<br>**FAIL**: `app_visibility.json` 미갱신, 가상 키보드 미표출, 또는 한글 조합 입력 diff 미달 |

> **v0.3.0 기본 동작**: `kDefaultDisabled = {}` 이므로 신규 설치 시 `ota_monitor`를 포함한 모든 앱이 기본 활성이다. 이 절차는 현재 상태를 먼저 읽고 토글이 양방향으로 동작하는지 검증한 뒤 원래 상태로 복원한다.

**1단계. 현재 `ota_monitor` 가시성 상태 기록 및 Manage Apps 토글 왕복 검증** — 초기 상태 확인 → `[:::]` `(1235,33)` → 스위치 `(1225,318)` 클릭 → 상태 반전 확인 → 다시 토글 → 복원 확인 → Back `(40,33)` → Home `(41,110)`.
```bash
# 초기 상태 읽기 (파일 없으면 모든 앱 활성 = v0.3.0 기본)
OTA_PREV="$(python3 -c '
import json, os, sys
p = os.environ["HMI_XDG"] + "/hmi_launcher/app_visibility.json"
try:
    d = json.load(open(p))
    print("disabled" if "ota_monitor" in d.get("disabled", []) else "enabled")
except FileNotFoundError:
    print("enabled")
')"
echo "ota_monitor 초기 상태: ${OTA_PREV}"

# Manage Apps 열기 (상단바 [:::] 버튼)
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 1235 --y 33 --pause 1.0

# 1회 토글 — ota_monitor 스위치 (알파벳 순 4번째 앱, v0.3.0 기준 참고 좌표)
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 1225 --y 318 --pause 0.8

# 상태가 반전됐는지 검증
python3 - <<PY
import json, os
p = os.environ["HMI_XDG"] + "/hmi_launcher/app_visibility.json"
prev = "${OTA_PREV}"
try:
    d = json.load(open(p))
    now = "disabled" if "ota_monitor" in d.get("disabled", []) else "enabled"
except FileNotFoundError:
    now = "enabled"
print(f"토글 후 상태: {now}")
assert now != prev, f"토글이 작동하지 않음 — 상태가 {prev} 그대로"
print("TOGGLE_OK")
PY

# 다시 토글하여 복원
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 1225 --y 318 --pause 0.8

# 복원 확인
python3 - <<PY
import json, os
p = os.environ["HMI_XDG"] + "/hmi_launcher/app_visibility.json"
prev = "${OTA_PREV}"
try:
    d = json.load(open(p))
    now = "disabled" if "ota_monitor" in d.get("disabled", []) else "enabled"
except FileNotFoundError:
    now = "enabled"
print(f"복원 후 상태: {now}")
assert now == prev, f"복원 실패 — {prev} → {now}"
print("RESTORE_OK")
PY

# Manage Apps 닫기 (Back 버튼) → Home
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 40 --y 33 --pause 0.8
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 41 --y 110 --pause 1.0
```

**2단계. Settings 진입 및 입력 필드 포커스로 가상 키보드 표출(`diff > 0.005`) 확인** — Settings `(845,385)` 및 입력 필드 `(300,316)` 클릭 전후 diff를 계측합니다. *(v0.3.0 기준: OTA Monitor 포함 7-앱 그리드 기준 참고 좌표. 앱 수가 다르면 위치가 달라질 수 있음.)*
```bash
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 845 --y 385 --pause 1.0
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_13a_settings.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 300 --y 316 --pause 0.8
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_13_vkeyboard_open.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 diff \
  --before "${HMI_SHOT}/hmi_13a_settings.png" --after "${HMI_SHOT}/hmi_13_vkeyboard_open.png"
```

**3단계. 가상 키보드 `'한' → 'ㅎ' → 'ㅏ' → 'ㄴ'` 클릭 및 한글 조합 diff(`> 0.001`) 확인** — X11 고정 버튼 좌표 클릭 후 `hmi_14_vkeyboard_hangul.png` 변화율을 확인합니다.
```bash
for xy in "302:675:0.4" "640:547:0.25" "1046:547:0.25" "233:547:0.6"; do
  X="${xy%%:*}"; REST="${xy#*:}"; Y="${REST%%:*}"; P="${REST#*:}"
  python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x "$X" --y "$Y" --pause "$P"
done
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_14_vkeyboard_hangul.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 diff \
  --before "${HMI_SHOT}/hmi_13_vkeyboard_open.png" --after "${HMI_SHOT}/hmi_14_vkeyboard_hangul.png"
```

#### `TC_HMI_SW_QUAL_004` — 수명주기·진단·차량 데이터 대시보드 및 VISSv3.0 gRPC 실시간 표출

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_004` / `SWRS_HMI_FR_005, SWRS_HMI_IF_003` |
| **사전 조건** | `CONNECTED` 상태, 2.0 준비 2-1단계의 `viss_bridge.py --source synthetic (:50052)` 기동 중, `VISSv3.0.proto` 접근 가능 *(물리 CAN/OBD 하드웨어 입력 및 실차 `viss-server :5443` 연계는 2단계 실차 이연)* |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: ① 3개 패널 전환 모두 `diff > 0.01` AND ② Vehicle Data `SUBSCRIBE (1173,120)` 클릭 후 스트림 화면 변화 `diff_veh_viss_stream > 0.01` (`● 연결됨`·`RESUBSCRIBE`·수신 로그 표출) AND ③ `/tmp/swd6_viss_bridge.log`에 `subscriptionId=bridge-...` 및 송출 이벤트 `>= 10건` 기록 AND ④ MMF 진단/수명주기 2토픽 구독·`viss_bridge.py` AST·`VISSv3.0.proto` 확인<br>**FAIL**: 패널 전환 실패, `SUBSCRIBE` 스트리밍 무반응(`diff <= 0.01` 또는 이벤트 10건 미만), 필수 토픽 미구독, 또는 브리지·proto 누락 |

**1단계. Lifecycle Monitor `(41,286)` 전환·`/broadcast/lfc` 송신·화면 diff(`> 0.01`) 확인** — 전환 전 화면 대비 Lifecycle 패널 렌더링 변화를 확인합니다.
```bash
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_pre_lfc.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 41 --y 286 --pause 1.0
curl -s -X POST http://127.0.0.1:9091/broadcast/lfc >/dev/null && sleep 1.0
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_07_lfc_panel.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 diff --before "${HMI_SHOT}/hmi_pre_lfc.png" --after "${HMI_SHOT}/hmi_07_lfc_panel.png"
```

**2단계. Vehicle Data `(41,402)` 전환·`SUBSCRIBE (1173,120)` 실시간 gRPC 스트림 수신 및 Diagnostic Monitor `(41,228)` 전환 확인** — Vehicle Data 패널 전환 후 `SUBSCRIBE` 버튼(`(1173,120)`)을 클릭해 2.8초간 `viss_bridge.py(:50052)` 실시간 데이터를 수신하고, `hmi_08b_vehicle_data_streaming.png`의 `diff > 0.01` 및 Diagnostic Monitor 전환 `diff > 0.01`을 확인합니다 (`Diagnostic Notifications` 아코디언은 `TC_HMI_SW_QUAL_012`에서 펼칩니다).
```bash
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 41 --y 402 --pause 1.2
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_08_vehicle_data.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 diff --before "${HMI_SHOT}/hmi_07_lfc_panel.png" --after "${HMI_SHOT}/hmi_08_vehicle_data.png"

python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 1173 --y 120 --pause 2.8
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_08b_vehicle_data_streaming.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 diff --before "${HMI_SHOT}/hmi_08_vehicle_data.png" --after "${HMI_SHOT}/hmi_08b_vehicle_data_streaming.png"

python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 41 --y 228 --pause 1.5
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_09_diag_normal.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 diff --before "${HMI_SHOT}/hmi_08_vehicle_data.png" --after "${HMI_SHOT}/hmi_09_diag_normal.png"
```

**3단계. MMF 토픽 구독, `viss_bridge.py` 구독 세션(`subscriptionId`)·송출 이벤트(`>= 10건`) 및 AST·proto 확인** — rosbridge 구독 토픽 2종, `/tmp/swd6_viss_bridge.log` 내 실시간 스트림 송출 실적, `viss_bridge.py` AST 및 `VISSv3.0.proto`를 검증합니다.
```bash
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; s=json.load(sys.stdin)["sub_topics"]; assert "/mmf/lifecyclemgr/LifecycleDiagReport" in s and "/mmf/diagnosticmgr/DiagnosticNotification" in s; print("TOPICS_OK")'
python3 - <<'PY'
import ast, re
from pathlib import Path

vb = Path("apps/tools/viss-bridge/viss_bridge.py")
ast.parse(vb.read_text(encoding="utf-8"), filename=str(vb))
assert Path("apps/vehicle_data_app/protos/VISSv3.0.proto").exists()

log = Path("/tmp/swd6_viss_bridge.log").read_text(encoding="utf-8", errors="replace")
sub_m = re.search(r"subscriptionId=(bridge-[^\s]+)", log)
evs = [int(x) for x in re.findall(r"총\s*(\d+)\s*이벤트", log) + re.findall(r"\[\s*(\d+)\]\s+speed=", log)]
sent = max(evs, default=0)
print("VISS_SUB_ID=", sub_m.group(1) if sub_m else "", "EVENTS_SENT=", sent)
assert sub_m and sent >= 10
print("VISS_BRIDGE_STREAM_AND_PROTO_OK")
PY
```

#### `TC_HMI_SW_QUAL_005` — OTA Monitor 앱 목록 조회 및 업데이트 실행

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_005` / `SWRS_HMI_FR_006, SWRS_HMI_IF_002` |
| **사전 조건** | `ota_monitor` 가 Manage Apps 에서 활성 상태 (v0.3.0 기본 — `kDefaultDisabled = {}`) + Mock rosbridge `:9090` 동작 중 |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `diff_ota_vs_home > 0.01` AND `:9091/status` `pub_topics`에 `GetAppList`와 `SetAppUpdate` 모두 존재<br>**FAIL**: 패널 미전환 또는 `GetAppList`/`SetAppUpdate` 발행 패킷 누락 |

**1단계. Home 복귀 → OTA Monitor 홈 카드 진입 → Refresh `(137,255)` 및 diff(`> 0.01`) 확인** — OTA 패널 진입 및 앱 목록 조회 패킷 트리거를 수행합니다. *(v0.3.0 기준: OTA Monitor 는 알파벳 순 4번째 앱으로 1920×1080 그리드 행 0·열 3에 위치. 참고 좌표 `(1145,236)` — 실제 렌더링에 따라 ±30px 차이 가능. `HMI_LAUNCHER_IMAGE` 로 다른 이미지를 쓰거나 앱 수가 다르면 좌표가 달라질 수 있음.)*
```bash
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 41 --y 110 --pause 0.8
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_pre_ota.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 1145 --y 236 --pause 4.0
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 137 --y 255 --pause 1.8
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_15_ota_panel.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 diff \
  --before "${HMI_SHOT}/hmi_pre_ota.png" --after "${HMI_SHOT}/hmi_15_ota_panel.png"
```

**2단계. `sample-app` `(240,385)` 선택 → 스크롤 → Send `(765,568)` 클릭 및 발행 검증** — `:9091/status`에서 `GetAppList`, `SetAppUpdate` 두 publish 토픽을 검증합니다.
```bash
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 240 --y 385 --pause 0.5
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 scroll --x 1050 --y 400 --button 5 --ticks 18
sleep 0.5
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 765 --y 568 --pause 1.5
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; p=json.load(sys.stdin)["pub_topics"]; print(p); assert "/mmf/otamanager/otaactor_service/GetAppList" in p and "/mmf/otamanager/otaactor_service/SetAppUpdate" in p'
```

#### `TC_HMI_SW_QUAL_006` — 표준 Flutter Android APK 패키징 호환 *(TODO 보류 · 현행 유지)*

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_006` / `SWRS_HMI_FR_004` |
| **사전 조건** | `apps/` 7대 핵심 앱 소스 접근 가능 *(참고: `TODO_SWD6_001` 등록·현행 정적 검사 유지 항목)* |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: Android 보유 앱 `>= 1종` 탐지 AND 표준 Gradle/Manifest 완비 AND 비표준 차량 API 히트 **0건**<br>**FAIL**: Gradle/Manifest 누락 또는 차량 비표준 API 의존 검출 |

**1단계. Android 보유 핵심 앱 탐지 및 Gradle·비표준 API 0건 정적 검사** — `adsw_monitor`, `vehicle_data_app` Gradle 완비 및 차량 전용 API 미사용을 검증합니다.
```bash
python3 - <<'PY'
import re
from pathlib import Path
root = Path("apps")
apps = ["hmi_launcher", "adsw_monitor", "diag_monitor", "lfc_monitor", "ota_monitor", "rviz2_panel", "vehicle_data_app"]
found = [a for a in apps if (root / a / "android").is_dir()]
print("android apps:", found)
for a in found:
    assert (root / a / "android/app/build.gradle").exists() or (root / a / "android/app/build.gradle.kts").exists()
    assert (root / a / "android/settings.gradle").exists() or (root / a / "android/settings.gradle.kts").exists()
    assert (root / a / "android/app/src/main/AndroidManifest.xml").exists()
hits = [str(p) for a in found for sub in (root/a/"android", root/a/"lib") if sub.exists() for p in sub.rglob("*") if p.is_file() and p.suffix in (".dart",".kt",".java",".gradle",".kts",".xml") and re.search(r"CarPropertyManager|android\.car\.|VehiclePropertyIds", p.read_text(errors="ignore"))]
print("car api hits:", hits)
assert len(found) >= 1 and len(hits) == 0
PY
```

#### `TC_HMI_SW_QUAL_007` — 상태 검증: `INIT`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_007` / `SWRS_HMI_ST_001` |
| **사전 조건** | `Xvfb :99`, `swd6_hmi_launcher` 기동 완료 + Mock WS `:9090` 1회 이상 연결 완료 |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `non_black_ratio > 0.01` AND `session_count >= 1` AND `Running == true`<br>**FAIL**: 검은 화면(`<= 0.01`) 또는 초기화 크래시 |

**1단계. 초기화 UI 렌더링(`non_black_ratio > 0.01`), 세션 수립 및 컨테이너 생존 확인** — X11 캡처와 `:9091/status`를 확인합니다.
```bash
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_07_init_check.png"
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d); assert d["session_count"]>=1'
test "$(docker inspect -f '{{.State.Running}}' swd6_hmi_launcher)" = "true"
```

#### `TC_HMI_SW_QUAL_008` — 상태 검증: `DISCONNECTED`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_008` / `SWRS_HMI_ST_002` |
| **사전 조건** | `:9090` Mock rosbridge 중지 상태 |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: 오프라인 기동 중 크래시 없이 `Running == true` AND `non_black_ratio > 0.01`<br>**FAIL**: 오프라인 시 컨테이너 종료 또는 검은 화면 |

**1단계. `:9090` 중지 상태에서 4초 대기 및 오프라인 렌더링·생존 확인** — `/stop` 후 `hmi_01_disconnected.png` 비흑색 픽셀 비율이 `> 0.01`임을 확인합니다.
```bash
curl -s -X POST http://127.0.0.1:9091/stop >/dev/null
sleep 4
echo "RUNNING_OFFLINE=$(docker inspect -f '{{.State.Running}}' swd6_hmi_launcher)"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_01_disconnected.png"
```

#### `TC_HMI_SW_QUAL_009` — 상태 검증: `CONNECTING`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_009` / `SWRS_HMI_ST_003` |
| **사전 조건** | `DISCONNECTED` 상태 (`008` 직후) |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `ws_listening == true` AND `connected_clients == 1` (단일 WS 소켓 연결)<br>**FAIL**: 연결 미수립(`0`) 또는 다중 소켓(`>= 2`) |

**1단계. `:9090` 리스너 오픈 후 단일 WS 소켓(`connected_clients == 1`) 확인** — `/start` 호출 3초 후 클라이언트 접속 수를 검증합니다.
```bash
curl -s -X POST http://127.0.0.1:9091/start >/dev/null && sleep 3
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d); assert d["ws_listening"] and d["connected_clients"]==1'
```

#### `TC_HMI_SW_QUAL_010` — 상태 검증: `CONNECTED`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_010` / `SWRS_HMI_ST_004` |
| **사전 조건** | `CONNECTING` 완료 직후 (`009` 직후) |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `len(sub_topics) >= 1` AND `hmi_02_connected.png` `non_black_ratio > 0.01`<br>**FAIL**: 구독 토픽 0건 또는 렌더링 실패 |

**1단계. 노미널 MMF 토픽 송신 후 `CONNECTED` 렌더링 및 구독 확인** — 4.2초 대기 뒤 스크린샷 비율과 `sub_topics` 개수를 확인합니다.
```bash
curl -s -X POST http://127.0.0.1:9091/broadcast/nominal >/dev/null && sleep 4.2
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_02_connected.png"
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print("sub_topics=",len(d["sub_topics"])); assert len(d["sub_topics"])>=1'
```

#### `TC_HMI_SW_QUAL_011` — 상태 검증: `RECONNECTING`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_011` / `SWRS_HMI_ST_005` |
| **사전 조건** | `CONNECTED` 상태 (`010` 직후) |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `session_count >= 2` AND `connected_clients >= 1` AND `len(sub_topics) >= 1`<br>**FAIL**: 세션 증가 실패 또는 재구독 누락 |

**1단계. 4.5초 단절·복구 실행 후 재연결 화면 캡처 및 세션/재구독 검증** — `hmi_03_reconnected.png` 캡처 및 `/status` 세션 증가를 확인합니다.
```bash
curl -s -X POST "http://127.0.0.1:9091/disconnect?sec=4.5" >/dev/null && sleep 4.2
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_03_reconnected.png"
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d); assert d["session_count"]>=2 and len(d["sub_topics"])>=1'
```

#### `TC_HMI_SW_QUAL_012` — 상태 검증: `ERROR_NOTICE`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_012` / `SWRS_HMI_ST_006` |
| **사전 조건** | `CONNECTED` 상태 + Diagnostic Monitor 패널 진입 가능 |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `DiagnosticNotification` 구독 AND `/broadcast/fatal` `sent >= 1` AND `diff_diag_fatal > 0.002`<br>**FAIL**: FATAL 미전송 또는 오류 배너 화면 변화 없음 |

**1단계. Diagnostic Monitor `(41,228)` 열기·아코디언 `(400,115)` 펼침 및 정상 기준 캡처** — FATAL 주입 직전 화면을 캡처합니다.
```bash
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 41 --y 228 --pause 1.5
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 click --x 400 --y 115 --pause 0.6
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_09_diag_normal.png"
```

**2단계. `FATAL(status=2)` 알림 브로드캐스트 및 오류 배너 diff(`> 0.002`) 검증** — FATAL 주입 후 1.5초 뒤 캡처하고 픽셀 변화율을 검증합니다.
```bash
curl -s -X POST http://127.0.0.1:9091/broadcast/fatal && echo
sleep 1.5
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_04_error_notice.png"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 diff \
  --before "${HMI_SHOT}/hmi_09_diag_normal.png" --after "${HMI_SHOT}/hmi_04_error_notice.png"
```

#### `TC_HMI_SW_QUAL_013` — 전이: `INIT → DISCONNECTED`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_013` / `SWRS_HMI_TR_001` |
| **사전 조건** | `:9090` 미기동 상태 (`POST :9091/stop`) |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `Running == true` AND `non_black_ratio > 0.01`<br>**FAIL**: 오프라인 대기 진입 실패 또는 크래시 |

**1단계. `:9090` 닫힘 상태에서 오프라인 대기 전이·렌더링(`non_black_ratio > 0.01`) 확인** — 컨테이너 생존과 오프라인 초기 UI를 검증합니다.
```bash
curl -s -X POST http://127.0.0.1:9091/stop >/dev/null && sleep 4
test "$(docker inspect -f '{{.State.Running}}' swd6_hmi_launcher)" = "true"
python3 tests/swd6/swd6_hmi_mock.py hmi-x11 shot --out "${HMI_SHOT}/hmi_13_init_disc.png"
```

#### `TC_HMI_SW_QUAL_014` — 전이: `DISCONNECTED → CONNECTING`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_014` / `SWRS_HMI_TR_002` |
| **사전 조건** | `DISCONNECTED` 상태 (`013` 직후) |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `:9090` 오픈 후 `session_count > PREV_S` AND `connected_clients >= 1`<br>**FAIL**: 핸드셰이크 미수립 |

**1단계. 현재 세션 수 기록 → `:9090` 오픈 → 핸드셰이크 전이 검증** — `PREV_S`보다 세션 수가 증가했음을 확인합니다.
```bash
PREV_S="$(curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; print(json.load(sys.stdin)["session_count"])')"
curl -s -X POST http://127.0.0.1:9091/start >/dev/null && sleep 3.0
curl -s http://127.0.0.1:9091/status | python3 -c "import sys,json; d=json.load(sys.stdin); print(d); assert d['session_count'] > ${PREV_S} and d['connected_clients']>=1"
```

#### `TC_HMI_SW_QUAL_015` — 전이: `CONNECTING → CONNECTED`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_015` / `SWRS_HMI_TR_003` |
| **사전 조건** | `CONNECTING` 수립 직후 (`014` 직후) |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: 3초 settle 경과 후 `len(sub_topics) >= 1`<br>**FAIL**: settle 후 구독 토픽 0건 |

**1단계. 3초 settle 타이머 경과 대기 및 구독 토픽 송신 검증** — 4초 대기 뒤 `sub_topics >= 1`을 확인합니다.
```bash
sleep 4.0
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print("sub_topics_count=",len(d["sub_topics"])); assert len(d["sub_topics"])>=1'
```

#### `TC_HMI_SW_QUAL_016` — 전이: `CONNECTED → RECONNECTING`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_016` / `SWRS_HMI_TR_004` |
| **사전 조건** | `CONNECTED` 상태 |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: 단절 후 2초 폴링 루프로 `connected_clients >= 1` 자동 재접속 확인<br>**FAIL**: 단절 후 재접속 루프 미작동 |

**1단계. 강제 단절(`4.5s`) 후 자동 재접속(`connected_clients >= 1`) 검증** — `/disconnect?sec=4.5` 실행 후 재연결 상태를 확인합니다.
```bash
curl -s -X POST "http://127.0.0.1:9091/disconnect?sec=4.5" >/dev/null && sleep 3.5
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d); assert d["connected_clients"]>=1'
```

#### `TC_HMI_SW_QUAL_017` — 전이: `RECONNECTING → CONNECTED`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_017` / `SWRS_HMI_TR_005` |
| **사전 조건** | `RECONNECTING` 재접속 직후 (`016` 직후) |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `session_count >= 2` AND `len(sub_topics) >= 1` AND `/broadcast/nominal` 수신<br>**FAIL**: 재연결 후 재구독 누락 또는 브로드캐스트 수신 실패 |

**1단계. settle 대기 → 노미널 송신 → 재구독 유지 검증** — 재연결 세션에서도 토픽 구독 및 수신이 정상 동작함을 확인합니다.
```bash
sleep 4.0
curl -s -X POST http://127.0.0.1:9091/broadcast/nominal && echo
curl -s http://127.0.0.1:9091/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print("sessions=",d["session_count"],"subs=",len(d["sub_topics"])); assert d["session_count"]>=2 and len(d["sub_topics"])>=1'
```

#### `TC_HMI_SW_QUAL_018` — 외부 인터페이스: `IF_ROSBRIDGE_WS`

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_018` / `SWRS_HMI_IF_001` |
| **사전 조건** | `:9091/status`의 `sub_topics` + 표준 `/mmf/*` 계약 토픽 (선택: 환경변수 `MMF_CAPTURE_JSON` 지정 시 해당 MMF 캡처 JSON 반영) |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `len(hmi_subs) >= 1` AND MMF 토픽과의 교집합(`overlap`) `>= 1건`<br>**FAIL**: HMI 구독 토픽과 MMF 계약 토픽 간 교집합 0건 |

**1단계. HMI `sub_topics`와 MMF 토픽 교집합 계산 및 정합 검증** — 두 시스템 간 `/mmf/*` 계약 토픽 일치를 확인합니다.
```bash
STATUS_JSON="$(curl -sf http://127.0.0.1:9091/status)"
python3 - "${STATUS_JSON}" <<'PY'
import json, os, sys
from pathlib import Path
hmi_subs = set(json.loads(sys.argv[1])["sub_topics"])
mmf_cap_env = os.environ.get("MMF_CAPTURE_JSON", "")
mmf_cap = Path(mmf_cap_env) if mmf_cap_env else None
mmf_topics = {ln.split()[0] for ln in json.loads(mmf_cap.read_text())["ros2_topics"]} if (mmf_cap and mmf_cap.is_file()) else {"/mmf/domain/state", "/mmf/lifecyclemgr/LifecycleDiagReport", "/mmf/diagnosticmgr/DiagnosticNotification"}
overlap = sorted(hmi_subs & mmf_topics)
print("hmi_subs=", len(hmi_subs), "overlap=", overlap)
assert len(hmi_subs) >= 1 and len(overlap) >= 1
PY
```

#### `TC_HMI_SW_QUAL_019` — 외부 인터페이스: `IF_AGL_SHELL` [환경 제약: BLOCKED]

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `TC_HMI_SW_QUAL_019` / `SWRS_HMI_IF_004` |
| **사전 조건** | **ARM64 AGL Wayland 컴포지터 (`agl-shell gRPC :14005`)** 실보드 (x86_64/Xvfb는 `BLOCKED`) |
| **상세 판정 기준 (PASS / FAIL)** | **BLOCKED (x86_64 호스트)**: 포트 `:14005` 부재 확인 시 정당 `BLOCKED`<br>**PASS (ARM64 실보드)**: `ActivateApp` gRPC 수신 및 화면 `Active` 전환 |

**1단계. x86_64 호스트 내 `:14005` 부재 확인 (`BLOCKED` 사유 검증)** — AGL Shell gRPC 소켓 부재를 확인합니다.
```bash
echo "HOST_ARCH=$(uname -m)"
python3 -c 'import socket
try: socket.create_connection(("127.0.0.1", 14005), 1).close(); print("AGL_SHELL_14005_OPEN")
except OSError: print("AGL_SHELL_14005_ABSENT -> BLOCKED (ARM64 Wayland 전용)")'
```

#### `REV_HMI_QUAL_001` — 7대 핵심 Flutter 앱 정적 분석 및 `pubspec.lock` 무결성 감사

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `REV_HMI_QUAL_001` / `SWRS_HMI_NFR_001` |
| **사전 조건** | Docker 데몬 동작 + `HMI_BUILDER_IMG` (`registry.obigo.com/oss/oss-hmi-builder:x86-flutter3.32.5`, 빌드·정적분석 전용 툴체인) 준비 *(런타임 테스트 환경은 `Linux x86_64 Xvfb / oss-hmi-launcher`, `LauncherShell` 및 공통 로깅 `hmi_log` 포함)* |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: `pub-get.sh --check` `rc == 0` AND 7대 앱 전수 `No issues found!` (error/warning 0건)<br>**FAIL**: `pubspec.lock` 불일치 또는 정적 분석 이슈 1건 이상 |

**1단계. 7대 핵심 앱 `pubspec.lock` 일치 검증 (`pub-get.sh --check`)** — 종료 코드 `0`을 확인합니다.
```bash
CORE_APPS="hmi_launcher adsw_monitor diag_monitor lfc_monitor ota_monitor rviz2_panel vehicle_data_app"
bash apps/docker/script/pub-get.sh --check ${CORE_APPS}
```

**2단계. 빌더 컨테이너 내 7대 앱 `flutter pub get --enforce-lockfile` 및 `flutter analyze --no-pub` 전수 실행** — 7개 앱 모두 `"No issues found!"`가 출력되는지 확인합니다.
```bash
CORE_APPS="hmi_launcher adsw_monitor diag_monitor lfc_monitor ota_monitor rviz2_panel vehicle_data_app"
docker run --rm --entrypoint bash -v "$(pwd):/workspace:ro" "${HMI_BUILDER_IMG}" -c \
  'git config --global --add safe.directory /opt/flutter; rm -rf /tmp/w && cp -a /workspace/apps /tmp/w && for a in '"${CORE_APPS}"'; do echo "=== $a ==="; (cd /tmp/w/$a && flutter pub get --enforce-lockfile >/dev/null && flutter analyze --no-pub); done'
```

#### `REV_HMI_QUAL_002` — HMI 런처 종료 안전성·크래시 0건·소켓 정리 감사

| 항목 | 내용 |
|---|---|
| **ID / 관련 SWRS** | `REV_HMI_QUAL_002` / `SWRS_HMI_ST_007, SWRS_HMI_TR_006` |
| **사전 조건** | HMI 수명주기 캡처(`hmi_01`~`hmi_04`) 실행 완료 상태 |
| **상세 판정 기준 (PASS / FAIL)** | **PASS**: 크래시·디스플레이 오류 **0건** AND 4종 캡처 파일 존재 AND 컨테이너·`Xvfb`·Mock WS 정리 완료<br>**FAIL**: `SIGSEGV`/`SIGABRT`/`Failed to open display` 검출 또는 자원 정리 실패 |

**1단계. `docker stop -t 10` 종료 후 크래시 로그 0건 및 4종 캡처 파일 확인** — 로그 내 비정상 종료 키워드 부재와 PNG 4종 존재를 확인합니다.
```bash
docker stop -t 10 swd6_hmi_launcher || true
echo "STOP_EXIT=$(docker inspect -f '{{.State.ExitCode}}' swd6_hmi_launcher)"
docker logs swd6_hmi_launcher 2>&1 | grep -E "SIGSEGV|SIGABRT|Failed to open display" || echo "NO_CRASH_OK"
ls -lh "${HMI_SHOT}"/hmi_0[1-4]*.png
```

**2단계. 컨테이너·Mock rosbridge·`viss_bridge.py`·`Xvfb :99`·임시 XDG 볼륨 완전 정리** — 백그라운드 프로세스와 컨테이너 잔여물(컨테이너 내부에서 생성한 `/cfg` 파일 포함)이 0건이 되도록 정리합니다.
```bash
docker rm -f swd6_hmi_launcher 2>/dev/null || true
docker run --rm -v "${HMI_XDG}:/cfg" --entrypoint sh "${HMI_IMG}" -c 'rm -rf /cfg/*' 2>/dev/null || true
rm -rf "${HMI_XDG}"
pkill -f "viss_bridge\.py --source synthetic" 2>/dev/null || true
pkill -f "(^|/)python3 .*swd6_hmi_mock\.py hmi-rosbridge" 2>/dev/null || true
pkill -f "(^|/)Xvfb :99" 2>/dev/null || true
```
