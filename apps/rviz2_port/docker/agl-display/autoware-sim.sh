#!/bin/bash
# Autoware 자율주행 시뮬레이션 트리거 — 보드 rviz2 시각화 검증용
#
# 151 보드(Autoware planning simulator)에 경로를 넣고 autonomous 로 engage 해
# 실제로 주행시킨다. 81 보드의 rviz2(우리 이미지, ROS_DOMAIN_ID=42)가 그 주행을
# 실시간으로 그린다 — Motion=Moving / 기어 D / 남은거리·ETA / 초록 궤적.
#
# 실행 위치: **Autoware 호스트(151)** — `docker exec autoware-decision` 가 되는 곳.
#   ssh beyhpc@172.16.10.151 'bash -s' < autoware-sim.sh
#
# 경로는 ROUTE 로 고른다 — 맵마다 좌표계가 달라 **맵에 맞는 프리셋**을 써야 한다:
#   kcity  (기본) K-City(KCity_map_251231, MGRS 52SCG) 남행 직선 약 300m, lanelet 19530 계열.
#          151 docker·k3s 디폴트 맵이 K-City 다. 600m 전체 체인(목표 y=23902)은 약 5분이라 반복
#          시험에는 길어 중간(y=24080)에서 끊었다(실측 2026-10-28).
#   sample sample-map-planning(UTM 54SVE) 794m 루프(lanelet 4 → 99, 115초 완주, 목표 오차 5cm).
#          ⚠️ K-City 에 이 좌표를 넣으면 "The planned route is empty." 로 실패한다(실측).
# 다른 경로는 autoware-lane-chain.py 로 후보를 뽑아 EGO/GOAL 로 넘긴다(MGRS 맵은 PROJECTOR=MGRS).
#
# 환경변수:
#   ROUTE kcity | sample (기본 kcity) — EGO/GOAL 을 주면 그 값이 이긴다
#   EGO   "x y qz qw"   초기 위치·자세
#   GOAL  "x y qz qw"   목표 위치·자세
#   CTR   컨테이너명    (기본 autoware-decision — AD API 서비스가 있는 파트). docker 에 없으면
#         k3s Deployment 로 보고 kubectl exec (NS 기본 adsw, KUBECTL 기본 /usr/local/bin/kubectl)
#   DOMAIN ROS_DOMAIN_ID (기본 42 — adsw junohb 파티션과 동일)
#   TRACK 추적 횟수     (기본 48 → 5초 간격 = 최대 4분, 목표 2 m 안 정지 2회 연속이면 조기 종료)
#   VLIMIT_KMH 속도 상한 km/h (비우면 이미지 기본 — max_vel 4.17 m/s = 15 km/h).
#         engage 직전에 external_velocity_limit_selector·velocity_smoother 의 max_vel 과 외부 속도 제한
#         (max_velocity_default)을 함께 올린다 — 하나만 올리면 나머지에 막힌다(실측).
#   PHASE all(기본) | init | engage — 목적지를 rviz2 화면(2D Goal Pose)에서 찍을 때 나눈다:
#         init   = 정지·경로 해제·초기 위치까지(목적지는 넣지 않는다)
#         engage = 경로가 잡히기를(ROUTE_WAIT 초, 기본 120) 기다린 뒤 engage·추적. GOAL 은 도착 판정에만 쓴다
set -e

CTR="${CTR:-autoware-decision}"
DOMAIN="${DOMAIN:-42}"
case "${ROUTE:-kcity}" in
  kcity)  DEF_EGO="2671.703 24382.219 -0.705266 0.708943"; DEF_GOAL="2673.2 24080.0 -0.707107 0.707107" ;;
  sample) DEF_EGO="3655.152 73490.295 0.981391 0.192022"; DEF_GOAL="3656.523 73465.238 -0.661011 0.750376" ;;
  *) echo "ROUTE 는 kcity | sample: ${ROUTE}" >&2; exit 2 ;;
esac
EGO="${EGO:-$DEF_EGO}"
GOAL="${GOAL:-$DEF_GOAL}"
TRACK="${TRACK:-48}"

read -r ex ey ez ew <<< "$EGO"
read -r gx gy gz gw <<< "$GOAL"

