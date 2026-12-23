# VISS 신호 브릿지 — CARLA → VISS 서버

시뮬레이터의 차량 상태를 VISS 서버의 **상류 gRPC 프로바이더**로 공급한다.
이걸 붙이면 실차 없이 VISS 신호를 구독하는 앱(`vehicle_data_app` 등)을 끝까지 돌려 볼 수 있다.

```
[viss_bridge.py :50052] ──stream──▶ [VISS 서버 :5443] ──▶ [구독 앱 (vehicle_data_app 등)]
   ▲ synthetic 또는 CARLA
```

VISS 서버는 [oss_multisw_framework](https://github.com/OSS-TEST-GROUP/oss_multisw_framework) 의
`service/core/vehicle_info_mgr`(`vehicle_info_manager_app`)다.

작성 기준: 2026-09-10 / 검증 보드: AGX Orin, AGL, python 3.12.12, grpcio 1.62.2
갱신: 2026-12-22 — VISS 서버가 MMF 컨테이너(`oss-mmf-core`)로 바뀐 구성, 현재 옵션·신호 반영

---

## 1. 왜 필요한가

VISS 서버(`vehicle_info_manager_app`)는 스스로 신호를 만들지 않는다.
설정된 프로바이더 주소에 **gRPC 클라이언트로 붙어 구독**한다.
그 상대편(=신호를 공급하는 서버)이 시뮬레이션 환경에는 없다. 이 브릿지가 그 자리를 채운다.

---

## 2. 프로토콜 계약 (VISS 서버 코드 실측)

oss_multisw_framework 의 `service/core/vehicle_info_mgr/src/providers/GrpcProvider.cpp` 를
읽어 확정한 내용. **추측이 아니라 코드 근거가 있는 사실만** 적는다.

| # | 사실 | 근거 |
|---|---|---|
| 1 | 구독은 **딱 한 번, 와일드카드** `Path="Vehicle.*"` — Filter 없음 | `:345 subscribe("Vehicle.*")`, `:219~221` |
| 2 | 첫 응답은 반드시 `MType=RESPONSE` + `SubscriptionId` | `:227~230` |
| 3 | 못 읽으면 **조용히 실패** — 에러 로그조차 없다 | `:227 if (stream && stream->Read(...))` 의 else 없음 |
| 4 | 이후 `MType=EVENT` 로 데이터. 한 EVENT 에 여러 경로 가능 | `:76 for (const auto& data : data_pack.data())` |
| 5 | `Dp[0]` 만 읽는다 | `:80 data.dp(0)` |
| 6 | `Ts` 는 **epoch 밀리초 숫자 문자열** | `:83 std::stoll(first_dp.ts())` — ISO8601 이면 0 |
| 7 | 끊기면 정리 후 READY 복귀 시 재구독 | `:339~346 state_monitor_loop` |

즉 서버는 경로별로 구독하지 않는다. **하나의 스트림에 전체 신호를 흘려보내면 된다.**

---

## 3. 준비

```bash
cd apps/tools/viss-bridge
python3 -m venv .venv
./.venv/bin/pip install grpcio grpcio-tools
./.venv/bin/pip install carla==0.9.15      # CARLA 에 붙일 때 (Python 3.10 까지만 제공)
./.venv/bin/pip install pygame numpy       # view_ego.py 를 쓸 때

mkdir -p _viss
# ⚠ 파일명의 점을 반드시 없애고 복사한다.
#   'VISSv3.0.proto' 를 그대로 generate 하면 protoc 가 _viss/VISSv3/0_pb2.py 를 만들고
#   grpc 스텁이 `from VISSv3 import 0_pb2` 를 내놓아 문법 오류로 import 조차 안 된다(실측).
cp ../../vehicle_data_app/protos/VISSv3.0.proto ./VISSv3_0.proto

./.venv/bin/python -m grpc_tools.protoc -I. --python_out=_viss --grpc_python_out=_viss \
    VISSv3_0.proto && touch _viss/__init__.py
```

브릿지는 `_viss/` 또는 `/opt/viss/_viss` 를 자동 탐색한다. proto 는 `vehicle_data_app` 이 쓰는
`apps/vehicle_data_app/protos/VISSv3.0.proto` 를 쓴다(원본은 VISS 서버 저장소
`service/core/vehicle_info_mgr/proto/`).

> **CARLA 주행에서는 이 준비가 필요 없다.** 브릿지는 `oss_carla` 컨테이너에 들어 있어
> 컨테이너가 뜰 때 `--source carla` 로 자동 기동된다. 이 절은 브릿지를 호스트에서 직접
> 돌려 볼 때(개발·synthetic 검증)만 쓴다. 주행 절차는 [docs/RVIZ-DRIVE-GUIDE.md](docs/RVIZ-DRIVE-GUIDE.md).

---

## 4. 사용법

### CARLA 없이 체인 검증 (권장 첫 단계)

```bash
./.venv/bin/python viss_bridge.py --source synthetic --listen 0.0.0.0:50052 -v
```

`synthetic` 은 P → 출발 → 순항 → **급가속** → **급제동** → 타력 → 정차 → 재출발 →
순항 → 정차 → P 로 이어지는 약 77초 사이클을 반복한다. 기어 P↔D 전이와 급가속·급제동을
모두 포함하도록 구성했다.

### CARLA 에 붙이기

```bash
# 브릿지가 ego 를 직접 스폰해 오토파일럿으로 주행시킨다 (권장)
./.venv/bin/python viss_bridge.py --source carla --carla-spawn-ego --listen 0.0.0.0:50052 -v

# 이미 시나리오가 ego 를 띄워 뒀다면
./.venv/bin/python viss_bridge.py --source carla --carla-role hero --listen 0.0.0.0:50052
```

`--carla-spawn-ego` 는 종료 시 스폰한 차량을 파괴한다. `--carla-role` 로 지정한
차량을 못 찾으면 **임의의 NPC 를 조용히 집지 않고** 월드의 차량 목록(속도 포함)과
해결 방법을 출력하고 종료한다 — 방치된 월드의 NPC 는 대개 멈춰 있어서, 그걸 집으면
신호가 0 으로만 흐른다.

CARLA 서버는 0.9.15 를 쓴다(RPC 포트 2000). 예:

```bash
docker run -d --name carla --net=host --runtime=nvidia \
    carlasim/carla:0.9.15 ./CarlaUE4.sh -RenderOffScreen
```

클라이언트(`carla==0.9.15`)는 **서버와 버전이 반드시 같아야 한다.**

> ⚠️ GPU 는 `--gpus` 가 아니라 **`--runtime=nvidia`** 로 넘긴다. `--gpus all` 로 띄우면
> Ubuntu 22.04 컨테이너에서 Vulkan 초기화가 실패하고 UE4 가 **아무 메시지 없이 종료**된다(실측).

### CARLA 화면 보기 — `view_ego.py`

브릿지는 창을 띄우지 않는다. CARLA 서버도 `-RenderOffScreen` 으로 올리면 서버 창이 없다.
화면이 필요하면 뷰어를 따로 띄운다:

```bash
# 터미널 1 — 브릿지 (신호 공급)
./.venv/bin/python viss_bridge.py --source carla --carla-spawn-ego \
    --listen 0.0.0.0:50052 --rate 20 -v

# 터미널 2 — 뷰어 (화면만). 브릿지가 스폰한 ego 는 role_name=hero 다
./.venv/bin/python view_ego.py --role hero
```

> 뷰어의 `--role` 기본값은 `ego_vehicle` 이다 — `oss_carla` 컨테이너가 띄운 차량 이름이라
> CARLA 주행 플로우에서는 인자 없이 붙는다. 위처럼 브릿지가 직접 스폰한 차는 `hero` 다.

브릿지가 스폰한 ego(`role_name=hero`)에 카메라를 붙여 보여준다. **차량을 새로
만들지 않으므로** VISS 로 신호가 나가는 바로 그 차를 본다. hero 가 아직 없으면
기다리고, 브릿지를 재시작해 ego 가 바뀌어도 다시 붙는다. 종료 시 카메라만
정리하고 차량은 그대로 둔다.

키: `1`/`2`/`3` 시점(후방·보닛·위), `ESC` 종료.
HUD 에 속도·페달·기어·제한속도·좌표가 뜬다.

> 자기 ego 를 스폰하거나 차량을 직접 조종하는 다른 뷰어(예: BehaviorAgent 로 굴리는
> 스크립트)와 같이 쓰지 마라 — 차가 두 대가 되거나 제어가 충돌한다.

### VISS 서버를 브릿지에 붙이기

VISS 서버의 프로바이더 기본값은 `localhost:50051`(설정 트리 `Server.Config.Provider.Grpc.Address`)
이므로 **반드시 지정해야 한다.** 지금 VISS 서버는 MMF 코어 컨테이너(`oss-mmf-core`)에서 돌고,
주소는 환경변수로 준다:

```bash
# MMF compose 를 띄우는 폴더의 .env (예: 차량 컴퓨트 ~/oss/.env)
VISS_PROVIDER_GRPC_ADDRESS=<브릿지 호스트 IP>:50052
# 바꾼 뒤 mmf-core 를 다시 만든다 (docker compose ... up -d mmf-core)
docker exec oss-mmf-core env | grep VISS_PROVIDER_GRPC_ADDRESS     # 확인
docker logs oss-mmf-core 2>&1 | grep "Subscribed to Vehicle"        # 붙었는지 확인
```

> 예전(2026-09) AGL 보드처럼 VISS 서버를 systemd 로 직접 돌리는 경우에는
> `vehicle_info_manager_app --grpc-provider-addr <브릿지 호스트 IP>:50052` 로 준다.

### 값이 서버까지 왔는지 확인 — `viss_gear.py`

```bash
VISS_ADDR=<VISS 서버>:5443 ./.venv/bin/python viss_gear.py                       # 기어 126(P)/127(D)
VISS_ADDR=<VISS 서버>:5443 ./.venv/bin/python viss_gear.py --path Vehicle.Speed
```

`viss-inline:Data-not-available` 이 아니면 값이 수신되고 있는 것이다.

### 주요 옵션

| 옵션 | 기본 | 설명 |
|---|---|---|
| `--listen` | `0.0.0.0:50052` | 바인드 주소 |
| `--source` | `synthetic` | `synthetic` \| `carla` |
| `--rate` | `20` | 송출 Hz (20 = 50ms) |
| `--vin` | `KPBPS3AT1SP094898` | 차량 식별 |
| `--speed-limit` | `80` | 제한속도 km/h (CARLA 값 우선) |
| `--carla-host` / `--carla-port` | `127.0.0.1` / `2000` | CARLA 서버 |
| `--carla-role` | `hero` | ego 의 `role_name` (`oss_carla` 는 `ego_vehicle` 로 준다) |
| `--carla-ego-id` | — | `role_name` 대신 actor id 로 붙을 차량 지정 |
| `--carla-spawn-ego` | — | ego 를 스폰해 오토파일럿 주행. 종료 시 파괴 |
| `--carla-ego-model` | `vehicle.tesla.model3` | 스폰 블루프린트 (EV 타깃) |
| `--carla-tm-port` | `8000` | Traffic Manager 포트 |
| `--carla-raw-accel` | — | CARLA `get_acceleration()` 원값 사용 (기본은 속도 차분+EMA) |
| `--carla-no-sync` | — | 월드를 비동기로 둔다. 기본은 **동기 모드**(아래 `--carla-fixed-delta`) |
| `--carla-fixed-delta` | `0.05` | 동기 모드 물리 스텝(초) — `--rate` 와 맞춘다 |
| `--carla-tm-speed-diff` | `0` | TM 목표속도 = 제한속도 대비 % 차 (TM 기본 30) |
| `--carla-tm-leading-distance` | `5.0` | 앞차 간격(m) |
| `--carla-take-world` | — | 남의 ego 에 붙어도 월드를 동기 모드로 바꾼다 |
| `--carla-unfreeze` | — | 비정상 종료로 멈춘 월드를 비동기로 되돌리고 끝낸다 |
| `--shutdown-park-timeout` | `8.0` | 종료 시 기어 P 송출을 기다릴 시간(초) |
| `--geo-origin` | `37.4512,126.6321` | 로컬 좌표 → 위경도 기준점. `carla` 면 맵 변환 사용 |
| `--no-loop` | — | synthetic 사이클 1회만 |
| `-v` | — | 1초마다 송출 값 요약 |

---

## 5. 공급하는 신호

전기차 타깃이므로 연료 소비는 항상 `0.0` 으로 보낸다.

| VSS 경로 | 형식 | 비고 |
|---|---|---|
| `Vehicle.Speed` | `"55.0"` km/h | |
| `Vehicle.Powertrain.CombustionEngine.Speed` | `"4209"` | 시동 판정용 — 아래 함정 참고 |
| `Vehicle.Powertrain.CombustionEngine.IsRunning` | `"true"`/`"false"` | |
| `Vehicle.Powertrain.Transmission.SelectedGear` | `"127"`/`"126"`/`"0"` | D / P / N |
| `Vehicle.Powertrain.Transmission.CurrentGear` | `"1"`… | |
| `Vehicle.Chassis.Accelerator.PedalPosition` | `"0"`~`"100"` | |
| `Vehicle.Chassis.Brake.PedalPosition` | `"0"`~`"100"` | |
| `Vehicle.Chassis.SteeringWheel.Angle` | deg | |
| `Vehicle.Acceleration.Longitudinal` / `.Lateral` | m/s² | |
| `Vehicle.AngularVelocity.Yaw` | deg/s | |
| `Vehicle.CurrentLocation.Latitude`/`.Longitude`/`.Altitude`/`.Heading` | | |
| `Vehicle.TraveledDistanceSinceStart` | km | 트립마다 리셋 |
| `Vehicle.TraveledTimeSinceStart` | s | 트립마다 리셋 |
| `Vehicle.StartTime` | ISO8601 | 트립 시작(P→D)마다 갱신 |
| `Vehicle.VehicleIdentification.VIN` | 문자열 | 정적 |
| `Vehicle.TripDuration` | s | 트립 경과 시간 |
| `Vehicle.IsBrokenDown` | `"false"` | 고정 |
| `Vehicle.Body.Lights.Brake.IsActive` | `"true"`/`"false"` | 브레이크 페달 > 0 |
| `Vehicle.Powertrain.FuelSystem.ConsumptionSinceStart` | `"0.0"` | 전기차 — 고정 |
| `Vehicle.ADAS.ISA.TargetSpeed` | km/h | ⚠ 트리에 노드 없음 |
| `Vehicle.Powertrain.TractionBattery.StateOfCharge.Current` / `.Temperature.Average` | | 트리에는 있으나 현재 쓰는 곳이 없다 |

값 형식은 실차 주행 데이터와 대조해 맞췄다.

---

## 6. 알려진 함정 (전부 실측)

### 보드 50052 는 AGL `applaunchd` 가 점유한다

AGL 보드에서는 50052 를 `applaunchd` 가 쓴다. VISS 서버를 `127.0.0.1:50052` 로 붙이면
**브릿지가 아니라 applaunchd 에 붙는다.**
TCP 는 연결되니 채널이 READY 가 되고 `Subscribing to Vehicle.*` 까지 로그가 남지만,
응답을 못 받아 구독이 조용히 실패한다 — 성공 로그(`Subscribed to ... with
subscription ID`)가 한 건도 없다. 보드에서 브릿지를 돌려 테스트할 땐 다른 포트를 써라.

```bash
# 점유자 확인 (AGL 보드는 ss/netstat 이 출력을 내지 않는다)
awk '$4=="0A"{split($2,a,":"); if(a[2]=="C384") print $10}' /proc/net/tcp   # 50052=0xC384
```

### 기어는 "P 였다가 D 로" 전이해야 한다

구독 앱 중에는 **기어가 D 가 아니었다가 D 로 바뀌는 순간**을 주행 시작으로 보는 것이 있다.
기어를 계속 D 로 고정해 보내면 이 엣지가 없어 주행이 영영 시작되지 않는다. 그래서 이
브릿지는 실제 차처럼 **출발 전에는 P 를 보고하고, 이동을 감지하면 D 로 전이**한다.

여기에 타이밍 함정이 하나 더 있다. VISS 서버는 재연결 시 채널 백오프로 **최대 2분**
기다리는데, 그 사이 브릿지가 이미 D 로 넘어가 있으면 구독 앱은 엣지를 못 본다.
→ **새 구독이 붙을 때마다 P 로 되돌려 엣지를 다시 무장**한다
(`on_subscriber_attached()`). 로그에 이렇게 남는다:

```
[sub] path='Vehicle.*' … → subscriptionId=bridge-1-254ab715
[carla] 구독 감지 → 기어 P 로 재무장 (이동 시 D 전이)
[carla] 출발 감지 → 기어 D (트립 시작)
```

부작용: VISS 서버가 주행 도중 재연결하면 트립 경계가 한 번 생긴다. 시뮬레이션
용도에서는 허용 가능하고, 위 로그로 항상 확인된다.

### 트립을 끝내려면 기어 P 를 보내야 한다 — CARLA 종료로는 안 된다

구독 앱은 기어 P 를 봐야 주행 종료로 처리한다. CARLA 를 죽이면 신호가 멈추기만 한다.
오토파일럿은 `hand_brake` 를 쓰지 않으므로 CARLA 상태만으로는 P 가 나올 수 없다.

```bash
kill -USR1 <PID>   # 주행 종료: 오토파일럿 OFF → 제동 → 정차 → 기어 P
kill -USR2 <PID>   # 주행 재개: 오토파일럿 ON → 이동 감지 → 기어 D (새 트립)
```

기동 시 안내에 PID 를 찍어준다.

> VISS 구독은 **값이 바뀔 때만** 이벤트를 보낸다. 기어 P 를 보낸 순간 구독 앱의 스트림이
> 재접속 중이면 P 를 놓치고, 이후엔 값이 안 변해 종료가 반영되지 않을 수 있다.
> 그때는 브릿지를 잠시 멈춰 신호 끊김으로 처리하게 하거나 USR2 → USR1 을 다시 보낸다.

### 전기차여도 RPM 을 보내야 한다

구독 앱 중에는 `rpm > 0` 을 시동 판정으로 쓰는 것이 있다. RPM 이 0 이면 D 로 전이해도
주행이 시작되지 않는다. 그래서 이 브릿지는 `CombustionEngine.Speed` 에
**구동모터 회전수를 채워 보낸다**(EV 모터도 RPM 은 실재하는 값이다).

### `Vehicle.ADAS.ISA.TargetSpeed`(제한속도) 가 보드 ADS 트리에 없다

제한속도 경로로 쓰이는 이름인데 `forest/vss_ads.json` 에 노드가 없다. 브릿지가 값을 넣어도
구독자에게 닿지 않는다 → **제한속도 기반 기능(과속 감지 등)이 동작하지 않는다.**
트리에 노드를 추가해야 살아난다.

### proto 파일명의 점

3절 참고. `VISSv3.0.proto` 그대로는 python 스텁이 import 불가다.

### CARLA `get_acceleration()` 은 못 쓸 만큼 노이즈가 심하다

같은 주행을 60틱(50ms) 샘플링해 비교한 실측:

| 산출 방식 | 평균 | 표준편차 | 최대 \|값\| | 틱간 변화 평균 |
|---|---|---|---|---|
| CARLA `get_acceleration()` | -0.051 | **1.604** | **2.41** | **1.815** |
| 속도 차분 (우리 계산) | -0.012 | 0.305 | 0.80 | 0.358 |

정속 주행 중에도 ±2.4 m/s² 로 튄다. 그대로 보내면 구독 앱이 급가속·반복 가감속으로
오분류한다. 그래서 기본값을 **속도 차분 + EMA(α=0.3)** 로 바꿨고, 횡가속도는 평면 운동의
물리 관계 `a_lat = v × ω` 로 낸다. 원값을 보려면 `--carla-raw-accel`.

### 방치된 CARLA 월드의 NPC 는 전부 멈춰 있다

6일간 켜 둔 Town10HD_Opt 에서 차량 14대가 **전부 0 km/h** 였다(throttle 0.85 인데
속도 0 — 서로 엉켜 막힌 상태). 그래서 `--carla-spawn-ego` 로 ego 를 새로 띄우는 쪽이
확실하다. 신호등 대기로 25% 정도는 정차로 잡히는데, 실제 도심 주행의 정상 분포다.

### `Vehicle.StartTime` 은 트립마다 갱신해야 한다

`StartTime` 과 트립 종료 시각으로 주행 시간·평균속도를 계산하는 소비자가 있다.
브릿지가 StartTime 을 **프로세스 기동 시 한 번만** 찍었을 때, 실제 5분 주행이 1시간
트립으로 잡혀 평균속도가 1.39 km/h 로 뭉개졌다(실측).
→ 트립 시작(P→D)마다 갱신한다.

### CARLA 맵의 지리 원점은 (0,0) 이다

`transform_to_geolocation()` 이 Town10 에서 위경도 0 근처 값을 준다
(`lat=-0.0011996`). 위경도를 쓰는 소비자를 위해 `--geo-origin` 으로 기준점을 잡아
오프셋한다(기본 `37.4512,126.6321`). 적용 후 `37.4506193` 처럼 실좌표로 나온다.

---

## 7. 검증 절차 (실제로 통과한 순서)

> 2026-09 기록이다. 당시 VISS 서버는 AGL 보드의 systemd 서비스(`viss-server`)였다. 지금
> 구성(MMF 컨테이너)에서는 ② 를 §4 "VISS 서버를 브릿지에 붙이기" 로, 성공 확인을
> `docker logs oss-mmf-core 2>&1 | grep "Subscribed to Vehicle"` 로 바꿔 읽는다 — 성공 줄의
> 형식은 같다.

```bash
# ① 브릿지 기동 (보드에서 테스트하면 50052 를 피한다)
systemd-run --unit=viss-bridge-test --collect --working-directory=/opt/viss/bridge \
    --setenv=PYTHONUNBUFFERED=1 \
    /usr/bin/python3 viss_bridge.py --source synthetic --listen 127.0.0.1:50062 -v
journalctl -u viss-bridge-test -f      # speed/gear/rpm 이 흐르는지

# ② VISS 서버를 브릿지로 붙이고 재시작 (--grpc-provider-addr 127.0.0.1:50062)
#    (SIGTERM 에 바로 죽지 않아 deactivating 에 몇 초 머문다 — 기다려라)
systemctl restart viss-server
journalctl -u viss-server | grep "Subscribed to Vehicle"
#   → "Subscribed to Vehicle.* with subscription ID: bridge-1-xxxxxxxx"  ← 이 줄이 성공 기준

# ③ VISS 트리에 값이 들어갔는지 직접 질의 (브릿지↔서버 구간 분리 확인)
cd /opt/viss/bridge && python3 - <<'PY'
import sys, grpc; sys.path.insert(0, "_viss")
import VISSv3_0_pb2 as pb, VISSv3_0_pb2_grpc as rpc
s = rpc.VISSStub(grpc.insecure_channel("127.0.0.1:5443"))
r = s.GetRequest(pb.GetRequestMessage(Path="Vehicle.Speed", RequestId="t"), timeout=5)
print([(d.Path, d.Dp[0].Value, d.Dp[0].Ts) for d in r.SuccessResponse.DataPack.Data if d.Dp])
PY
#   → [('Vehicle.Speed', '55.0', '2026-09-10T06:32:06.899Z')]
```

### 실측 결과 (2026-09-10)

| 확인 항목 | 결과 |
|---|---|
| 구독 성립 | `Subscribed to Vehicle.* with subscription ID: bridge-1-3060524f` |
| VISS 트리 반영 | `Vehicle.Speed` `53.9 → 55.0`, Ts 현재 시각 |
| 브릿지 재시작 | VISS 서버가 자동 재구독 |

### 원복

```bash
# 바꾸기 전에 백업해 둔 서비스 파일로 되돌린다
cp <백업한 viss-server.service> /etc/systemd/system/viss-server.service
systemctl daemon-reload && systemctl restart viss-server
systemctl stop viss-bridge-test
```

---

## 8. CARLA 검증 결과 (2026-09-10)

`--source carla` 를 **실제로 붙여 확인했다.** 환경: 개발 PC(Ubuntu / Python 3.10.12)에서
브릿지 + CARLA 0.9.15 도커, AGL 보드의 VISS 서버가 `--grpc-provider-addr <개발 PC>:50052`
로 원격 구독.

| 확인 항목 | 결과 |
|---|---|
| ego 스폰·주행 | `vehicle.tesla.model3` role_name=hero, TM 오토파일럿 ON |
| 실제 속도 | 중앙값 28.9 km/h, 최대 30.0, 정지 25%(신호등) |
| 원격 구독 | `Subscribed to Vehicle.* with subscription ID: bridge-1-bd4d4797` |
| 트리 반영 | `Vehicle.Speed=29.5`, `Latitude=37.4506193`(geo-origin 적용) |
| 제한속도 | `get_speed_limit()` 이 **30 km/h 를 실제로 반환** — CARLA 는 제한속도를 준다 |
| 브릿지 재시작 | VISS 서버가 채널 백오프 후 자동 재구독 |
| 종료 정리 | 스폰한 ego 파괴 (8,478 이벤트 송출 후) |

**제한속도는 CARLA 가 주는데 보드 트리가 못 받는다** — 6절의
`ADAS.ISA.TargetSpeed` 항목 참고.

### 아직 다듬을 것

- Traffic Manager 의 제어 프로파일이 가속 페달을 계속 미세 조정해서 반복 가감속으로
  보이는 구간이 많다. TM 파라미터(`vehicle_percentage_speed_difference` 등)나
  `BehaviorAgent` 의 주행 모드로 부드럽게 만드는 쪽을 검토해야 한다.
- 조향각은 CARLA 정규화 값(-1~1)에 450° 를 곱한 근사다. 실차 감각과 맞추려면
  차량 모델의 최대 조향각으로 바꿔야 한다.
- (반영됨) 이후 브릿지는 기본으로 월드를 **동기 모드**(`--carla-fixed-delta 0.05`)로 돌린다.
  비동기 TM 은 정속 중에도 가속도가 ±3m/s² 로 튀었기 때문이다. 다른 쪽이 이미 동기 모드로
  틱을 돌리고 있으면 월드 설정을 건드리지 않고 거기에 얹혀 간다.
- (반영됨) TM 목표속도·앞차 간격은 `--carla-tm-speed-diff` · `--carla-tm-leading-distance` 로
  조정한다.

## 9. 관련 문서

- [docs/RVIZ-DRIVE-GUIDE.md](docs/RVIZ-DRIVE-GUIDE.md) — CARLA + Autoware 주행 플로우 실행 가이드
- oss_multisw_framework `service/core/vehicle_info_mgr/src/providers/GrpcProvider.cpp` — 프로토콜 계약 정본
- oss_multisw_framework `service/core/vehicle_info_mgr/proto/VISSv3.0.proto` — 메시지 정의
