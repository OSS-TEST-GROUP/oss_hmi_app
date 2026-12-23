#!/usr/bin/env python3
"""CARLA → VISS 신호 브릿지 (VISS 서버의 상류 gRPC 프로바이더)

VISS 서버(`vehicle_info_manager_app`)는 기동 시 `--grpc-provider-addr` 로 지정된
주소에 gRPC 클라이언트로 붙어 차량 신호를 **구독**한다. 이 스크립트가 그 상대편,
즉 신호를 공급하는 **서버**다.

    [이 브릿지 :50052] ──stream──▶ [viss-server :5443] ──▶ [구독 앱 (vehicle_data_app 등)]

────────────────────────────────────────────────────────────────────────
프로토콜 계약 (oss_multisw_framework 코드 실측)
────────────────────────────────────────────────────────────────────────
`service/core/vehicle_info_mgr/src/providers/GrpcProvider.cpp` 를 읽어 확정한 내용:

1. 채널이 READY 가 되면 **구독을 딱 한 번, 와일드카드로** 보낸다 (:345)
       SubscribeRequest{ Path: "Vehicle.*", RequestId: "..." }   # Filter 없음
   → 경로별 구독이 아니다. 하나의 스트림으로 모든 신호를 흘려보내면 된다.

2. 첫 응답은 반드시 `MType=RESPONSE` 여야 하고, 여기서 SubscriptionId 를 받는다.
   이걸 못 읽으면(`stream->Read()` false) **구독이 조용히 실패한다** — 에러 로그도
   남지 않는다. 실제로 보드에서 이 상태였다(아래 "알려진 함정" 참고).

3. 이후 `MType=EVENT` 로 데이터를 밀어 넣는다. 한 EVENT 의 DataPack 에 여러 경로를
   담을 수 있다(C++ 쪽이 `for (data : data_pack.data())` 로 순회) — 그래서 이 브릿지는
   틱마다 전체 신호를 **한 메시지**로 보낸다.

4. `Dp[0]` 만 읽는다. `Value` 는 문자열, `Ts` 는 **epoch 밀리초 숫자 문자열**이다
   (`std::stoll(ts)`; ISO8601 을 넣으면 timestamp 가 0 이 된다).

5. 연결이 끊기면 서버가 모든 구독을 정리하고 READY 복귀 시 다시 구독한다.
   → 이 브릿지는 재구독을 정상 처리한다(스트림마다 독립 상태).

────────────────────────────────────────────────────────────────────────
준비 — Python 스텁 생성
────────────────────────────────────────────────────────────────────────
    cd apps/tools/viss-bridge
    mkdir -p _viss
    # ⚠ 파일명의 점을 반드시 없애고 복사한다. 'VISSv3.0.proto' 그대로 generate 하면
    #   protoc 가 _viss/VISSv3/0_pb2.py 를 만들고 grpc 스텁이
    #   `from VISSv3 import 0_pb2` 를 내놓아 **문법 오류로 import 조차 안 된다**(실측).
    cp <oss_multisw_framework>/service/core/vehicle_info_mgr/proto/VISSv3.0.proto ./VISSv3_0.proto
    python3 -m grpc_tools.protoc -I. --python_out=_viss --grpc_python_out=_viss \
        VISSv3_0.proto && touch _viss/__init__.py

`_viss/` 또는 `/opt/viss/_viss` 를 자동 탐색한다.

────────────────────────────────────────────────────────────────────────
사용법
────────────────────────────────────────────────────────────────────────
CARLA 없이 먼저 체인 검증 (합성 주행 사이클):
    python3 viss_bridge.py --source synthetic --listen 0.0.0.0:50052 -v

CARLA PC 에서:
    python3 viss_bridge.py --source carla --carla-host 127.0.0.1 --listen 0.0.0.0:50052

보드의 VISS 서버가 이 브릿지를 보게 하려면 (기본값이 127.0.0.1:50052 이므로 반드시 지정):
    /usr/bin/vehicle_info_manager_app --him config/viss.him \
        --schema config/vissv3.0-schema.json \
        --grpc-provider-addr <브릿지 PC IP>:50052 --verbose

────────────────────────────────────────────────────────────────────────
알려진 함정 (실측)
────────────────────────────────────────────────────────────────────────
* **보드 50052 는 AGL `applaunchd` 가 점유한다.** VISS 서버 기본값이
  `127.0.0.1:50052` 라서 지금까지 applaunchd 에 붙어 채널만 READY 가 되고 구독은
  실패해 왔다. 브릿지를 보드에서 돌려 테스트할 땐 다른 포트를 쓰고
  `--grpc-provider-addr` 로 지정해야 한다.

* **전기차여도 RPM 을 보낸다.** 구독 앱 중에는 `rpm > 0` 을 시동 판정으로 쓰고
  D 단 진입과 함께여야 주행을 시작한 것으로 보는 것이 있다. 그래서 이 브릿지는
  `Powertrain.CombustionEngine.Speed` 에 **구동모터 RPM 을 채워 보낸다**
  (EV 모터도 RPM 은 실재하는 값이다).

* **`Vehicle.ADAS.ISA.TargetSpeed`(제한속도) 가 보드 ADS 트리에 없다.**
  제한속도 경로로 쓰이는 이름이지만 `forest/vss_ads.json` 에 노드가 없어서 값을 넣어도
  구독자에게 닿지 않는다. 참고로 실차 CSV 의 `CurrentLocation.SpeedLimit` 컬럼도
  전부 빈 값이다 — 과속 감지는 실차에서도 데이터가 없었다.
  트리에 노드를 추가해야 살아난다.

* 연료 관련 신호는 보내지 않는다 — AGL 타깃이 전기차이고, 연료 산출값이 어느
  화면에도 표시되지 않는다.
"""

from __future__ import annotations

import argparse
import itertools
import math
import os
import random
import signal
import sys
import threading
import time
import uuid
from concurrent import futures
from datetime import datetime, timezone

# ── 스텁 탐색 ──────────────────────────────────────────────
DEFAULT_STUB_DIRS = ("_viss", "/opt/viss/_viss")


def _load_stubs():
    here = os.path.dirname(os.path.abspath(__file__))
    for d in DEFAULT_STUB_DIRS:
        p = d if os.path.isabs(d) else os.path.join(here, d)
        if os.path.isdir(p) and p not in sys.path:
            sys.path.insert(0, p)
    try:
        import grpc  # noqa: F401
    except ImportError:
        sys.exit("grpcio 가 없다. pip install grpcio grpcio-tools")
    try:
        import VISSv3_0_pb2 as pb
        import VISSv3_0_pb2_grpc as pb_grpc
    except ImportError as e:
        sys.exit(
            f"VISS 스텁을 찾을 수 없다 ({e}).\n"
            "  cp <oss_multisw_framework>/service/core/vehicle_info_mgr/proto/VISSv3.0.proto ./VISSv3_0.proto   # 점 제거 필수\n"
            "  python3 -m grpc_tools.protoc -I. --python_out=_viss "
            "--grpc_python_out=_viss VISSv3_0.proto && touch _viss/__init__.py"
        )
    return pb, pb_grpc


PB, PB_GRPC = _load_stubs()
import grpc  # noqa: E402


def now_ms() -> int:
    """epoch 밀리초 — GrpcProvider 가 std::stoll 로 파싱하는 단위."""
    return int(time.time() * 1000)