# docker 로 떠 있으면 docker exec, 아니면 k3s(ArgoCD) 워크로드 — 같은 이름의 Deployment 에 kubectl exec.
# k3s 파티션은 k3s 내장 containerd 에서 돌아 docker 에서 보이지 않는다(워크로드 모드 k3s).
ENVS=(ROS_DOMAIN_ID="$DOMAIN" EX="$ex" EY="$ey" EZ="$ez" EW="$ew" GX="$gx" GY="$gy" GZ="$gz" GW="$gw" TRACK="$TRACK"
      PHASE="${PHASE:-all}" ROUTE_WAIT="${ROUTE_WAIT:-120}" VLIMIT_KMH="${VLIMIT_KMH:-}")
if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$CTR"; then
    RUN=(docker exec -i); for e in "${ENVS[@]}"; do RUN+=(-e "$e"); done; RUN+=("$CTR")
else
    RUN=("${KUBECTL:-/usr/local/bin/kubectl}" -n "${NS:-adsw}" exec -i "deploy/$CTR" -- env "${ENVS[@]}")
fi
"${RUN[@]}" bash <<'INNER'
set -e
source /opt/ros/humble/setup.bash 2>/dev/null || true
source /opt/autoware/setup.bash 2>/dev/null || true
# 이 스크립트의 ros2 CLI 는 UDP 만 쓴다 — Autoware 노드와 Fast DDS 공유메모리(SHM)를 섞지 않는다.
# CLI 를 timeout -k 로 죽이면 SHM 포트 잠금이 남고("open_and_lock_file failed"), 같은 시각
# decision 의 component_container 가 rmw_fastrtps __rmw_wait 에서 SIGSEGV 로 죽었다(151 실측 2026-10-28).
cat > /tmp/oss-sim-udp-only.xml <<'XML'
<?xml version="1.0" encoding="UTF-8" ?>
<profiles xmlns="http://www.eprosima.com/XMLSchemas/fastRTPS_Profiles">
  <transport_descriptors>
    <transport_descriptor><transport_id>udp_only</transport_id><type>UDPv4</type></transport_descriptor>
  </transport_descriptors>
  <participant profile_name="oss_sim_udp_only" is_default_profile="true">
    <rtps>
      <userTransports><transport_id>udp_only</transport_id></userTransports>
      <useBuiltinTransports>false</useBuiltinTransports>
    </rtps>
  </participant>
</profiles>
XML
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/oss-sim-udp-only.xml
# 서비스 호출·토픽 조회는 전부 timeout -k 를 건다(ros2 가 TERM 을 무시하고 멈춘 채 남은 실측 —
# docker/kubectl exec 가 3 시간 남아 있었다). 응답이 유실되면(control 로그 "failed to send response
# ... (timeout)") ros2 service call 이 영원히 기다려 스크립트가 멈췄다(151 실측 2026-10-28).

if [ "$PHASE" != engage ]; then
# 1) STOP 모드로 내린 뒤 경로 해제. autonomous 상태에서는 clear_route 가 거부된다
#    ("The route is already set." / success=False) — 실측.
timeout -k 3 20 ros2 service call /api/operation_mode/change_to_stop \
  autoware_adapi_v1_msgs/srv/ChangeOperationMode "{}" >/dev/null 2>&1 || true
sleep 2
timeout -k 3 20 ros2 service call /api/routing/clear_route \
  autoware_adapi_v1_msgs/srv/ClearRoute "{}" 2>&1 | grep -oE "success=(True|False)" | head -1 | sed 's/^/clear:  /'
sleep 2

