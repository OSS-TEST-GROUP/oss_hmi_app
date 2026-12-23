# 주행 플로우 실행 가이드

CARLA 시뮬레이터 위에서 Autoware 로 자율주행을 수행하고, HMI 보드의 RViz 에서
목적지를 지정하며, `vehicle_data_app` 에서 VISS 신호 수신을 확인하는 절차를 정리한
문서입니다.

**2026-12 부터 차량 컴퓨트 쪽 조작은 전부 HMI 보드 런처의 LFC 화면에서 합니다.**
차량 컴퓨트에 ssh 로 들어가 스크립트를 돌릴 필요가 없습니다. 시뮬레이터 PC 에서는
CARLA 만 띄웁니다.

| | |
|---|---|
| 확인 기준 | `vehicle_data_app` 에서 **30개 이상** 신호 수신 |
| 실측 (2026-09-29) | **67개** — 기준의 2배 이상 |
| 최고 속도 | **50.1 km/h** (Town04-straight) · 41.2 km/h (Town04) |
| 작성 | 2026-09-29 · 갱신 2026-12-16 (LFC 기동 방식 반영) · 기재된 수치는 전부 실측값입니다 |

---

## 목차

- [0. 구성과 환경변수](#0-구성과-환경변수)
- [한 장 요약](#한-장-요약)
- [1. 기동 — 순서대로](#1-기동--순서대로)
- [2. 주행](#2-주행)
- [3. vehicle_data_app 신호 확인](#3-vehicle_data_app-신호-확인)
- [4. 주행 종료와 정리](#4-주행-종료와-정리)
- [5. 문제 해결](#5-문제-해결)
- [6. 설정 바꾸기 — 맵 · 속도](#6-설정-바꾸기--맵--속도)
- [7. 대안 구성 — 터미널 기동 · 다른 보드](#7-대안-구성--터미널-기동--다른-보드)
- [8. 관련 문서](#8-관련-문서)

---

## 0. 구성과 환경변수

구성은 장비 세 대에 걸쳐 있습니다.

```
  시뮬레이터 PC                 차량 컴퓨트                   HMI 보드
 ┌─────────────────────┐     ┌────────────────────────┐   ┌────────────────────┐
 │ oss_carla           │     │ Autoware (CARLA 용)    │   │ hmi_launcher       │
 │   CARLA 서버        │◀───▶│   *-decision-carla     │◀──│   LFC  시작 · 정지 │
 │   + Autoware 브릿지 │ DDS │   *-perception-carla   │   │   RViz             │
 │   + LiDAR 중계      │     │   *-control-carla      │──▶│     목적지 · AUTO  │
 │   + VISS 브릿지     │gRPC │                        │   │   vehicle_data_app │
 │       :50052        │────▶│ VISS 서버 :5443        │──▶│                    │
 │ view_ego.py         │     │  (MMF core)            │   │                    │
 └─────────────────────┘     │ adsw_manager           │   └────────────────────┘
                             │  (LFC 요청 → docker)   │
                             └────────────────────────┘
```

| 장비 | 역할 |
|---|---|
| **시뮬레이터 PC** | CARLA 시뮬레이터 · VISS 브릿지 · CARLA 화면. 어느 PC 든 될 수 있습니다 |
| **차량 컴퓨트** (자율주행 레퍼런스 보드) | Autoware 3파티션 · VISS 서버 (oss_multisw_framework MMF core) · adsw_manager |
| **HMI 보드** | 런처 · **LFC (Autoware 시작 · 정지)** · RViz · `vehicle_data_app` |

LFC 의 시작 · 정지는 차량 컴퓨트의 adsw_manager 가 받아 처리합니다. adsw_manager 는
`/opt/mmf/adsw/saved-service-list.yaml` 의 항목대로 컨테이너를 만들고 지웁니다. CARLA 용
Autoware 세 개는 이 목록의 `autoware-{decision,perception,control}-carla` 항목입니다.

> **이름 구분** — `autoware-decision` 처럼 `-carla` 가 없는 세 개는 평소 k3s 로 띄우는
> Autoware(K-City)입니다. CARLA 주행에는 **`-carla` 가 붙은 세 개**를 씁니다.

아래 명령은 장비 주소를 직접 쓰지 않고 다음 환경변수를 씁니다. **`<...>` 는 자기 환경의
장비 주소·계정·폴더로 바꿔 쓰십시오.**

| 변수 | 의미 | 예시 |
|---|---|---|
| `HPC` | 차량 컴퓨트 ssh 대상 (문제 해결 때만 씀) | `<사용자>@<차량 컴퓨트 IP>` |
| `VISS_ADDR` | VISS 서버 주소 (보통 차량 컴퓨트) | `<차량 컴퓨트 IP>:5443` |
| `DOMAIN` | ROS/DDS 도메인 — CARLA · Autoware · VISS 서버가 같아야 합니다 | `42` |
| `TOWN` | 타운 설정 이름 (`config/towns/<TOWN>.env`) | `CTrack` · `Town04` |
| `AW` | 시뮬레이터 PC 의 `autoware_bridge` 폴더 (`oss_carla` 기동 스크립트) | `<automotive_simulator>/my_carla/autoware_bridge` |

```bash
# 예시 — <> 는 자기 환경 값으로 바꿔 쓰십시오
export HPC=<사용자>@<차량 컴퓨트 IP> VISS_ADDR=<차량 컴퓨트 IP>:5443 DOMAIN=42 TOWN=CTrack
export AW=<automotive_simulator>/my_carla/autoware_bridge
```

> ⚠ **VISS 서버는 차량 신호를 `<시뮬레이터 PC IP>:50052` 에서 받도록 고정되어 있습니다**
> (차량 컴퓨트의 MMF compose `.env` 에 있는 `VISS_PROVIDER_GRPC_ADDRESS`). 시뮬레이터 PC 를 다른 장비로
> 바꾸면 이 값을 고치고 `mmf-core` 를 다시 띄워야 차량 신호(속도·기어)가 들어옵니다.
> 자율주행 신호(`Vehicle.ADS.*`)는 DDS 로 오므로 영향이 없습니다.

**준비물**

- **시뮬레이터 PC** — 주행에 꼭 필요한 것은 아래 셋뿐입니다.
  - `automotive_simulator` 저장소의 `my_carla/autoware_bridge` 폴더(`$AW`) — 기동 스크립트
  - 레지스트리 로그인: `docker login registry.obigo.com`
  - 디스크 약 45GB — `oss_carla` 이미지를 §1 ④ 의 기동 스크립트가 알아서 받습니다.
    VISS 브릿지 등 필요한 코드는 **이미지에 이미 들어 있으므로** 소스를 따로 받거나 빌드할
    필요가 없습니다.
  - `oss_hmi_app` 저장소(`apps/tools/viss-bridge/`)는 선택 도구(`check_ready.sh` 상태 점검,
    `view_ego.py` 화면)를 쓸 때만 필요합니다.
- **차량 컴퓨트** (한 번만):
  - Autoware 파티션 이미지 (`ghcr.io/oss-test-group/autoware-partition:adsw-*`)
  - `~/carla-autoware-test/autoware_bridge` — 파티션 기동 스크립트(`run/partition/aw-*.sh`)
  - `~/autoware_map/<TOWN>` — Autoware 맵
  - `/opt/mmf/adsw/saved-service-list.yaml` 에 `*-carla` 세 항목
- **(선택)** 시뮬레이터 PC 에서 CARLA 화면을 보거나 VISS 값을 명령행으로 확인할 때만 쓰는
  Python 환경 — §1 ④-1.

---

## 한 장 요약

| 순서 | 어디서 | 할 일 |
|---|---|---|
| ⓪ | HMI 보드 LFC | k3s `autoware-decision` · `-perception` · `-control` 이 **정지**인지 확인 (아니면 정지) |
| ① | HMI 보드 LFC | `autoware-decision-carla` **시작** → 약 1분 대기 |
| ② | HMI 보드 LFC | `autoware-perception-carla` **시작** → 약 1분 대기 |
| ③ | HMI 보드 LFC | `autoware-control-carla` **시작** → 약 1분 대기. **반드시 decision 다음** |
| ④ | 시뮬레이터 PC | `cd $AW && ROS_DOMAIN_ID=42 TOWN=CTrack ./run/start_oss_carla.sh` |
| ⑤ | HMI 보드 런처 | RViz · `vehicle_data_app` (IP `<차량 컴퓨트 IP>`, 포트 `5443`) 실행 |
| ⑥ | 시뮬레이터 PC | `docker exec -e TOWN=CTrack -e LEG=3 oss_carla /opt/oss-carla/run/drive_demo.sh` |

주행 방식:

| 목적 | 명령 (시뮬레이터 PC) |
|---|---|
| **자동** — C-Track 약 1km | `docker exec -e TOWN=CTrack -e LEG=3 oss_carla /opt/oss-carla/run/drive_demo.sh` |
| **자동** — Town04 1.2km | `docker exec -e TOWN=Town04 -e LEG=2 oss_carla /opt/oss-carla/run/drive_demo.sh` (맵을 Town04 로 바꾼 뒤, §6) |
| **수동** — HMI 보드 RViz 에서 직접 목적지를 지정 | `... /opt/oss-carla/run/drive_demo.sh --setup-only` 뒤 RViz 조작 |

두 방식 모두 ssh 없이 동작합니다 — Autoware ADAPI 는 같은 DDS 평면에서 직접
부르고, 차량 배치는 CARLA API 이기 때문입니다.

상태가 헷갈리면 시뮬레이터 PC 에서 점검 스크립트를 돌립니다. 빠진 항목과 조치 방법을
알려 줍니다.

```bash
cd apps/tools/viss-bridge
./check_ready.sh
```

---

## 1. 기동 — 순서대로

**전체가 정지된 상태에서만 ⓪~⑤ 를 모두 수행합니다.** 일부가 이미 떠 있으면 LFC 화면의
상태를 보고 빠진 것만 수행하시면 됩니다.

| 단계 | 어디서 | 재수행이 필요한 시점 |
|---|---|---|
| ⓪ 사전 확인 | HMI 보드 LFC | 차량 컴퓨트를 다른 용도로 쓰다가 돌아온 경우 |
| ① ~ ③ Autoware 3파티션 | HMI 보드 LFC | 파티션이 죽었거나 VISS 서버를 다시 띄운 경우 |
| ④ `oss_carla` 컨테이너 | 시뮬레이터 PC | 종료했거나 CARLA 가 죽은 경우 |
| ④-1 view_ego (선택) | 시뮬레이터 PC | ④ 를 재시작한 경우 (화면 확인용이며 주행에는 영향 없음) |
| ⑤ RViz · vehicle_data_app | HMI 보드 런처 | 보드를 재부팅한 경우 |

VISS 서버(`oss-mmf-core`)는 차량 컴퓨트에 항상 떠 있으므로 따로 띄우지 않습니다.

> **기동 순서: VISS 서버 → Autoware → CARLA.** Autoware 가 떠 있는 도메인에 VISS
> 서버(MMF core)가 나중에 붙으면 Autoware 쪽 CycloneDDS 가 segfault 로 죽습니다(실측).
> VISS 서버를 다시 띄웠다면 Autoware 세 개도 LFC 에서 정지 → 시작 하십시오.

### ⓪ HMI 보드 LFC — 사전 확인 (k3s Autoware 정지)

LFC 화면에서 `-carla` 가 **없는** `autoware-decision`, `autoware-perception`,
`autoware-control` 이 **정지** 상태인지 봅니다. 떠 있으면 세 개 모두 **정지**를 누릅니다.

같은 도메인에 Autoware 가 두 벌 뜨면 CPU 가 포화되고(실측 load 956) 신호가 섞입니다.

> LFC 의 정지는 차량 컴퓨트에 정지 표시(`/var/lib/oss-workload/<이름>.hold`)를 남깁니다.
> 그래서 k3s 나 adsw_manager 가 다시 띄우지 않고, 재부팅해도 정지가 유지됩니다.
> 다시 **시작**을 누르면 표시가 지워집니다.

> ⚠ **AUTOSAR AP(`oss-ap-core`)를 같은 ROS 도메인에 두면 안 됩니다.** AP 의 `servicecreator`
> 가 Autoware 와 같은 궤적 토픽(`/planning/scenario_planning/trajectory`)에 발행해, 빈 궤적을
> 받은 control 이 `Points is empty` 로 죽습니다(실측). AP 가 떠 있으면 먼저 멈추십시오.

> 런처 Settings 의 **워크로드 모드(docker / k3s)는 `-carla` 세 개와 상관이 없습니다.**
> 이 모드는 k3s 와 docker 를 오가는 항목(`docker_fallback`)에만 적용되고, `-carla` 는
> 언제나 docker 로 뜹니다. 어느 모드든 그대로 두셔도 됩니다.

### ① ~ ③ HMI 보드 LFC — Autoware 3파티션 시작

LFC 화면에서 아래 순서로 **시작**을 누릅니다. 하나 누를 때마다 **약 1분** 기다립니다.

1. `autoware-decision-carla`
2. `autoware-perception-carla`
3. `autoware-control-carla`

> ⚠ **control 은 반드시 decision 이 뜬 다음에 시작합니다.** control 이 운행 모드
> (`/system/operation_mode/state`)를 바뀔 때 한 번만 발행하는데, decision 의
> `scenario_selector` 가 그 뒤에 뜨면 받지 못합니다(TRANSIENT_LOCAL ↔ VOLATILE QoS 불일치).
> 그러면 경로를 줘도 궤적이 나오지 않습니다. 순서를 놓쳤다면 control 만 **정지 → 시작** 하면
> 됩니다. decision 을 다시 시작한 경우에도 control 을 이어서 다시 시작하십시오.

예전에 `start_split_board.sh` 가 해 주던 CARLA 용 설정은 각 파티션의 기동 스크립트
(`run/partition/aw-*.sh`)가 컨테이너를 만들 때마다 자동으로 넣습니다. 정지 → 시작을 반복해도
같은 설정으로 뜹니다.

| 파티션 | 자동으로 들어가는 것 |
|---|---|
| decision | 인지 스텁 · 출발 속도(engage_velocity 2.0) · 최고 속도 · 횡가속도 |
| perception | `concatenate_data` 제거 (중복 발행 방지) |
| control | 종방향 PID 출력 상한 2.5 · tf_repeater |

잘 떴는지 차량 컴퓨트에서 직접 보려면:

```bash
ssh $HPC 'docker ps --format "{{.Names}}  {{.Status}}" | grep carla'
# autoware-decision-carla / -perception-carla / -control-carla 세 개가 Up 이어야 합니다
```

### ④ 시뮬레이터 PC — CARLA + 브릿지 컨테이너

```bash
cd $AW
ROS_DOMAIN_ID=$DOMAIN TOWN=$TOWN ./run/start_oss_carla.sh
```

이미지가 없으면 `registry.obigo.com/oss/oss-carla:0.9.15-aw5` 를 받습니다. **약 45GB 라
처음에는 시간이 걸립니다.** `기동 대기 ..... ✅` 가 나올 때까지 1~3분 걸리며, 이전에 꺼진
`oss_carla` 가 남아 있으면 스크립트가 지우고 새로 띄웁니다.

**컨테이너 하나(`oss_carla`)에 네 가지가 함께 뜹니다.** 하나가 죽으면 컨테이너가 함께
내려가므로 반쪽만 살아 있는 상태가 생기지 않습니다.

| 구성 | 하는 일 |
|---|---|
| CARLA 서버 | 시뮬레이터 (포트 2000) |
| Autoware 브릿지 | CARLA 센서·차량 상태 ↔ Autoware 토픽 (DDS) |
| LiDAR 중계 | LiDAR 포인트클라우드를 Autoware 좌표계로 넘김 |
| **VISS 브릿지** (`viss_bridge.py`) | **속도·기어·페달·위치·VIN 같은 차량 신호**를 CARLA 에서 만들어 `:50052` 로 내놓음. 차량 컴퓨트의 VISS 서버가 여기에 접속해 받아 갑니다 |

> Autoware 는 자율주행 신호(`Vehicle.ADS.*`)만 줍니다. 차량 신호는 실차라면 ECU 가 주는
> 값이라 시뮬레이션에서는 VISS 브릿지가 대신 만듭니다. VISS 브릿지가 없으면
> `vehicle_data_app` 에 `Vehicle.ADS.*` 만 오고 속도·기어는 오지 않습니다(§3).

정상이면 기동 출력에 VISS 브릿지 줄이 `✅ :0.0.0.0:50052` 로 나옵니다. 로그는 컨테이너 안에
있습니다:

```bash
docker exec oss_carla tail -20 /tmp/viss_bridge.log
```

**이미지를 직접 빌드할 때** (주행만 할 때는 건너뛰십시오 — 브릿지 등의 코드를 고쳐 이미지를
새로 만들 때만 필요합니다) — `viss_bridge.py` · `view_ego.py` · `viss_gear.py` 와 VISS proto 는
`oss_hmi_app` 저장소(`apps/tools/viss-bridge/`, `apps/vehicle_data_app/protos/`)에 있고, 나머지는
`automotive_simulator` 에 있습니다. 그래서 `docker build` 를 바로 하지 않고, 두 저장소 파일을
모아 주는 스크립트로 빌드합니다. **이 파일들을 고쳤다면 이미지를 다시 빌드해야 반영됩니다.**

```bash
cd $AW
# 베이스 이미지 carla-aw-bridge:local 이 먼저 있어야 합니다 (docker/Dockerfile.bridge)
# 디스크 25GB 이상 필요 — CARLA 트리만 19GB 입니다
HMI=<oss_hmi_app 경로> ./docker/build-oss-carla.sh          # → oss-carla:local
IMAGE=oss-carla:local ./run/start_oss_carla.sh
```

> ⚠️ GPU 는 `--gpus` 가 아니라 **`--runtime=nvidia`** 로 넘깁니다. 스크립트가
> 그렇게 하고 있으니 직접 `docker run` 하실 때만 주의하시면 됩니다. `--gpus all`
> 로 띄우면 Ubuntu 22.04 컨테이너에서 Vulkan 초기화가 실패하고, UE4 가
> **아무 메시지 없이 종료**되어 원인을 찾기 어렵습니다(실측).

> CARLA 만 다시 띄울 때는 Autoware 를 건드리지 않으셔도 됩니다. 브릿지가 마지막 sim
> time 을 `/var/tmp/carla_clock/last_clock` 에 기록해 두고 다음 기동 시 이어받으므로
> `/clock` 이 되감기지 않습니다. 이 파일이 유실된 경우에만 Autoware 를 다시 시작해야 하며,
> 그 경우 `drive_demo.sh` 가 측위 이전에 이를 감지하여 중단시킵니다.

### ④-1 시뮬레이터 PC — CARLA 화면 (선택)

CARLA 화면은 관전용 뷰어 `view_ego.py` 로 봅니다. VISS 브릿지와는 관계없는 별도
스크립트이며, 호스트에서 돌리므로 Python 환경이 한 번 필요합니다.

```bash
# 처음 한 번 — carla 패키지는 Python 3.10 이하에서만 설치됩니다
cd apps/tools/viss-bridge
python3 -m venv .venv
./.venv/bin/pip install carla==0.9.15 pygame numpy
```

```bash
cd apps/tools/viss-bridge
./.venv/bin/python view_ego.py --role ego_vehicle
```

조작 키: `1`/`2`/`3` 시점 전환(후방·보닛·상단) · `ESC` 종료

화면으로 주행을 보기 위한 것이며 **주행 자체에는 필요하지 않습니다.** CARLA 를 다시 띄우면
뷰어는 스스로 종료되므로, 기동이 끝난 뒤 다시 켜십시오.

> ⚠ 차량을 직접 조종하는 다른 뷰어(BehaviorAgent 로 굴리는 스크립트 등)는 사용하지
> 마시기 바랍니다. Autoware 와 제어가 충돌합니다. 관전 전용은 `view_ego.py` 입니다.

### ⑤ HMI 보드 — 런처에서 RViz · vehicle_data_app 실행

런처 UI 에서 실행하시기 바랍니다. `docker start rviz2` 로 실행할 경우
**전체화면을 점유하여 다른 앱을 사용할 수 없습니다**(실측).

RViz 에서 차량이 맵의 도로 위에 제 방향으로 놓여 있으면 측위까지 된 것입니다. CARLA 만
띄운 직후에는 차량이 엉뚱한 곳에 보일 수 있는데, §2 의 `drive_demo.sh` 가 배치와 측위를
다시 하므로 신경 쓰지 않으셔도 됩니다.

`vehicle_data_app` 수신 화면에는 **IP 와 포트를 따로** 넣습니다. VISS 서버 주소
(`$VISS_ADDR`)를 넣으십시오 — IP 는 차량 컴퓨트 주소, 포트는 `5443`.
시뮬레이터 PC 의 `:50052` 는 VISS 브릿지라 MMF 를 거치지 않으므로 쓰지 않습니다.

경로를 바꿔 가며 보면 수신 로그가 경로별 구분선(`── 경로 ──`)과 함께 이어서 쌓입니다.

---

## 2. 주행

| | 자동 | 수동 |
|---|---|---|
| 목적지 지정 | 스크립트가 좌표로 지정 | RViz 에서 직접 지정 |
| 소요 시간 | 약 5분 (1km 안팎) | 조작 속도에 따름 |

### A. 자동 — 스크립트가 배치부터 목적지 도착까지 수행

```bash
docker exec -e TOWN=CTrack -e LEG=3 oss_carla /opt/oss-carla/run/drive_demo.sh
```

차량 배치와 측위부터 다시 수행하므로 차량의 현재 위치와 무관하게 동작합니다.
같은 명령을 다시 실행하면 처음부터 다시 달립니다.

> 스크립트는 `oss_carla` 컨테이너 안의 것을 쓰십시오. 시뮬레이터 PC 의 `$AW/run/drive_demo.sh`
> 를 직접 돌리려면 `autoware_bridge` 가 `-carla` 이름을 쓰는 최신 버전이어야 하고,
> `CONTROL_HOST=$HPC` 를 함께 줘야 합니다.

### B. 수동 — HMI 보드 RViz 에서 직접 수행

```bash
# 차량 배치와 측위만 수행합니다
docker exec -e TOWN=$TOWN oss_carla /opt/oss-carla/run/drive_demo.sh --setup-only
```

이후 **HMI 보드 화면**의 RViz 에서 목적지를 지정합니다(아래 참조).

### RViz 조작 방법

1. 상단의 **`2D Goal Pose`** 를 클릭합니다.
2. 지도에서 **클릭한 상태로 드래그**합니다 — 클릭 지점이 목표 위치, 드래그
   방향이 차량 진행 방향입니다.
3. **긴 초록색 궤적**이 새로 생성되는지 확인합니다.
4. **AUTO** 버튼을 클릭합니다.

> 궤적이 생성되지 않으면 목표 지점이 차선을 벗어났거나 방향이 반대인 경우입니다.
> 다시 지정하시기 바랍니다. 궤적이 없는 상태에서 AUTO 를 누르면
> `The target mode is not available` 로 거절됩니다.

### 경로 선택 — Town04 (맵을 Town04 로 바꾼 경우, §6)

| 타운 설정 | 거리 | 최고 속도 | 특징 |
|---|---|---|---|
| `Town04` | 1,120m | 41.2 km/h | 커브가 많습니다 |
| **`Town04-straight`** | 995m | **50.1 km/h** | 최소 회전반경 505m — 거의 직선입니다 |

검증된 목적지 (Town04):

| 거리 | 좌표 |
|---|---|
| 256m | `(-16.3, 52.3)` |
| 579m | `(-19.5, -261.6)` |
| **1,191m** | `(-474.6, -294.5)` |

목적지를 이어서 지정하려면 `--next` 를 씁니다. 주행 거리가 이어서 누적됩니다.

```bash
docker exec -e TOWN=Town04 -e LEG=2 oss_carla /opt/oss-carla/run/drive_demo.sh --next
```

### 주행 중 확인 사항

| 확인 위치 | 확인 내용 |
|---|---|
| 시뮬레이터 PC CARLA 창 | 차량 주행 상태 |
| HMI 보드 RViz | 궤적 · 차량 위치 |
| HMI 보드 `vehicle_data_app` | 신호 값 (§3 참조) |

---

## 3. vehicle_data_app 신호 확인

### 실측 결과 (2026-09-29)

| 구분 | 개수 |
|---|---|
| **값이 수신되는 신호** | **67개** |
| └ `Vehicle.ADS.*` (자율주행) | 41 |
| └ 차량 신호 (속도·페달·기어 등) | 26 |
| 값이 수신되지 않는 신호 | 9 |

### 대표 신호

**차량 신호 — 브릿지가 CARLA 에서 생성하여 gRPC 로 공급합니다**

```
Vehicle.Speed                                 Vehicle.Acceleration.Longitudinal
Vehicle.Chassis.Accelerator.PedalPosition     Vehicle.Chassis.Brake.PedalPosition
Vehicle.Powertrain.Transmission.SelectedGear  Vehicle.Powertrain.CombustionEngine.Speed
Vehicle.TraveledDistanceSinceStart            Vehicle.CurrentLocation.Latitude/Longitude
Vehicle.VehicleIdentification.VIN             Vehicle.TripDuration
```

**자율주행 신호 — Autoware 가 DDS 로 직접 공급합니다**

```
Vehicle.ADS.OperationMode.State.Mode          Vehicle.ADS.Route.RouteState
Vehicle.ADS.Planning.Trajectory.PointCount    Vehicle.ADS.Planning.Path
Vehicle.ADS.VehicleKinematics.Pose            Vehicle.ADS.Safety.MRM.Status
Vehicle.ADS.Safety.HazardStatus.Level         Vehicle.ADS.Diagnostics.GraphStatus
Vehicle.ADS.OperationMode.Availability.*      (7개)
```

### 값이 수신되지 않는 9개 (참고)

```
Vehicle.ADS.GnssInsOrientation                 Vehicle.ADS.Perception.DetectedObject.*
Vehicle.Body.Lights.DirectionIndicator.*       Vehicle.Body.Lights.Hazard.IsSignaling
Vehicle.Chassis.Axle.Row1.SteeringAngle        Vehicle.Powertrain.TractionBattery.*
```

인지(perception) 파티션을 스텁으로 대체한 구성이므로 검출 객체가 존재하지 않으며,
방향지시등과 배터리는 CARLA 에 대응하는 개념이 없거나 브릿지가 송출하지 않는
값입니다.

### 명령행으로 확인하는 방법

`oss_carla` 컨테이너 안에서 바로 확인할 수 있습니다:

```bash
docker exec oss_carla python3 /opt/oss-carla/viss_gear.py --host $VISS_ADDR --path Vehicle.Speed
```

호스트에서 돌리려면 §1 ④-1 의 venv 에 grpc 와 VISS 스텁을 더합니다(처음 한 번):

```bash
cd apps/tools/viss-bridge
./.venv/bin/pip install grpcio grpcio-tools
cp ../../vehicle_data_app/protos/VISSv3.0.proto ./VISSv3_0.proto    # 파일명의 점을 없앤다
mkdir -p _viss && ./.venv/bin/python -m grpc_tools.protoc -I. \
  --python_out=_viss --grpc_python_out=_viss VISSv3_0.proto && touch _viss/__init__.py

./.venv/bin/python viss_gear.py --host $VISS_ADDR --path Vehicle.Speed
```

`viss-inline:Data-not-available` 이 아니면 값이 수신되고 있는 것입니다.

---

## 4. 주행 종료와 정리

목적지에 도달하면 Autoware 가 `RouteState=ARRIVED` 로 전환하고 차량을 정지시킵니다.

차량이 정지하더라도 브릿지는 기어 D 를 계속 보고합니다. 기어 P 로 주행 종료를
알려야 하는 구독 앱을 쓰는 경우에는 브릿지에 주차를 요청합니다.

```bash
docker exec oss_carla sh -c 'kill -USR1 $(pgrep -f viss_bridge.py)'
```

> VISS 구독은 값이 변경될 때만 이벤트를 전송합니다. 해당 시점에 구독 앱의 스트림이
> 재접속 중이면 기어 P 를 놓칠 수 있습니다. 자세한 내용은 [../README.md](../README.md)
> §6 "트립을 끝내려면 기어 P 를 보내야 한다" 를 참조하십시오.

### 시험을 마치면

| 어디서 | 할 일 |
|---|---|
| HMI 보드 LFC | `autoware-*-carla` 세 개 **정지** |
| 시뮬레이터 PC | `docker stop oss_carla` (뷰어는 저절로 꺼집니다) |
| HMI 보드 LFC | k3s Autoware 를 원래 쓰던 상태로 돌릴 때만 `autoware-decision` · `-perception` · `-control` **시작** |

---

## 5. 문제 해결

### 5-1. 증상별 조치

| 증상 | 원인 | 조치 |
|---|---|---|
| 경로를 줘도 궤적이 안 나오고 출발하지 않음 | control 을 decision 보다 먼저 시작 | LFC 에서 `autoware-control-carla` 정지 → 시작 |
| 차가 찔끔 가다 서기를 반복함 | 차량 컴퓨트 네트워크가 100Mbps 로 붙어 LiDAR 프레임이 빠짐 | 5-2 "링크 속도 확인" — 1000 이어야 합니다 |
| LFC 에서 `-carla` 하나가 혼자 정지됨 | 파티션이 죽음 (segfault 등) | LFC 에서 다시 시작. decision 이면 control 도 이어서 정지 → 시작 |
| 초록색 궤적이 생성되지 않음 | 목표가 차선 밖이거나 방향이 반대 | 다시 지정 |
| AUTO 가 동작하지 않음 | 이전 경로가 ARRIVED 상태로 잔존 | 5-2 "경로 삭제" |
| 차량이 출발하지 않음 | 방위 오차로 MRM 비상정지 | 5-2 "차량 재배치" |
| 기어가 주기적으로 P ↔ D 를 오감 | 브릿지가 synthetic 모드 | `--source carla` 로 재기동 (`check_ready.sh` 가 감지) |
| 경로는 생성되나 궤적이 0점 | 오류 누적(`control_validator`) | LFC 에서 세 개 모두 정지 → decision · perception · control 순서로 시작 |
| 측위가 `The vehicle is not stopped` 로 거절 | sim time 되감김 (상태 파일 유실) | 5-2 "sim time 되감김 발생 시" |
| `vehicle_data_app` 에 값이 없음 | VISS 서버가 없거나 도메인이 다름 | `check_ready.sh` 로 VISS 서버·도메인 확인 |
| 자율주행 신호만 오고 차량 신호(속도·기어)가 없음 | VISS 서버의 프로바이더 주소가 시뮬레이터 PC 가 아님 | 5-2 "프로바이더 주소 확인" |
| 도착 무렵 control 이 `Points is empty` 로 죽음 | 같은 도메인의 AUTOSAR AP 가 궤적을 함께 발행 | §1 ⓪ — AP 를 끄거나 도메인 0 으로 |
| LFC 목록에 `-carla` 가 없음 | 차량 컴퓨트 목록 파일에 항목이 없음 | §6 "목록 파일" 확인 |

### 5-2. 복구 명령

**링크 속도 확인** — 차량 컴퓨트의 유선 링크가 1Gbps 인지 봅니다.

```bash
ssh $HPC 'cat /sys/class/net/enP4p3s0/speed'    # 1000 이어야 합니다. 100 이면 케이블·포트를 바꾸십시오
```

100Mbps 로 붙으면 LiDAR 포인트클라우드가 대역폭을 넘어 프레임이 빠지고, 측위(NDT)가
끊기면서 MRM 비상정지 → 재출발을 반복합니다(2026-12 실측). 랜선을 뽑았다 꽂아도 같은
케이블이면 속도가 그대로입니다.

**경로 삭제**

```bash
ssh $HPC "docker exec autoware-control-carla bash -lc \
 'source /opt/autoware/setup.bash && ROS_DOMAIN_ID=$DOMAIN && \
  ros2 service call /api/operation_mode/change_to_stop autoware_adapi_v1_msgs/srv/ChangeOperationMode \"{}\" && \
  ros2 service call /api/routing/clear_route autoware_adapi_v1_msgs/srv/ClearRoute \"{}\"'"
```

**sim time 되감김 발생 시 — Autoware 재시작**

`/clock` 이 역행하면 정지 판정 버퍼에 미래 시각의 타임스탬프가 잔존하여, 차량이
완전히 정지해 있어도 측위가 `The vehicle is not stopped` 로 계속 거절됩니다.
CARLA 실측값이 0.0 m/s, 브레이크 0.6 인 상태에서도 거절되므로 속도 관련 항목을
확인해서는 원인을 파악할 수 없습니다.

평상시에는 발생하지 않습니다. 브릿지가 마지막 sim time 을 기록해 두고 이어받기
때문이며, **상태 파일이 유실된 경우에만** 역행이 발생합니다.

```bash
cat /var/tmp/carla_clock/last_clock    # 파일이 없으면 다음 기동 시 0 부터 시작합니다
```

`drive_demo.sh` 가 측위 이전에 `/clock` 을 측정하여 역행이 감지되면 중단하고
안내합니다. 그 경우에만 LFC 에서 `-carla` 세 개를 정지한 뒤 decision → perception →
control 순서로 다시 시작하십시오.

**차량 재배치** — 출발점으로 되돌리고 측위를 재수행합니다.

```bash
docker exec -e TOWN=$TOWN oss_carla /opt/oss-carla/run/drive_demo.sh --setup-only
```

**프로바이더 주소 확인**

```bash
ssh $HPC 'docker exec oss-mmf-core env | grep VISS_PROVIDER_GRPC_ADDRESS'
# → <시뮬레이터 PC>:50052 이어야 합니다
```

다르면 차량 컴퓨트 `~/oss/.env` 의 `VISS_PROVIDER_GRPC_ADDRESS` 를 고치고 `mmf-core` 를
다시 띄웁니다. 그 뒤에는 §1 의 기동 순서대로 Autoware 도 다시 시작해야 합니다.

---

## 6. 설정 바꾸기 — 맵 · 속도

LFC 의 `-carla` 세 개는 차량 컴퓨트의 목록 파일에 적힌 설정으로 뜹니다.

```
/opt/mmf/adsw/saved-service-list.yaml     # 차량 컴퓨트 (oss-mmf-ext-ros2 안에서는 /config)
```

목록 파일을 고친 뒤에는 차량 컴퓨트에서 `docker restart oss-mmf-ext-ros2` 를 해야 반영되고,
이미 떠 있는 컨테이너는 LFC 에서 정지 → 시작 해야 새 설정으로 뜹니다. 고치기 전에 파일을
백업해 두십시오.

| 바꿀 것 | 목록 파일에서 고칠 곳 | 기본값 |
|---|---|---|
| 맵 | 세 항목의 `${CARLA_MAP:-…}` 경로 | `/home/<사용자>/autoware_map/CTrack` |
| 최고 속도 (m/s) | decision 의 `MAX_VEL` | `16.0` |
| 커브 횡가속도 | decision 의 `LAT_ACC` | `3.0` |
| 종방향 PID 출력 상한 | control 의 `PID_OUT` — 낮으면 목표 속도에 못 미칩니다 | `2.5` |
| 네트워크 인터페이스 | 세 항목의 `${CARLA_IFACE:-…}` | `enP4p3s0` |

> 맵을 바꾸면 CARLA 쪽 `TOWN` 도 같은 맵으로 맞춰야 합니다 (`start_oss_carla.sh` 와
> `drive_demo.sh` 의 `TOWN`). 세 파티션의 맵 경로도 모두 같아야 합니다.

---

## 7. 대안 구성 — 터미널 기동 · 다른 보드

### 7-1. 터미널로 Autoware 기동 (LFC 를 쓸 수 없을 때)

LFC 가 생기기 전 방식입니다. 차량 컴퓨트에서 스크립트로 세 파티션을 순서대로 띄웁니다.
LFC 로 띄운 것과 같은 이름(`autoware-*-carla`)을 쓰므로 둘을 섞지 마십시오.

```bash
ssh $HPC "cd ~/carla-autoware-test/autoware_bridge && \
  ROS_DOMAIN_ID=$DOMAIN MAP=~/autoware_map/$TOWN TOWN=$TOWN CONTROL_HERE=1 \
  CONTROL_IMG=ghcr.io/oss-test-group/autoware-partition:adsw-control \
  ./run/start_split_board.sh"
```

약 2~4분 걸리며, 끝에 `✅ control 기동` 까지 나오면 정상입니다. 속도는
`MAX_VEL=20 LAT_ACC=4.0 PID_OUT=3.5` 처럼 앞에 붙여 바꿉니다.

### 7-2. 다른 보드 · 다른 도메인

레퍼런스 보드의 k3s Autoware 를 멈출 수 없으면, **다른 장비와 다른 도메인**으로
분리해 돌립니다. 우리 구성에서는 AADP 보드와 도메인 43 을 썼습니다
(2026-10-28 C-Track 첫 검증). 장비만 바꾸고 도메인을 그대로 두면 같은 LAN 의 Autoware 와
섞이므로 도메인도 반드시 나눕니다. 이 보드는 LFC 연동이 없어 7-1 의 터미널 방식을 씁니다.

```bash
export HPC=<사용자>@<대안 보드 IP> VISS_ADDR=<대안 보드 IP>:5443 DOMAIN=43 TOWN=CTrack

# VISS 서버 — 대안 보드에 도메인 43 · 프로바이더 <시뮬레이터 PC IP>:50052 로 만든 컨테이너를 둔다
ssh $HPC 'docker start oss-mmf-core-ctrack'
# Autoware 는 7-1 (MAP=~/carla-autoware-test/autoware_map/$TOWN), CARLA · 주행은 §1 ④ · §2 와 같다
./check_ready.sh
```

실측(2026-10-28, AADP · 도메인 43): 1,007m 완주(최고 52 km/h), `vehicle_data_app` 에서 58개 중 53개 수신.
`vehicle_data_app` 의 VISS 서버 IP 는 대안 보드 주소로 넣습니다.

C-Track 맵 자체(받은 맵을 그대로 쓰면 안 되는 이유, 좌표 보정)는
`autoware_bridge/docs/CTRACK.md` 를 따르십시오.

---

## 8. 관련 문서

- [../README.md](../README.md) — VISS 브릿지 구조, 신호 생성 방식, 옵션
- `autoware_bridge/docs/CARLA-SIMULATION-GUIDE.md` — CARLA 쪽 기동 · 파티션 스크립트
- `autoware_bridge/docs/AUTOWARE-INTEGRATION.md` — Autoware 연동 구조 · 기동 절차 · 주의 사항
- `autoware_bridge/docs/CTRACK.md` — C-Track 맵 사용 절차