# ── VSS 경로 상수 ────────────────────────────────────────────────────────
class P:
    SPEED = "Vehicle.Speed"
    RPM = "Vehicle.Powertrain.CombustionEngine.Speed"
    IS_RUNNING = "Vehicle.Powertrain.CombustionEngine.IsRunning"
    SELECTED_GEAR = "Vehicle.Powertrain.Transmission.SelectedGear"
    CURRENT_GEAR = "Vehicle.Powertrain.Transmission.CurrentGear"
    ACCEL_PEDAL = "Vehicle.Chassis.Accelerator.PedalPosition"
    BRAKE_PEDAL = "Vehicle.Chassis.Brake.PedalPosition"
    STEER_ANGLE = "Vehicle.Chassis.SteeringWheel.Angle"
    ACC_LON = "Vehicle.Acceleration.Longitudinal"
    ACC_LAT = "Vehicle.Acceleration.Lateral"
    YAW_RATE = "Vehicle.AngularVelocity.Yaw"
    LAT = "Vehicle.CurrentLocation.Latitude"
    LON = "Vehicle.CurrentLocation.Longitude"
    ALT = "Vehicle.CurrentLocation.Altitude"
    HEADING = "Vehicle.CurrentLocation.Heading"
    DIST_START = "Vehicle.TraveledDistanceSinceStart"
    TIME_START = "Vehicle.TraveledTimeSinceStart"
    START_TIME = "Vehicle.StartTime"
    VIN = "Vehicle.VehicleIdentification.VIN"
    SPEED_LIMIT = "Vehicle.ADAS.ISA.TargetSpeed"
    # 실시간 업로드(eco-minimal CSV) 18컬럼에 필요한 나머지
    # (CloudSyncConfig.kt 의 allowlist 순서가 CSV 컬럼 순서다)
    IS_BROKEN_DOWN = "Vehicle.IsBrokenDown"
    FUEL_CONSUMED_START = "Vehicle.Powertrain.FuelSystem.ConsumptionSinceStart"
    TRIP_DURATION = "Vehicle.TripDuration"
    BRAKE_LIGHT = "Vehicle.Body.Lights.Brake.IsActive"
    # EV 구동 배터리 — 트리에는 있으나 파이프라인에 수신 case 가 없어 현재는 버려진다
    HV_SOC = "Vehicle.Powertrain.TractionBattery.StateOfCharge.Current"
    HV_TEMP = "Vehicle.Powertrain.TractionBattery.Temperature.Average"

    # 기어 코드 (SelectedGear 값: 127=D, 126=P, 0=N)
    GEAR_D = 127
    GEAR_P = 126
    GEAR_N = 0


# ── 신호 소스 ────────────────────────────────────────────────────────────
class SignalSource:
    """틱마다 {vss_path: 값문자열} 스냅샷을 돌려준다."""

    name = "base"

    def start(self) -> None:
        pass

    def stop(self) -> None:
        pass

    def poll(self) -> dict[str, str]:
        raise NotImplementedError

    # 트립 경계 제어 — 기어 P 는 구독 앱이 주행 종료로 보는 신호다.
    # 시그널로 언제든 트립을 끝내고 다시 시작할 수 있다.
    def request_park(self) -> None:
        pass

    def request_resume(self) -> None:
        pass

    def on_subscriber_attached(self) -> None:
        """새 구독이 붙었을 때 — 트립 시작 엣지(P→D)를 다시 무장한다.

        VISS 서버는 재연결 시 채널 백오프로 최대 2분을 기다리므로, 그 사이
        브릿지가 이미 D 로 넘어가 있으면 P→D 전이로 주행 시작을 판정하는 구독 앱이
        엣지를 못 보고 주행이 영영 시작되지 않는다. 구독 시점에 P 로 되돌려
        깨끗한 트립 시작을 만든다.
        """
        pass