# 2) 초기 위치. 토픽은 /initialpose3d (rviz2 의 /initialpose 가 아니다 — 실측).
#    한 번 publish 로는 놓치는 경우가 있어 -t 5.
#    초기 포즈가 **실제로 반영됐는지 확인한 뒤** 라우팅해야 한다. 시뮬레이터가 대기
#    상태(컨트롤 파티션 재기동 직후 등)면 발행을 안 해 포즈가 늦게 반영되고, 그 상태로
#    set_route_points 를 부르면 서비스는 success=True 를 주지만 behavior 쪽에서
#    `route_handler: Failed to find a proper route!` 로 실패해 궤적이 안 나온다(실측).
for _p in 1 2 3 4 5; do
    ros2 topic pub -t 5 /initialpose3d geometry_msgs/msg/PoseWithCovarianceStamped \
     "{header: {frame_id: map}, pose: {pose: {position: {x: $EX, y: $EY, z: 0.0},
       orientation: {z: $EZ, w: $EW}}, covariance: [0.25,0,0,0,0,0, 0,0.25,0,0,0,0,
       0,0,0,0,0,0, 0,0,0,0,0,0, 0,0,0,0,0,0, 0,0,0,0,0,0.07]}}" >/dev/null 2>&1
    sleep 6
    _cur="$(timeout -k 3 10 ros2 topic echo --once /localization/kinematic_state 2>/dev/null \
            | sed -n '/position:/,+2p' | grep -oE '[-0-9.]+' | head -2 | tr '\n' ' ')"
    if [ -n "$_cur" ] && awk -v c="$_cur" -v x="$EX" -v y="$EY" \
         'BEGIN{split(c,a," "); exit !(((a[1]-x)^2+(a[2]-y)^2) < 4)}'; then
        echo "초기포즈 반영 확인: $_cur"
        break
    fi
    echo "  (초기포즈 미반영 — 재발행 ${_p}/5, 현재=${_cur:-없음})"
done

fi
[ "$PHASE" = init ] && exit 0

# 3) 목표. 실패 사유는 message 로 온다:
#    "The planned route is empty." = 라우팅 그래프상 시작→목표 연결 없음
#    (기하적으로 가까워도 lanelet 관계가 없으면 실패 → autoware-lane-chain.py 사용)
if [ "$PHASE" = engage ]; then
  # 목적지는 rviz2 의 2D Goal Pose 가 넣는다(/planning/mission_planning/goal → routing_adaptor →
  # set_route_points). 경로 상태가 SET(2)이 될 때까지 기다린다(RouteState: 1 UNSET 2 SET 3 ARRIVED).
  _rs=""
  for _w in $(seq 1 $(( ROUTE_WAIT / 3 ))); do
    _rs="$(timeout -k 3 5 ros2 topic echo --once /api/routing/state 2>/dev/null | grep -oE 'state: [0-9]+' | head -1)"
    [ "$_rs" = "state: 2" ] && break
    sleep 3
  done
  if [ "$_rs" = "state: 2" ]; then echo "route:  success=True message='rviz2 2D Goal Pose'"
  else echo "route:  success=False message='rviz2 목적지 대기 시간 초과(${_rs:-상태없음})'"; fi
else
timeout -k 3 20 ros2 service call /api/routing/set_route_points autoware_adapi_v1_msgs/srv/SetRoutePoints \
 "{header: {frame_id: map}, goal: {position: {x: $GX, y: $GY, z: 0.0},
   orientation: {z: $GZ, w: $GW}}, waypoints: []}" 2>&1 \
   | grep -oE "success=(True|False)|message='[^']*'" | tr '\n' ' ' | sed 's/^/route:  /'; echo
fi
sleep 4
printf 'lanes:  '; timeout -k 3 10 ros2 topic echo --once /planning/mission_planning/route 2>/dev/null \
  | grep -oE "id: [0-9]+" | wc -l

# 3-b) **모드 토글로 operation mode state 를 강제 발행** (파티션 재기동 후 필수).
#    실측: `/system/operation_mode/state` 는 모드가 바뀔 때만 발행된다. 파티션을
#    재기동하면 늦게 올라온 scenario_selector 가 그 샘플을 못 받아
#    "Waiting for operation mode state." 에서 멈추고 → behavior_path_planner
#    "waiting for scenario_topic" → **trajectory 미발행** →
#    `is_autonomous_mode_available: false` → engage 가 success=False 로 거부된다.
#    local→stop 으로 한 번 왕복하면 샘플이 발행되어 체인이 풀린다(실측: 직후
#    trajectory 9.9Hz, autonomous 가용 true).
# 토글은 1회성이면 타이밍을 놓친다 — 컨트롤 파티션이 방금 재기동된 경우 노드가 아직
# 준비되지 않아 상태 샘플이 안 나가고, 그러면 궤적이 안 생겨 engage 가 거부된다(실측:
# 174회 연속 성공 후 175회차에서 재현). **가용 상태가 될 때까지 재토글하며 폴링**한다.
_avail=""
for _try in 1 2 3 4 5 6; do
    timeout -k 3 20 ros2 service call /api/operation_mode/change_to_local \
      autoware_adapi_v1_msgs/srv/ChangeOperationMode "{}" >/dev/null 2>&1 || true
    sleep 3
    timeout -k 3 20 ros2 service call /api/operation_mode/change_to_stop \
      autoware_adapi_v1_msgs/srv/ChangeOperationMode "{}" >/dev/null 2>&1 || true
    sleep 6
    _avail="$(timeout -k 3 10 ros2 topic echo --once /api/operation_mode/state 2>/dev/null \
        | grep -oE 'is_autonomous_mode_available: (true|false)' | head -1)"
    case "$_avail" in *true) break ;; esac
    echo "  (autonomous 미가용 — 모드 재토글 ${_try}/6)"
    sleep 5
done
printf 'autonomous 가용: '; echo "${_avail:-확인실패}"

# 3-c) 속도 상한 (VLIMIT_KMH)
if [ -n "$VLIMIT_KMH" ]; then
    _vms="$(awk -v k="$VLIMIT_KMH" 'BEGIN{printf "%.2f", k / 3.6}')"
    # 상한이 두 군데다 — external_velocity_limit_selector 의 max_vel 이 외부 제한을 먼저 깎고,
    # velocity_smoother 의 max_vel 이 다시 깎는다(둘 다 4.17 m/s — smoother 만 올렸더니 15 km/h 그대로, 실측).
    # CLI 가 노드를 아직 못 찾으면 "Node not found" 로 끝난다(실측) — 성공할 때까지 3 번.
    for _n in external_velocity_limit_selector velocity_smoother; do
        for _t in 1 2 3; do
            _r="$(timeout -k 3 15 ros2 param set /planning/scenario_planning/$_n max_vel "$_vms" 2>&1 | tail -1)"
            case "$_r" in *successful*) break ;; esac
            sleep 2
        done
        echo "$_n max_vel: $_r"
    done
    timeout -k 3 15 ros2 topic pub -t 3 --qos-durability transient_local --qos-reliability reliable \
      /planning/scenario_planning/max_velocity_default tier4_planning_msgs/msg/VelocityLimit \
      "{max_velocity: $_vms, sender: oss-sim}" >/dev/null 2>&1 || true
    echo "속도 상한: ${VLIMIT_KMH} km/h (${_vms} m/s)"
fi

# 4) engage. 차량이 차선 밖이면 trajectory_deviation ERROR → MRM Emergency 로
#    막힌다(실측). 그 경우 EGO 를 차선 중앙으로 다시 잡아야 한다.
timeout -k 3 20 ros2 service call /api/operation_mode/change_to_autonomous \
  autoware_adapi_v1_msgs/srv/ChangeOperationMode "{}" 2>&1 \
  | grep -oE "success=(True|False)" | head -1 | sed 's/^/engage: /'

# 5) 주행 추적 — 위치가 실제로 움직이는지, 도착(vel=0)까지.
#    목표 2 m 안에서 정지한 표본이 두 번 연속이면 도착으로 보고 끝낸다 — 고정 TRACK 회를 다 채우면
#    도착 뒤에도 수 분을 같은 위치만 찍었다(k3s 실측: 주행 30 초, 추적 5 분).
arrived=0
for i in $(seq 1 "$TRACK"); do
  sleep 5
  P=$(timeout -k 3 4 ros2 topic echo --once /localization/kinematic_state \
        --field pose.pose.position 2>/dev/null | tr -d ' \n' | sed 's/---//;s/z:.*//')
  V=$(timeout -k 3 3 ros2 topic echo --once /vehicle/status/velocity_status \
        --field longitudinal_velocity 2>/dev/null | tr -d ' \n' | sed 's/---//')
  echo "t=$((i*5))s $P vel=$V"
  if awk -v p="$P" -v v="$V" -v gx="$GX" -v gy="$GY" 'BEGIN{
       if (!match(p, /x:[-0-9.]+y:[-0-9.]+/) || v !~ /^-?[0-9.]+$/) exit 1
       split(substr(p, RSTART, RLENGTH), a, /[xy]:/)
       exit !(((a[2]-gx)^2 + (a[3]-gy)^2) < 4 && (v < 0.05 && v > -0.05))}'; then
    arrived=$((arrived+1))
    [ "$arrived" -ge 2 ] && { echo "도착: 목표 2 m 안 정지 확인 — 추적 종료"; break; }
  else
    arrived=0
  fi
done
INNER