class SyntheticSource(SignalSource):
    """CARLA 없이 체인을 검증하기 위한 합성 주행 사이클.

    P(3초) → D 진입·가속 → 순항 → 급가속 1회 → 감속 → 정차 → 다시 가속 …
    → 마지막에 P 복귀(트립 종료). 주행 시작/종료 판정(RPM>0 + D 진입 / P 복귀)과
    급가속·급제동 검출을 모두 건드리도록 구성했다.
    """

    name = "synthetic"

    # (라벨, 지속초, 목표속도 km/h) — 목표를 향해 선형 보간한다
    PHASES = [
        ("park", 3.0, 0.0),
        ("launch", 6.0, 45.0),
        ("cruise", 12.0, 48.0),
        ("hard_accel", 4.0, 85.0),   # 급가속 유발
        ("cruise_fast", 8.0, 82.0),
        ("hard_brake", 3.5, 15.0),   # 급제동 유발
        ("coast", 6.0, 10.0),        # 타력주행
        ("stop", 4.0, 0.0),
        ("relaunch", 7.0, 55.0),
        ("cruise2", 14.0, 52.0),
        ("final_brake", 5.0, 0.0),
        ("park_end", 4.0, 0.0),
    ]

    def __init__(self, vin: str, speed_limit: float, loop: bool):
        self._vin = vin
        self._speed_limit = speed_limit
        self._loop = loop
        self._t0 = time.monotonic()
        self._speed = 0.0          # km/h
        self._prev_speed = 0.0
        self._dist_km = 0.0
        self._heading = 42.0
        self._lat, self._lon = 37.4512, 126.6321   # 영종도 근처
        self._last_poll = time.monotonic()
        self._trip_t0 = self._t0     # 트립 시작 시각 (P 복귀 → 재출발마다 리셋)
        self._prev_label = None
        self._forced_park = False
        self._trip_start_iso = datetime.now(timezone.utc).isoformat(timespec="milliseconds")
        self._done = False

    def _phase_at(self, elapsed: float):
        total = sum(d for _, d, _ in self.PHASES)
        if elapsed >= total:
            if not self._loop:
                self._done = True
                return self.PHASES[-1][0], 0.0
            elapsed = elapsed % total
        acc = 0.0
        for label, dur, target in self.PHASES:
            if elapsed < acc + dur:
                return label, target
            acc += dur
        return self.PHASES[-1][0], self.PHASES[-1][2]

    def poll(self) -> dict[str, str]:
        now = time.monotonic()
        dt = max(1e-3, now - self._last_poll)
        self._last_poll = now
        elapsed = now - self._t0
        if self._forced_park:
            label, target = "park_end", 0.0
        else:
            label, target = self._phase_at(elapsed)

        # 사이클이 처음(park)으로 돌아오면 새 트립이다 — 누적 거리·시간을 리셋한다.
        # 데몬은 세션 시작 시 traveled_dist_start 를 시드로 잡아 상대 거리를 내므로
        # 리셋하지 않아도 동작은 하지만, 트립 통계가 사이클마다 무한히 커진다.
        if label == "park" and self._prev_label not in (None, "park"):
            self._dist_km = 0.0
            self._trip_t0 = now
            self._trip_start_iso = datetime.now(timezone.utc).isoformat(
                timespec="milliseconds")
        self._prev_label = label

        # 목표 속도로 수렴. 급가속·급제동 구간은 수렴 속도를 높여 실제로 임계를 넘긴다
        k = {"hard_accel": 0.55, "hard_brake": 0.75, "launch": 0.30,
             "relaunch": 0.28, "final_brake": 0.35}.get(label, 0.12)
        self._prev_speed = self._speed
        self._speed += (target - self._speed) * min(1.0, k * dt * 10)
        if self._speed < 0.05:
            self._speed = 0.0

        # 물리량 파생
        dv_ms = (self._speed - self._prev_speed) / 3.6
        acc_lon = dv_ms / dt
        parked = label in ("park", "park_end")
        gear = P.GEAR_P if parked else P.GEAR_D
        self._dist_km += (self._speed / 3.6) * dt / 1000.0

        # 완만한 곡선 주행 — 횡가속·요레이트·조향각이 함께 움직인다
        curve = math.sin(elapsed * 0.25) * (0.6 if self._speed > 5 else 0.0)
        steer = curve * 90.0
        yaw_rate = curve * 12.0
        acc_lat = curve * (self._speed / 3.6) * 0.12
        self._heading = (self._heading + yaw_rate * dt) % 360.0
        self._lat += (self._speed / 3.6) * dt * math.cos(math.radians(self._heading)) / 111_320.0
        self._lon += (self._speed / 3.6) * dt * math.sin(math.radians(self._heading)) / 88_000.0

        # 페달: 가속 중이면 가속페달, 감속 중이면 브레이크
        if acc_lon > 0.15:
            accel_pedal = min(100.0, acc_lon * 22.0 + self._speed * 0.25)
            brake_pedal = 0.0
        elif acc_lon < -0.15:
            accel_pedal = 0.0
            brake_pedal = min(100.0, -acc_lon * 26.0)
        else:
            accel_pedal = 0.0 if parked else min(30.0, self._speed * 0.22)
            brake_pedal = 0.0

        # RPM — 세션 게이트(rpm>0). EV 구동모터 회전수로 대체한다.
        rpm = 0 if parked else int(700 + self._speed * 78)

        return {
            P.SPEED: f"{self._speed:.1f}",
            P.RPM: str(rpm),
            P.IS_RUNNING: "false" if parked else "true",
            P.SELECTED_GEAR: str(gear),
            P.CURRENT_GEAR: "0" if parked else str(max(1, int(self._speed // 20) + 1)),
            P.ACCEL_PEDAL: str(int(accel_pedal)),
            P.BRAKE_PEDAL: str(int(brake_pedal)),
            P.STEER_ANGLE: f"{steer:.1f}",
            P.ACC_LON: f"{acc_lon:.3f}",
            P.ACC_LAT: f"{acc_lat:.3f}",
            P.YAW_RATE: f"{yaw_rate:.3f}",
            P.LAT: f"{self._lat:.7f}",
            P.LON: f"{self._lon:.7f}",
            P.ALT: "12.4",
            P.HEADING: f"{self._heading:.1f}",
            P.DIST_START: f"{self._dist_km:.3f}",
            P.TIME_START: f"{now - self._trip_t0:.1f}",
            P.SPEED_LIMIT: f"{self._speed_limit:.0f}",
            P.IS_BROKEN_DOWN: "false",
            P.FUEL_CONSUMED_START: "0.0",   # 전기차 — 연료 소비 없음
            P.TRIP_DURATION: f"{now - self._trip_t0:.1f}",
            P.START_TIME: self._trip_start_iso,
            P.BRAKE_LIGHT: "true" if brake_pedal > 0 else "false",
            P.HV_SOC: f"{max(10.0, 78.0 - self._dist_km * 3.0):.1f}",
            P.HV_TEMP: "27.5",
        }

    def request_park(self) -> None:
        self._forced_park = True
        print("[synthetic] 주차 요청 — 기어 P (트립 종료)")

    def request_resume(self) -> None:
        self._forced_park = False
        self._t0 = time.monotonic()
        self._trip_t0 = self._t0
        self._dist_km = 0.0
        print("[synthetic] 주행 재개 — 사이클 재시작")

    def on_subscriber_attached(self) -> None:
        # 사이클 첫 구간이 park 이므로 재시작만 하면 P→D 엣지가 생긴다
        self._forced_park = False
        self._prev_label = None
        self._t0 = self._trip_t0 = time.monotonic()
        self._dist_km = 0.0
        self._speed = self._prev_speed = 0.0
        print("[synthetic] 구독 감지 → 사이클 처음(P)부터 재시작")

    @property
    def finished(self) -> bool:
        return self._done

    @property
    def parked(self) -> bool:
        return self._forced_park


class CarlaSource(SignalSource):
    """CARLA 시뮬레이터에서 ego 차량 상태를 읽는다.

    ⚠ CARLA 파이썬 API 는 버전에 따라 메서드가 다르다. 이 구현은 0.9.x 계열을
    가정했고, 설치본과 어긋나면 기동 시 명확히 실패하도록 했다(조용히 0 을
    보내면 디버깅이 지옥이 된다).
    """

    name = "carla"

    def __init__(self, host: str, port: int, role: str, vin: str,
                 speed_limit_fallback: float, timeout: float = 10.0,
                 spawn_ego: bool = False, ego_model: str = "vehicle.tesla.model3",
                 tm_port: int = 8000, geo_origin: tuple[float, float] | None = None,
                 raw_accel: bool = False, sync: bool = True,
                 fixed_delta: float = 0.05, tm_speed_diff: float = 0.0,
                 tm_leading_distance: float = 5.0, ego_id: int | None = None,
                 take_world: bool = False):
        self._host, self._port, self._role = host, port, role
        self._vin = vin
        self._fallback_limit = speed_limit_fallback
        self._timeout = timeout
        self._spawn_ego = spawn_ego
        self._ego_model = ego_model
        self._tm_port = tm_port
        # CARLA 맵의 지리 원점은 대개 (0,0) 이라 transform_to_geolocation 이
        # 위경도 0 근처 값을 준다. 실좌표로 보이게 하려면 기준점을 잡아 오프셋한다.
        self._geo_origin = geo_origin
        self._spawned = None      # 우리가 스폰했으면 종료 시 파괴한다
        self._client = None
        self._world = None
        self._ego = None
        self._t0 = None
        self._dist_km = 0.0
        self._last = None
        self._prev_speed_ms = None
        self._acc_ema = 0.0
        self._raw_accel = raw_accel
        self._parking = False    # 감속 중 (아직 D)
        self._parked = False     # 정차 완료 → 기어 P 보고
        # 출발 전에는 P 로 보고한다. 구독 앱 중에는 "D 가 아니었다가 D 로" 전이할 때만
        # 주행 시작으로 보는 것이 있어, 기어를 계속 D 로 고정해 보내면 그 엣지가 없어
        # 주행이 영영 시작되지 않는다.
        self._started = False
        self._trip_start_iso = ""   # 트립 시작(P→D) 시각 — Vehicle.StartTime

        # ── 동기 모드 / Traffic Manager ──────────────────────────────────
        # 비동기 모드(fixed_delta_seconds=None)의 TM 은 제어가 심하게 튄다.
        # 실측(28km/h 정속 순항 중 9초/60샘플):
        #     가속도 -3.51 ~ +5.42 m/s²,  표준편차 2.74
        #     급가속 임계(≥2.5) 초과 30% / 급감속 임계(≤-3.0) 초과 13%
        #     ego 제어값은 throttle=0.00 에 brake 만 0.42~0.70 으로 펌핑
        # 데몬(efficiency_detector)은 이걸 매초 HardAccel/HardBrake 로 분류해
        # 정상 주행 초(Steady/Coasting/Stable)가 **한 번도** 안 쌓였고, 효율
        # 주행률이 영원히 0 에 머물렀다. 물리 스텝을 고정해야 제어가 안정된다.
        self._sync = sync
        self._fixed_delta = fixed_delta
        self._tm_speed_diff = tm_speed_diff
        self._tm_leading_distance = tm_leading_distance
        self._tm = None
        self._orig_settings = None    # 종료 시 되돌릴 원래 월드 설정
        self._ticker = None
        self._tick_stop = threading.Event()
        self._last_sim_t = 0.0
        self._last_out = None
        self._ego_id = ego_id
        self._take_world = take_world

        # ── 월드에서의 역할 ─────────────────────────────────────────────
        # 브릿지는 아무 CARLA 환경에나 꽂아서 쓸 수 있어야 한다. 남이 띄운
        # 시나리오 스크립트(자기 ego 를 스폰해 직접 운전하는 류)와 같이 돌 때,
        # 브릿지가 월드 설정이나 차량 제어를 가로채면 그쪽이 깨진다.
        # 그래서 두 역할을 구분한다:
        #   owner : 우리가 ego 를 스폰했다 → 동기 모드 전환·틱·차량 제어 가능
        #   guest : 남의 차에 붙었다 → **관찰만** 한다. 월드 설정도, 오토파일럿도,
        #           제동도 건드리지 않는다(기어 P 는 보고만 바꾼다).
        self._owns_ego = False    # 우리가 스폰한 차인가
        self._owns_ticks = False  # world.tick() 의 주인인가

    def start(self) -> None:
        try:
            import carla  # noqa: F401
        except ImportError:
            sys.exit(
                "carla 파이썬 모듈을 import 할 수 없다.\n"
                "  CARLA 배포본의 PythonAPI/carla/dist/*.egg 를 PYTHONPATH 에 넣거나\n"
                "  pip install carla==<시뮬레이터와 같은 버전>"
            )
        import carla

        self._client = carla.Client(self._host, self._port)
        self._client.set_timeout(self._timeout)
        self._world = self._client.get_world()
        print(f"[carla] 맵={self._world.get_map().name}")

        # 남이 이미 동기 모드로 돌리는 월드라면, 스냅샷을 한 번 받아야 액터가
        # 보인다. 이걸 안 하면 차가 멀쩡히 달려도 get_actors() 가 빈 목록을 준다
        # (실측: wait_for_tick 없이 0대 / 직후 1대).
        try:
            if self._world.get_settings().synchronous_mode:
                print("[carla] 월드가 이미 동기 모드다 — 스냅샷 동기화 후 ego 를 찾는다")
                self._world.wait_for_tick(seconds=10.0)
        except Exception:
            pass

        if self._spawn_ego:
            self._ego = self._spawn(carla)
            self._owns_ego = True
        else:
            self._ego = self._find_ego()
        if self._ego is None:
            sys.exit(self._no_ego_message())
        for m in ("get_velocity", "get_acceleration", "get_transform",
                  "get_angular_velocity", "get_control"):
            if not hasattr(self._ego, m):
                sys.exit(f"CARLA actor 에 {m}() 가 없다 — API 버전 불일치. 확인 필요.")
        self._t0 = time.monotonic()
        self._last = time.monotonic()
        try:
            # 첫 dt 가 '월드 기동 이후 전체'가 되어버리면 가속도가 폭주한다.
            self._last_sim_t = self._world.get_snapshot().timestamp.elapsed_seconds
        except Exception:
            pass
        role = "주인(스폰)" if self._owns_ego else "손님(관찰 전용)"
        print(f"[carla] ego 연결: id={self._ego.id} type={self._ego.type_id} — {role}")
        self._configure_tm()
        self._enable_sync()

    def _find_ego(self):
        vehicles = list(self._world.get_actors().filter("vehicle.*"))

        # ① --carla-ego-id 로 명시 지정한 경우가 최우선
        if self._ego_id is not None:
            for a in vehicles:
                if a.id == self._ego_id:
                    print(f"[carla] --carla-ego-id={self._ego_id} 로 지정된 차량 사용")
                    return a
            print(f"[carla] 경고: id={self._ego_id} 차량이 월드에 없다")

        # ② role_name 일치
        for a in vehicles:
            if a.attributes.get("role_name") == self._role:
                return a

        # ③ 차가 딱 한 대뿐이면 고민할 게 없다. 남의 스크립트가 role_name 을
        #    안 붙이고 스폰하는 경우(대부분 'autopilot' 기본값)를 구제한다.
        if len(vehicles) == 1:
            a = vehicles[0]
            print(f"[carla] role_name={self._role!r} 차량은 없지만 월드에 차가 "
                  f"한 대뿐이다 — id={a.id} "
                  f"(role_name={a.attributes.get('role_name')!r}) 를 ego 로 쓴다")
            return a
        return None

    def _no_ego_message(self) -> str:
        """임의의 NPC 를 조용히 집지 않는다 — 방치된 월드의 차량은 대개 멈춰 있다."""
        rows = []
        import math as _m
        for a in self._world.get_actors().filter("vehicle.*"):
            v = a.get_velocity()
            kmh = 3.6 * _m.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
            rows.append(f"    id={a.id:<5} {a.type_id:<34} "
                        f"role_name={a.attributes.get('role_name')!r:<12} {kmh:5.1f}km/h")
        listing = "\n".join(rows) if rows else "    (차량 없음)"
        return (
            f"role_name='{self._role}' 인 차량을 찾지 못했다.\n"
            f"  월드의 차량:\n{listing}\n"
            "  해결:\n"
            "    --carla-spawn-ego        브릿지가 ego 를 스폰해 오토파일럿으로 주행시킨다\n"
            "    --carla-role <이름>      기존 차량의 role_name 을 지정한다\n"
            "  ※ 멈춰 있는 NPC 를 고르면 신호가 0 으로만 흐른다 — 속도 열을 확인해라."
        )

    def _spawn(self, carla):
        bp_lib = self._world.get_blueprint_library()
        try:
            bp = bp_lib.find(self._ego_model)
        except Exception:
            sys.exit(f"블루프린트 '{self._ego_model}' 를 찾을 수 없다 "
                     f"(--carla-ego-model 로 지정)")
        bp.set_attribute("role_name", self._role)

        spawn_points = self._world.get_map().get_spawn_points()
        if not spawn_points:
            sys.exit("맵에 스폰 포인트가 없다.")
        random.shuffle(spawn_points)
        actor = None
        for sp in spawn_points:
            actor = self._world.try_spawn_actor(bp, sp)
            if actor is not None:
                break
        if actor is None:
            sys.exit("빈 스폰 포인트를 찾지 못했다 — 월드가 차량으로 가득 찼을 수 있다. "
                     "CARLA 재시작을 권한다.")

        # Traffic Manager 로 주행시킨다. 방치된 월드의 NPC 는 멈춰 있으니
        # 우리 ego 만이라도 확실히 움직이게 한다.
        # TM 파라미터·동기 모드는 start() 의 _configure_tm()/_enable_sync() 가
        # 맡는다(기존 차량에 붙는 경로와 설정을 일원화하기 위해).
        try:
            actor.set_autopilot(True, self._tm_port)
            print(f"[carla] ego 스폰: id={actor.id} {actor.type_id} "
                  f"role_name={self._role!r} autopilot(tm:{self._tm_port}) ON")
        except Exception as e:
            print(f"[carla] 경고: 오토파일럿 설정 실패({e}) — 차량이 움직이지 않을 수 있다")
        self._spawned = actor
        return actor

    # ── Traffic Manager / 동기 모드 ─────────────────────────────────────
    def _configure_tm(self) -> None:
        """TM 기본값은 정속 순항에서도 브레이크를 펌핑한다. ego 만 길들인다.

        각 설정은 CARLA 버전에 따라 없을 수 있으므로 개별로 감싼다 — 하나가
        빠졌다고 브릿지가 죽을 이유는 없다.
        """
        if not self._owns_ego:
            # 남의 차는 TM 이 아니라 다른 것(BehaviorAgent 등)이 몰고 있을 수 있다.
            # 주행 정책을 말없이 덮어쓰면 그쪽 시나리오가 망가진다.
            print("[carla] 남의 ego 에 붙었다 — TM 설정은 건드리지 않는다 (관찰 전용)")
            return
        try:
            self._tm = self._client.get_trafficmanager(self._tm_port)
        except Exception as e:
            print(f"[carla] 경고: TM({self._tm_port}) 획득 실패({e}) — 기본 거동 사용")
            return

        applied = []
        for label, fn in (
            # 신호 준수 — 무시하면 교차로에서 급제동이 잦아진다
            ("ignore_lights 0%",
             lambda: self._tm.ignore_lights_percentage(self._ego, 0.0)),
            # 제한속도 대비 속도차. TM 기본은 30(=30% 감속)이라 가감속이 잦다.
            (f"speed_diff {self._tm_speed_diff:+.0f}%",
             lambda: self._tm.vehicle_percentage_speed_difference(
                 self._ego, self._tm_speed_diff)),
            # 앞차 간격. 너무 짧으면 따라붙었다 떨어지며 브레이크를 펌핑한다.
            (f"leading_dist {self._tm_leading_distance:.1f}m",
             lambda: self._tm.distance_to_leading_vehicle(
                 self._ego, self._tm_leading_distance)),
            # 자동 차선변경 — 불필요한 조향/감속이 횡·종 급가감속으로 잡힌다
            ("auto_lane_change OFF",
             lambda: self._tm.auto_lane_change(self._ego, False)),
        ):
            try:
                fn()
                applied.append(label)
            except Exception as e:
                print(f"[carla] 경고: TM {label} 설정 실패({e})")
        if applied:
            print(f"[carla] TM 설정: {', '.join(applied)}")

    def _enable_sync(self) -> None:
        """월드를 동기 모드로 바꾸고 고정 스텝 티커를 띄운다.

        동기 모드에서는 **정확히 한 클라이언트만** world.tick() 을 불러야 한다.
        그 역할을 이 티커 스레드가 전담한다(구독 스트림이 아니라 — 구독자가
        없는 동안에도 월드는 돌아야 뷰어가 멈추지 않는다).

        티커는 실시간에 맞춰 페이싱한다. 꽉 찬 루프로 돌리면 시뮬레이션이
        실시간보다 빨라져 주행거리·가속도 계산이 전부 어긋난다.
        """
        if not self._sync:
            print("[carla] 비동기 모드 유지 (--carla-no-sync) — 가속도가 튈 수 있다")
            return

        # 이미 누군가 동기 모드로 돌리고 있다면 그쪽이 틱의 주인이다.
        # 여기서 또 tick() 을 부르면 한 프레임을 두 번 밟아 시뮬레이션이 꼬인다.
        try:
            if self._world.get_settings().synchronous_mode:
                print("[carla] 동기 모드 주인이 따로 있다 — 틱은 그쪽에 맡기고 "
                      "얹혀 간다 (월드 설정 변경 없음)")
                return
        except Exception:
            pass

        # 남의 차에 붙었으면 월드 정책을 마음대로 바꾸지 않는다. 그 월드에서
        # 돌고 있는 스크립트가 wait_for_tick() 을 안 부르면 통째로 얼어붙는다.
        if not self._owns_ego and not self._take_world:
            print("[carla] 남의 ego + 비동기 월드 — 월드 설정을 건드리지 않는다.\n"
                  "        가속도 품질을 올리려면 그 스크립트를 동기 모드로 돌리거나,\n"
                  "        브릿지에 --carla-take-world 를 줘라(같이 도는 스크립트가\n"
                  "        wait_for_tick() 을 부르지 않으면 그쪽이 멈춘다).")
            return

        try:
            settings = self._world.get_settings()
            self._orig_settings = settings
            new = self._world.get_settings()
            new.synchronous_mode = True
            new.fixed_delta_seconds = self._fixed_delta
            self._world.apply_settings(new)
            if self._tm is not None:
                self._tm.set_synchronous_mode(True)
        except Exception as e:
            print(f"[carla] 경고: 동기 모드 진입 실패({e}) — 비동기로 진행한다")
            self._orig_settings = None
            self._sync = False
            return

        self._owns_ticks = True
        self._last_sim_t = self._world.get_snapshot().timestamp.elapsed_seconds
        self._tick_stop.clear()
        self._ticker = threading.Thread(target=self._tick_loop,
                                        name="carla-tick", daemon=True)
        self._ticker.start()
        print(f"[carla] 동기 모드 ON — fixed_delta={self._fixed_delta}s "
              f"({1.0 / self._fixed_delta:.0f}Hz), 티커 스레드 기동")
        print(f"[carla] ※ 비정상 종료로 월드가 멈추면 복구: "
              f"{os.path.basename(sys.argv[0])} --carla-unfreeze")

    def _tick_loop(self) -> None:
        next_at = time.monotonic()
        misses = 0
        while not self._tick_stop.is_set():
            try:
                self._world.tick()
            except Exception as e:
                if not self._tick_stop.is_set():
                    print(f"[carla] tick 실패: {e}")
                    time.sleep(0.5)
                continue
            next_at += self._fixed_delta
            sleep = next_at - time.monotonic()
            if sleep > 0:
                time.sleep(sleep)
            else:
                # 서버가 실시간을 못 따라간다 — 시뮬 시간이 벽시계보다 느려진다.
                misses += 1
                if misses in (100, 1000, 10000):
                    print(f"[carla] 경고: tick 이 실시간을 {misses}회 놓쳤다 "
                          f"(fixed_delta={self._fixed_delta}s 가 너무 촘촘하거나 "
                          f"서버가 과부하)")
                next_at = time.monotonic()

    def _restore_async(self) -> None:
        """월드를 원래(비동기) 설정으로 되돌린다.

        이걸 빼먹으면 브릿지가 내려간 뒤 월드가 **영영 멈춘 채** 남는다 —
        아무도 tick() 을 안 부르기 때문이다. 뷰어도 CARLA 도 죽은 것처럼 보인다.
        """
        if not self._owns_ticks:
            return      # 손님이었다 — 바꾼 게 없으니 되돌릴 것도 없다
        self._tick_stop.set()
        if self._ticker is not None:
            self._ticker.join(timeout=3.0)
            self._ticker = None
        if self._tm is not None:
            try:
                self._tm.set_synchronous_mode(False)
            except Exception:
                pass
        if self._orig_settings is not None:
            try:
                self._world.apply_settings(self._orig_settings)
                print("[carla] 월드 설정 복구 (비동기 모드)")
            except Exception as e:
                print(f"[carla] 경고: 월드 설정 복구 실패({e}) — "
                      f"CARLA 가 멈춰 있으면 --carla-unfreeze 로 풀어라")
            self._orig_settings = None

    def _parked_snapshot(self, tf, limit_hint):
        """출발 전/주차 상태 — 기어 P, RPM 0. 나머지는 정지값으로 채운다."""
        loc = tf.location
        out = {
            P.SPEED: "0.0", P.RPM: "0", P.IS_RUNNING: "false",
            P.SELECTED_GEAR: str(P.GEAR_P), P.CURRENT_GEAR: "0",
            P.ACCEL_PEDAL: "0", P.BRAKE_PEDAL: "0",
            P.STEER_ANGLE: "0.0", P.ACC_LON: "0.000", P.ACC_LAT: "0.000",
            P.YAW_RATE: "0.000", P.ALT: f"{loc.z:.1f}",
            P.HEADING: f"{tf.rotation.yaw % 360.0:.1f}",
            P.DIST_START: f"{self._dist_km:.3f}", P.TIME_START: "0.0",
            P.SPEED_LIMIT: f"{self._fallback_limit:.0f}",
            P.IS_BROKEN_DOWN: "false", P.FUEL_CONSUMED_START: "0.0",
            P.TRIP_DURATION: "0.0", P.BRAKE_LIGHT: "false",
            P.START_TIME: self._trip_start_iso,
        }
        if self._geo_origin is not None:
            olat, olon = self._geo_origin
            out[P.LAT] = f"{olat + loc.y / 111_320.0:.7f}"
            out[P.LON] = f"{olon + loc.x / (111_320.0 * max(0.1, math.cos(math.radians(olat)))):.7f}"
        return out

    @property
    def parked(self) -> bool:
        return self._parked

    def request_park(self) -> None:
        """오토파일럿을 끄고 제동해 세운 뒤 기어 P 를 보고한다."""
        if self._parking or self._parked:
            print("[carla] 이미 주차 중/완료")
            return
        if not self._owns_ego:
            # 남의 차를 멋대로 세우지 않는다. 데몬은 기어 P 를 **보기만** 하면
            # 세션을 닫으므로, 실제 제동 없이 보고값만 P 로 바꾸면 충분하다.
            self._parking = self._parked = True
            print("[carla] 주차 요청 — 남의 ego 라 제동은 하지 않고 기어 P 로 보고만 한다")
            return
        self._parking = True
        print("[carla] 주차 요청 — 감속 시작")
        try:
            import carla
            self._ego.set_autopilot(False, self._tm_port)
            self._ego.apply_control(
                carla.VehicleControl(throttle=0.0, brake=1.0, hand_brake=True))
        except Exception as e:
            print(f"[carla] 제동 적용 실패: {e}")

    def request_resume(self) -> None:
        """다시 주행시킨다 — 새 트립이 시작된다(기어 P→D)."""
        if not (self._parking or self._parked):
            print("[carla] 이미 주행 중")
            return
        self._parking = self._parked = False
        self._started = False    # 다시 P → 출발 감지 → D (새 트립 엣지)
        self._dist_km = 0.0
        self._t0 = time.monotonic()
        if not self._owns_ego:
            print("[carla] 주행 재개 — 남의 ego 라 제어는 하지 않는다 (이동 감지 시 D)")
            return
        try:
            import carla
            self._ego.apply_control(
                carla.VehicleControl(throttle=0.0, brake=0.0, hand_brake=False))
            self._ego.set_autopilot(True, self._tm_port)
            print("[carla] 주행 재개 — 오토파일럿 ON (새 트립)")
        except Exception as e:
            print(f"[carla] 재개 실패: {e}")

    def on_subscriber_attached(self) -> None:
        if self._ego is None:
            return
        self._parking = self._parked = False
        self._started = False          # 다시 P 로 — 이동 감지 시 D (트립 시작 엣지)
        self._dist_km = 0.0
        self._t0 = time.monotonic()
        self._prev_speed_ms = None
        self._acc_ema = 0.0
        print("[carla] 구독 감지 → 기어 P 로 재무장 (이동 시 D 전이)")
        if not self._owns_ego:
            # 남의 시나리오가 몰고 있는 차다. 오토파일럿을 걸면 그쪽 제어를
            # 빼앗아 시나리오가 통째로 어긋난다 — 트립 경계만 다시 잡고 만다.
            return
        try:
            import carla
            self._ego.apply_control(
                carla.VehicleControl(throttle=0.0, brake=0.0, hand_brake=False))
            self._ego.set_autopilot(True, self._tm_port)
        except Exception as e:
            print(f"[carla] 재무장 중 오토파일럿 설정 실패: {e}")

    def stop(self) -> None:
        # 순서 주의: 티커를 먼저 세우고 월드를 되돌린 뒤에 ego 를 파괴한다.
        # 반대로 하면 동기 모드인 채로 actor 를 지우게 되어 destroy() 가
        # tick 을 기다리다 타임아웃 난다.
        self._restore_async()
        if self._spawned is not None:
            try:
                self._spawned.set_autopilot(False, self._tm_port)
            except Exception:
                pass
            try:
                self._spawned.destroy()
                print(f"[carla] 스폰한 ego 파괴: id={self._spawned.id}")
            except Exception as e:
                print(f"[carla] ego 파괴 실패: {e}")
            self._spawned = None

    def poll(self) -> dict[str, str]:
        # dt 는 벽시계가 아니라 **시뮬레이션 시간**에서 뽑는다 — 월드가 동기든
        # 비동기든 마찬가지다.
        #
        # 벽시계를 쓰면 두 가지로 틀어진다:
        #   · 동기 모드: 서버가 실시간을 못 따라가면 시뮬 시간이 뒤처져, 거리는
        #     과대·가속도는 과소로 나온다.
        #   · 비동기 모드: 서버 물리 스텝이 불규칙한데 우리는 20Hz 벽시계로
        #     샘플링하니, 속도 차분이 스텝 경계와 어긋나 엘리어싱이 생긴다.
        #     같은 속도 샘플이 두 번 잡히거나(가속도 0), 두 스텝이 한 번에
        #     잡히면서(가속도 2배) 가짜 급가감속이 만들어진다.
        # 스냅샷 타임스탬프는 그 속도값이 실제로 언제 것인지 알려주므로,
        # dv/dt 가 월드 모드와 무관하게 물리적으로 옳아진다.
        #
        # 아직 물리 스텝이 안 넘어갔으면 직전 스냅샷을 그대로 돌려준다 —
        # dt≈0 으로 나누면 가속도가 발산한다.
        now = time.monotonic()
        sim_t = None
        try:
            sim_t = self._world.get_snapshot().timestamp.elapsed_seconds
        except Exception:
            pass
        if sim_t is not None:
            dt = sim_t - self._last_sim_t
            if dt <= 0.0:
                if self._last_out is not None:
                    return self._last_out
                dt = self._fixed_delta
            self._last_sim_t = sim_t
        else:
            dt = max(1e-3, now - self._last)   # 스냅샷을 못 읽으면 벽시계 폴백
        self._last = now

        v = self._ego.get_velocity()
        speed_ms = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
        speed_kmh = speed_ms * 3.6
        self._dist_km += speed_ms * dt / 1000.0

        tf = self._ego.get_transform()
        w = self._ego.get_angular_velocity()
        c = self._ego.get_control()
        yaw_rate_deg = w.z

        # ── 가속도 ───────────────────────────────────────────────────────
        # CARLA 의 get_acceleration() 은 정속 주행 중에도 ±2.4 m/s² 로 튄다
        # (실측: 표준편차 1.604 / 틱간 변화 1.815 — 속도 차분 대비 5배).
        # 그 노이즈가 그대로 급가속(HardAccel)·반복 가감속(SpeedChange) 오분류로
        # 이어지므로, 기본은 **속도 차분 + EMA** 를 쓴다.
        #   횡가속도는 평면 운동의 물리 관계 a_lat = v × ω 로 낸다.
        if self._raw_accel:
            a = self._ego.get_acceleration()
            yaw = math.radians(tf.rotation.yaw)
            acc_lon = a.x * math.cos(yaw) + a.y * math.sin(yaw)
            acc_lat = -a.x * math.sin(yaw) + a.y * math.cos(yaw)
        else:
            if self._prev_speed_ms is None:
                acc_raw = 0.0
            else:
                acc_raw = (speed_ms - self._prev_speed_ms) / dt
            alpha = 0.3
            self._acc_ema += alpha * (acc_raw - self._acc_ema)
            acc_lon = self._acc_ema
            acc_lat = speed_ms * math.radians(yaw_rate_deg)
        self._prev_speed_ms = speed_ms

        # ── 기어 ─────────────────────────────────────────────────────────
        # 오토파일럿은 hand_brake 를 쓰지 않으므로 CARLA 상태만으로는 기어 P 가
        # 나올 수 없다 → 트립이 영원히 끝나지 않는다. 주차는 명시적으로 요청한다
        # (SIGUSR1). 구독 앱은 기어 P 를 봐야 주행 종료로 처리한다.
        moving = speed_kmh > 0.1 or c.throttle > 0.01
        if not self._started:
            # 아직 출발 전 — 실제로 움직이기 시작하면 D 로 넘어간다(P→D 엣지 생성)
            if speed_kmh > 1.0:
                self._started = True
                self._t0 = time.monotonic()
                self._dist_km = 0.0
                self._trip_start_iso = datetime.now(timezone.utc).isoformat(
                    timespec="milliseconds")
                print(f"[carla] 출발 감지 → 기어 D (트립 시작 {self._trip_start_iso})")
            else:
                self._last_out = self._parked_snapshot(tf, limit_hint=None)
                return self._last_out
        if self._parked:
            gear, rpm, moving = P.GEAR_P, 0, False
            accel_pedal_override, brake_override = 0.0, 0.0
        elif self._parking:
            gear = P.GEAR_D
            rpm = 0 if speed_kmh < 0.5 else int(700 + speed_kmh * 78)
            accel_pedal_override, brake_override = 0.0, 100.0
            if speed_kmh < 1.0:
                self._parked = True
                print("[carla] 정차 완료 → 기어 P (트립 종료)")
        else:
            gear = P.GEAR_D
            rpm = 0 if not moving else int(700 + speed_kmh * 78)
            accel_pedal_override = brake_override = None

        # 제한속도: CARLA 가 주면 쓰고, 없으면 폴백값
        limit = self._fallback_limit
        try:
            got = self._ego.get_speed_limit()
            if got and got > 0:
                limit = float(got)
        except Exception:
            pass  # API 부재 — 폴백 사용

        loc = tf.location
        lat = lon = None
        if self._geo_origin is not None:
            # CARLA 로컬 좌표(m)를 기준점에서 오프셋해 그럴듯한 위경도로 만든다.
            olat, olon = self._geo_origin
            lat = olat + loc.y / 111_320.0
            lon = olon + loc.x / (111_320.0 * max(0.1, math.cos(math.radians(olat))))
        else:
            try:
                geo = self._world.get_map().transform_to_geolocation(loc)
                lat, lon = geo.latitude, geo.longitude
            except Exception:
                pass

        out = {
            P.SPEED: f"{speed_kmh:.1f}",
            P.RPM: str(rpm),
            P.IS_RUNNING: "true" if moving else "false",
            P.SELECTED_GEAR: str(gear),
            P.CURRENT_GEAR: str(max(0, getattr(c, "gear", 0))),
            P.ACCEL_PEDAL: str(int(c.throttle * 100)
                                if accel_pedal_override is None
                                else int(accel_pedal_override)),
            P.BRAKE_PEDAL: str(int(c.brake * 100)
                               if brake_override is None
                               else int(brake_override)),
            P.STEER_ANGLE: f"{c.steer * 450.0:.1f}",   # 정규화 조향 → 실제 각도 근사
            P.ACC_LON: f"{acc_lon:.3f}",
            P.ACC_LAT: f"{acc_lat:.3f}",
            P.YAW_RATE: f"{yaw_rate_deg:.3f}",
            P.ALT: f"{loc.z:.1f}",
            P.HEADING: f"{tf.rotation.yaw % 360.0:.1f}",
            P.DIST_START: f"{self._dist_km:.3f}",
            P.TIME_START: f"{now - self._t0:.1f}",
            P.SPEED_LIMIT: f"{limit:.0f}",
            P.IS_BROKEN_DOWN: "false",
            P.FUEL_CONSUMED_START: "0.0",   # 전기차 — 연료 소비 없음
            P.TRIP_DURATION: f"{now - self._t0:.1f}",
            P.BRAKE_LIGHT: "true" if (c.brake > 0.01 or self._parking) else "false",
            P.START_TIME: self._trip_start_iso,
        }
        if lat is not None and lon is not None:
            out[P.LAT] = f"{lat:.7f}"
            out[P.LON] = f"{lon:.7f}"
        self._last_out = out
        return out


# ── gRPC 서비스 ──────────────────────────────────────────────────────────
class VissProviderServicer(PB_GRPC.VISSServicer):
    """VISS 서버가 붙어 구독하는 상류 프로바이더.

    실질적으로 `SubscribeRequest` 하나만 쓰인다(GrpcProvider 는 Get/Set 을
    호출하지 않는다). 나머지는 진단·수동 확인 편의를 위해 최소 구현했다.
    """

    def __init__(self, source: SignalSource, rate_hz: float,
                 static_signals: dict[str, str], verbose: bool):
        self._source = source
        self._period = 1.0 / rate_hz
        self._static = static_signals
        self._verbose = verbose
        self._snapshot: dict[str, str] = {}
        self._lock = threading.Lock()
        self._streams = itertools.count(1)
        self._sent = 0

    # 최신 스냅샷 (Get 용) ------------------------------------------------
    def _latest(self) -> dict[str, str]:
        with self._lock:
            return dict(self._snapshot)

    def _tick(self) -> dict[str, str]:
        vals = dict(self._static)
        vals.update(self._source.poll())
        with self._lock:
            self._snapshot = vals
        return vals

    # 메시지 조립 --------------------------------------------------------
    def _event(self, sub_id: str, values: dict[str, str]):
        ts = str(now_ms())
        msg = PB.SubscribeStreamMessage(
            MType=PB.SubscribeResponseType.EVENT,
            Status=PB.ResponseStatus.SUCCESS,
        )
        msg.Event.SubscriptionId = sub_id
        msg.Event.Ts = ts
        pack = msg.Event.SuccessResponse.DataPack
        for path, value in values.items():
            d = pack.Data.add()
            d.Path = path
            dp = d.Dp.add()
            dp.Value = value
            dp.Ts = ts
        return msg

    # RPC ----------------------------------------------------------------
    def SubscribeRequest(self, request, context):
        sub_id = f"bridge-{next(self._streams)}-{uuid.uuid4().hex[:8]}"
        peer = context.peer()
        print(f"[sub] path={request.Path!r} requestId={request.RequestId!r} "
              f"peer={peer} → subscriptionId={sub_id}")
        self._source.on_subscriber_attached()

        # 1) 반드시 RESPONSE 를 먼저 — 이걸 못 읽으면 서버가 조용히 구독 실패한다
        first = PB.SubscribeStreamMessage(
            MType=PB.SubscribeResponseType.RESPONSE,
            Status=PB.ResponseStatus.SUCCESS,
        )
        first.Response.SubscriptionId = sub_id
        first.Response.RequestId = request.RequestId
        first.Response.Ts = str(now_ms())
        yield first

        # 2) 이후 EVENT 스트리밍
        next_at = time.monotonic()
        try:
            while context.is_active():
                values = self._tick()
                yield self._event(sub_id, values)
                self._sent += 1
                if self._verbose and self._sent % 20 == 0:
                    print(f"  [{self._sent:>6}] speed={values.get(P.SPEED)} "
                          f"gear={values.get(P.SELECTED_GEAR)} "
                          f"rpm={values.get(P.RPM)} "
                          f"accel={values.get(P.ACCEL_PEDAL)} "
                          f"brake={values.get(P.BRAKE_PEDAL)}")
                if getattr(self._source, "finished", False):
                    print("[sub] 소스가 주행 사이클을 끝냈다 — 스트림 유지 (정차 상태 송출)")
                next_at += self._period
                sleep = next_at - time.monotonic()
                if sleep > 0:
                    time.sleep(sleep)
                else:
                    next_at = time.monotonic()   # 밀렸으면 리셋(누적 방지)
        except Exception as e:  # 클라이언트 취소 등
            print(f"[sub] {sub_id} 종료: {type(e).__name__}: {e}")
        finally:
            print(f"[sub] {sub_id} 스트림 닫힘 (총 {self._sent} 이벤트)")

    def GetRequest(self, request, context):
        vals = self._latest()
        resp = PB.GetResponseMessage(
            Status=PB.ResponseStatus.SUCCESS, Ts=str(now_ms())
        )
        resp.RequestId = request.RequestId
        pack = resp.SuccessResponse.DataPack
        for path, value in vals.items():
            if request.Path in ("Vehicle.*", "Vehicle", "") or path.startswith(request.Path):
                d = pack.Data.add()
                d.Path = path
                dp = d.Dp.add()
                dp.Value = value
                dp.Ts = str(now_ms())
        return resp

    def SetRequest(self, request, context):
        # 상류 프로바이더에 쓰기는 지원하지 않는다(시뮬레이터가 진실의 원천).
        resp = PB.SetResponseMessage(
            Status=PB.ResponseStatus.ERROR, Ts=str(now_ms())
        )
        resp.RequestId = request.RequestId
        resp.ErrorResponse.Number = "400"
        resp.ErrorResponse.Reason = "read_only_provider"
        resp.ErrorResponse.Description = "브릿지는 시뮬레이터 신호를 읽기 전용으로 공급한다"
        return resp

    def UnsubscribeRequest(self, request, context):
        # 스트림 취소로 처리된다(context.is_active() 가 False 가 됨).
        resp = PB.UnsubscribeResponseMessage(
            Status=PB.ResponseStatus.SUCCESS, Ts=str(now_ms())
        )
        resp.RequestId = request.RequestId
        print(f"[unsub] {request.SubscriptionId}")
        return resp


# ── 엔트리포인트 ─────────────────────────────────────────────────────────
def main() -> int:
    ap = argparse.ArgumentParser(
        description="CARLA → VISS 신호 브릿지 (상류 gRPC 프로바이더)",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("사용법")[1].split("알려진 함정")[0] if "사용법" in __doc__ else None,
    )
    ap.add_argument("--listen", default="0.0.0.0:50052",
                    help="바인드 주소 (기본 0.0.0.0:50052). 보드에서 테스트할 땐 "
                         "applaunchd 가 50052 를 쓰므로 다른 포트를 써라")
    ap.add_argument("--source", choices=("synthetic", "carla"), default="synthetic",
                    help="신호 소스 (기본 synthetic — CARLA 없이 체인 검증)")
    ap.add_argument("--rate", type=float, default=20.0,
                    help="송출 주기 Hz (기본 20 = 50ms, 데몬 프레임 주기와 동일)")
    ap.add_argument("--vin", default="KPBPS3AT1SP094898",
                    help="VIN — 앱의 차량 식별에 쓰인다")
    ap.add_argument("--speed-limit", type=float, default=80.0,
                    help="제한속도 km/h. CARLA 가 주면 그 값이 우선 "
                         "(⚠ 보드 ADS 트리에 ISA.TargetSpeed 노드가 없어 현재는 소비되지 않음)")
    ap.add_argument("--carla-host", default="127.0.0.1")
    ap.add_argument("--carla-port", type=int, default=2000)
    ap.add_argument("--carla-role", default="hero",
                    help="ego 차량의 role_name (기본 hero)")
    ap.add_argument("--carla-spawn-ego", action="store_true",
                    help="브릿지가 ego 를 직접 스폰해 오토파일럿으로 주행시킨다. "
                         "방치된 월드의 NPC 는 대개 멈춰 있어 이 옵션이 필요하다. "
                         "종료 시 파괴한다")
    ap.add_argument("--carla-ego-model", default="vehicle.tesla.model3",
                    help="스폰할 블루프린트 (기본 vehicle.tesla.model3 — EV 타깃)")
    ap.add_argument("--carla-tm-port", type=int, default=8000,
                    help="Traffic Manager 포트 (기본 8000)")
    ap.add_argument("--carla-raw-accel", action="store_true",
                    help="CARLA get_acceleration() 을 그대로 쓴다. 기본은 속도 차분+EMA — "
                         "CARLA 원값은 정속 중에도 ±2.4m/s2 로 튀어 급가속으로 오분류된다(실측)")
    ap.add_argument("--carla-no-sync", dest="carla_sync", action="store_false",
                    help="월드를 비동기 모드로 둔다(권장하지 않음). 기본은 동기 모드 — "
                         "비동기 TM 은 정속 순항 중에도 가속도가 ±3m/s2 로 튀어 "
                         "데몬이 매초 급가속/급감속으로 오분류한다(실측 표준편차 2.74)")
    ap.set_defaults(carla_sync=True)
    ap.add_argument("--carla-fixed-delta", type=float, default=0.05,
                    help="동기 모드 물리 스텝(초). 기본 0.05 = 20Hz — --rate 와 맞춘다")
    ap.add_argument("--carla-tm-speed-diff", type=float, default=0.0,
                    help="제한속도 대비 목표속도 차(%%). TM 기본은 30(=30%% 감속)이라 "
                         "가감속이 잦다. 0 = 제한속도 준수, 음수 = 더 빠르게")
    ap.add_argument("--carla-tm-leading-distance", type=float, default=5.0,
                    help="앞차와 유지할 간격(m). 짧으면 따라붙었다 떨어지며 "
                         "브레이크를 펌핑한다 (기본 5.0)")
    ap.add_argument("--carla-ego-id", type=int, default=None,
                    help="붙을 차량의 actor id 를 직접 지정한다. 남의 스크립트가 "
                         "role_name 없이 여러 대를 스폰한 월드에서 쓴다")
    ap.add_argument("--carla-take-world", action="store_true",
                    help="남의 ego 에 붙었어도 월드를 동기 모드로 전환한다. 같이 도는 "
                         "스크립트가 wait_for_tick() 을 안 부르면 그쪽이 멈추므로 주의")
    ap.add_argument("--carla-unfreeze", action="store_true",
                    help="CARLA 월드를 비동기 모드로 되돌리고 즉시 종료한다. "
                         "브릿지가 비정상 종료돼 월드가 멈춘 채 남았을 때 쓴다")
    ap.add_argument("--geo-origin", default="37.4512,126.6321",
                    help="CARLA 로컬 좌표를 위경도로 바꿀 기준점 'lat,lon'. "
                         "Town10 등은 지리 원점이 (0,0) 이라 그대로 쓰면 위경도가 0 근처가 "
                         "된다. 'carla' 를 주면 맵의 transform_to_geolocation 을 쓴다")
    ap.add_argument("--no-loop", action="store_true",
                    help="synthetic: 주행 사이클을 1회만 돌린다")
    ap.add_argument("--shutdown-park-timeout", type=float, default=8.0,
                    help="종료 시 기어 P 송출을 기다릴 최대 시간(초). 0 이면 "
                         "즉시 종료 — 데몬의 신호 끊김 타임아웃에 맡긴다")
    ap.add_argument("-v", "--verbose", action="store_true",
                    help="1초마다 송출 값 요약 출력")
    args = ap.parse_args()
    # 파이프·journald 로 리다이렉트될 때도 로그가 바로 보이게 한다
    try:
        sys.stdout.reconfigure(line_buffering=True)
    except Exception:
        pass

    if args.carla_unfreeze:
        return _unfreeze_world(args.carla_host, args.carla_port, args.carla_tm_port)

    if args.source == "carla":
        source: SignalSource = CarlaSource(
            args.carla_host, args.carla_port, args.carla_role,
            args.vin, args.speed_limit,
            spawn_ego=args.carla_spawn_ego,
            ego_model=args.carla_ego_model,
            tm_port=args.carla_tm_port,
            geo_origin=_parse_origin(args.geo_origin),
            raw_accel=args.carla_raw_accel,
            sync=args.carla_sync,
            fixed_delta=args.carla_fixed_delta,
            tm_speed_diff=args.carla_tm_speed_diff,
            tm_leading_distance=args.carla_tm_leading_distance,
            ego_id=args.carla_ego_id,
            take_world=args.carla_take_world)
    else:
        source = SyntheticSource(args.vin, args.speed_limit, loop=not args.no_loop)
    source.start()

    # 주행 내내 안 바뀌는 값 — 매 틱 같이 실어 보낸다(구독자가 언제 붙어도 받게)
    # StartTime 은 정적 값이면 안 된다. 서버는 TripStart~TripEnd 로 평균속도를
    # 계산하는데(실측: 1.431km / 61.8분 = 1.389km/h — 서버값과 정확히 일치),
    # 프로세스 기동 시각을 넣으면 트립이 길어진 것으로 잡혀 속도가 뭉개진다.
    # → 소스가 트립 시작마다 갱신한다.
    static = {P.VIN: args.vin}

    servicer = VissProviderServicer(source, args.rate, static, args.verbose)
    server = grpc.server(
        futures.ThreadPoolExecutor(max_workers=8),
        options=[("grpc.so_reuseport", 0)],
    )
    PB_GRPC.add_VISSServicer_to_server(servicer, server)
    try:
        server.add_insecure_port(args.listen)
    except Exception as e:
        return _fail(f"{args.listen} 바인드 실패: {e}")

    server.start()
    print(f"VISS 브릿지 기동 — listen={args.listen} source={source.name} "
          f"rate={args.rate}Hz")
    print(f"  VISS 서버를 이 브릿지에 붙이려면: "
          f"--grpc-provider-addr <이 호스트 IP>:{args.listen.rsplit(':', 1)[-1]}")
    print("  Ctrl+C 로 종료")
    if args.source == "synthetic":
        # 기본값이 synthetic 이라 인자를 빠뜨리면 조용히 가짜 신호가 나간다.
        # 합성 사이클은 주기적으로 기어 P 로 돌아가므로 구독 앱이 주행 중 ↔
        # 주행 후를 오가고, 트립이 1분 남짓마다 새로 열린다 — CARLA 주행이
        # 고장 난 것처럼 보이지만 브릿지를 잘못 띄운 것이다(실측 2026-09-30).
        print("  ⚠️  합성 신호 모드다 — CARLA 값이 아니다.")
        print("     사이클이 주기적으로 기어 P 로 돌아가 트립이 계속 다시 열린다.")
        print("     CARLA 로 주행하려면: --source carla --carla-role ego_vehicle")

    print(f"  주행 종료(기어 P): kill -USR1 {os.getpid()}")
    print(f"  주행 재개:          kill -USR2 {os.getpid()}")

    stop = threading.Event()
    for s in (signal.SIGINT, signal.SIGTERM):
        signal.signal(s, lambda *_: stop.set())
    signal.signal(signal.SIGUSR1, lambda *_: source.request_park())
    signal.signal(signal.SIGUSR2, lambda *_: source.request_resume())
    try:
        stop.wait()
    finally:
        # 종료 = 주행 종료다. 그냥 죽으면 데몬이 기어 P 를 못 봐서 세션이 열린 채로
        # 남고, 앱이 "주행 중" 화면에 얼어붙는다(데몬의 신호 끊김 타임아웃이 30초
        # 뒤 정리하긴 하지만, 정상 종료라면 즉시 깔끔하게 닫는 편이 낫다).
        # → 기어 P 를 보내고 데몬이 받아갈 시간을 준 뒤 내려간다.
        print("\n종료 중… 주행 종료(기어 P) 송출")
        try:
            source.request_park()
            deadline = time.monotonic() + args.shutdown_park_timeout
            while time.monotonic() < deadline:
                if getattr(source, "parked", False):
                    break
                time.sleep(0.2)
            # 정차 보고가 구독자에게 흘러갈 시간 (송출 주기 몇 틱)
            time.sleep(min(2.0, args.shutdown_park_timeout))
        except Exception as e:
            print(f"  주차 송출 실패(무시): {e}")
        source.stop()
        server.stop(grace=2).wait()
    return 0


def _unfreeze_world(host: str, port: int, tm_port: int) -> int:
    """동기 모드로 멈춰버린 CARLA 월드를 되살린다.

    브릿지가 SIGKILL 등으로 복구 루틴을 못 돌고 죽으면, 월드는 동기 모드인 채로
    남고 아무도 tick() 을 부르지 않아 시뮬레이션이 그대로 얼어붙는다. 이 경로는
    설정만 비동기로 되돌리고 빠진다(액터는 건드리지 않는다).
    """
    try:
        import carla
    except ImportError:
        return _fail("carla 파이썬 모듈이 없다")
    try:
        client = carla.Client(host, port)
        client.set_timeout(10.0)
        world = client.get_world()
        st = world.get_settings()
        print(f"현재: synchronous_mode={st.synchronous_mode} "
              f"fixed_delta_seconds={st.fixed_delta_seconds}")
        if not st.synchronous_mode:
            print("이미 비동기 모드다 — 할 일 없음")
            return 0
        st.synchronous_mode = False
        st.fixed_delta_seconds = None
        world.apply_settings(st)
        try:
            client.get_trafficmanager(tm_port).set_synchronous_mode(False)
        except Exception:
            pass
        print("비동기 모드로 되돌렸다 — 월드가 다시 흐른다")
        return 0
    except Exception as e:
        return _fail(f"복구 실패: {e}")


def _parse_origin(v: str):
    if v.strip().lower() == "carla":
        return None
    try:
        lat, lon = (float(x) for x in v.split(","))
        return (lat, lon)
    except Exception:
        sys.exit(f"--geo-origin 형식이 잘못됐다: {v!r} ('lat,lon' 또는 'carla')")


def _fail(msg: str) -> int:
    print(f"오류: {msg}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
