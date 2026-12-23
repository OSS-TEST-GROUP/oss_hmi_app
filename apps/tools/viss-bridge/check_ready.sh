#!/usr/bin/env bash
# 주행을 시작해도 되는 상태인지 한 번에 본다.
#
#   ./check_ready.sh                       # 우리 구성 기본값 (레퍼런스 보드 .223, 도메인 42, CTrack)
#   TOWN=Town04 ./check_ready.sh           # 다른 타운
#   HPC=goasp@172.16.10.49 DOMAIN=43 MAP_DIR='$HOME/carla-autoware-test/autoware_map' ./check_ready.sh   # 대안 구성(.49)
#   HPC=user@<차량 컴퓨트> DOMAIN=<도메인> ./check_ready.sh   # 다른 환경 — 값을 바꿔 쓴다
#
# 세 대에 걸쳐 있어서 "지금 뭘 더 띄워야 하나" 를 매번 손으로 확인하게 된다.
# 빠진 것이 있으면 **그 자리에서 실행할 명령**까지 찍는다.
#
# 환경변수 — 기본값은 우리 구성(2026-12)이다. 환경이 다르면 바꿔 쓴다.
#   HPC         Autoware·VISS 서버가 도는 차량 컴퓨트 (ssh 대상)   beyhpc@172.16.10.223
#   DOMAIN      ROS/DDS 도메인 — CARLA·Autoware·VISS 서버가 같아야 한다   42
#   TOWN        타운 설정 이름 (config/towns/<TOWN>.env)          CTrack
#   AW          이 PC 의 autoware_bridge 폴더 (oss_carla 기동 스크립트)
#                                     ~/projects/goasp/automotive_simulator/my_carla/autoware_bridge
#   HPC_AW_DIR  차량 컴퓨트의 autoware_bridge 폴더                ~/carla-autoware-test/autoware_bridge
#   MAP_DIR     차량 컴퓨트에서 Autoware 맵 폴더의 상위 경로      $HOME/autoware_map
#   CARLA_ROOT  이미지에 없는 맵을 쓸 때 호스트 CARLA 폴더
set -uo pipefail
cd "$(dirname "$0")"

HPC="${HPC:-beyhpc@172.16.10.223}"
DOMAIN="${DOMAIN:-${ROS_DOMAIN_ID:-42}}"
TOWN="${TOWN:-CTrack}"
HPC_AW_DIR="${HPC_AW_DIR:-~/carla-autoware-test/autoware_bridge}"
MAP_DIR="${MAP_DIR:-\$HOME/autoware_map}"
CARLA_ROOT="${CARLA_ROOT:-}"
AW="${AW:-$HOME/projects/goasp/automotive_simulator/my_carla/autoware_bridge}"
CLOCK_STATE="${CLOCK_STATE:-/var/tmp/carla_clock/last_clock}"
HPC_IP="${HPC#*@}"

ng=0
ok()   { printf '  ✅ %s\n' "$1"; }
bad()  { printf '  ❌ %s\n' "$1"; ng=$((ng+1)); [ $# -gt 1 ] && printf '       %s\n' "$2"; }
warn() { printf '  ⚠  %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; }

CARLA_CMD="cd $AW && ROS_DOMAIN_ID=$DOMAIN ${CARLA_ROOT:+CARLA_ROOT=$CARLA_ROOT }TOWN=$TOWN ./run/start_oss_carla.sh"
AW_CMD="ssh $HPC 'cd $HPC_AW_DIR && ROS_DOMAIN_ID=$DOMAIN MAP=$MAP_DIR/$TOWN TOWN=$TOWN CONTROL_HERE=1 CONTROL_IMG=ghcr.io/oss-test-group/autoware-partition:adsw-control ./run/start_split_board.sh'"

echo "── 이 PC ──  (도메인 $DOMAIN, 타운 $TOWN)"

# 구성이 둘이다. 합친 쪽(oss_carla)이면 컨테이너 하나로 끝난다.
if docker ps --format '{{.Names}}' | grep -qx 'oss_carla'; then
  sim_dom=$(docker exec oss_carla sh -c 'echo $ROS_DOMAIN_ID' 2>/dev/null)
  if [ "$sim_dom" = "$DOMAIN" ]; then
    ok "oss_carla (CARLA 서버 + 브릿지 통합, 도메인 $sim_dom)"
  else
    bad "oss_carla 가 도메인 ${sim_dom:-?} 로 떠 있다 (기대: $DOMAIN)" "$CARLA_CMD"
  fi
elif docker ps --format '{{.Names}}' | grep -qx 'carla_autoware_server' \
  && docker ps --format '{{.Names}}' | grep -qx 'carla_aw_sim'; then
  ok "CARLA 서버 + 브릿지 컨테이너 (분리 구성)"
else
  bad "CARLA 가 떠 있지 않다" "$CARLA_CMD"
fi

# viss_bridge 는 **떠 있는 것만으로 부족하다** — synthetic 모드면 합성 사이클이
# 주기적으로 기어 P 로 돌아가 구독 앱이 주행 중 ↔ 주행 후를 오간다(실측).
# 로그는 브릿지가 도는 곳에서 읽어야 한다. 통합 구성에서는 컨테이너 안이다 —
# 호스트의 /tmp/viss_bridge.log 는 예전에 직접 띄웠던 흔적이라 거짓 양성을 낸다.
if ss -ltn 2>/dev/null | grep -q ':50052'; then
  if docker ps --format '{{.Names}}' | grep -qx 'oss_carla'; then
    blog=$(docker exec oss_carla cat /tmp/viss_bridge.log 2>/dev/null | head -20)
  else
    blog=$(head -20 /tmp/viss_bridge.log 2>/dev/null)
  fi
  if printf '%s' "$blog" | grep -q 'source=carla'; then
    ok "viss_bridge (CARLA 모드, :50052)"
  else
    bad "viss_bridge 가 CARLA 모드가 아니다 — 가짜 신호가 나갈 수 있다" \
        "통합 구성이면 컨테이너를 다시 띄워라: $CARLA_CMD"
  fi
else
  bad "viss_bridge 가 없다 (:50052 닫힘)" "$CARLA_CMD"
fi

# view_ego 는 주행에 필수는 아니다 — 화면으로 볼 때만 필요하다.
if pgrep -f '[v]iew_ego.py' >/dev/null; then
  ok "view_ego (CARLA 화면)"
else
  warn "view_ego 가 없다 — 주행에는 지장 없고 화면만 안 보인다" \
       "./.venv/bin/python view_ego.py"
fi

echo "── $HPC_IP (Autoware · VISS 서버) ──"
# 이름·도메인·기동 시각을 한 번에 받아 온다. ssh 를 여러 번 하면 느리다.
info=$(timeout 25 ssh -o BatchMode=yes "$HPC" \
  'for c in $(docker ps --format "{{.Names}}" | grep -E "^(autoware-.*-carla|oss-mmf-core)"); do
     d=$(docker inspect -f "{{range .Config.Env}}{{println .}}{{end}}" $c | sed -n "s/^ROS_DOMAIN_ID=//p" | head -1)
     s=$(docker inspect -f "{{.State.StartedAt}}" $c)
     echo "$c $d $s"
   done' 2>/dev/null)

parts=$(printf '%s\n' "$info" | awk -v d="$DOMAIN" '$1 ~ /^autoware-.*-carla$/ && $2 == d' | wc -l)
other=$(printf '%s\n' "$info" | awk -v d="$DOMAIN" '$1 ~ /^autoware-.*-carla$/ && $2 != d {print $1"("$2")"}' | tr '\n' ' ')
case "$parts" in
  3) ok "Autoware 파티션 3/3 (decision · perception · control, 도메인 $DOMAIN)" ;;
  0) bad "Autoware 파티션이 없다${other:+ — 다른 도메인: $other}" "$AW_CMD" ;;
  *) bad "Autoware 파티션이 ${parts}/3 뿐이다 — 전부 다시 띄워야 한다" "$AW_CMD" ;;
esac

# VISS 서버(MMF core). vehicle_data_app 등 구독 앱이 신호를 읽어 가는 곳이다.
# 이게 없으면 주행은 되지만 앱에 아무 값도 안 뜬다. 시험용으로 따로 띄운
# oss-mmf-core-ctrack 같은 이름도 받는다.
mmf=$(printf '%s\n' "$info" | awk -v d="$DOMAIN" '$1 ~ /^oss-mmf-core/ && $2 == d {print $1; exit}')
if [ -n "$mmf" ]; then
  ok "VISS 서버 ($mmf, 도메인 $DOMAIN) — 앱 IP: $HPC_IP"
  # Autoware 가 떠 있는 도메인에 MMF core 가 **나중에** 붙으면 Autoware 쪽
  # CycloneDDS 가 segfault(139)로 죽는다(실측 2026-10-28, 10-02). 기동 시각으로 잡아낸다.
  mmf_t=$(printf '%s\n' "$info" | awk -v n="$mmf" '$1 == n {print $3}')
  aw_t=$(printf '%s\n' "$info" | awk '$1 == "autoware-decision-carla" {print $3}')
  if [ -n "$aw_t" ] && [[ "$mmf_t" > "$aw_t" ]]; then
    bad "VISS 서버가 Autoware 보다 나중에 켜졌다 — Autoware 가 죽었거나 곧 죽는다" "$AW_CMD"
  fi
else
  bad "도메인 $DOMAIN 의 VISS 서버가 없다 — 앱에 신호가 안 뜬다" \
      "ssh $HPC 'cd ~/oss && ROS_DOMAIN_ID=$DOMAIN docker compose --env-file .env.integration --env-file /opt/mmf/config/domain.env -f docker-compose-integration.yaml -f docker-compose-ros2-board.override.yaml -f docker-compose-carla.override.yaml up -d mmf-core mmf-ext-ros2'  (대안 구성 .49: docker start oss-mmf-core-ctrack · 가이드 §1 ①)"
fi

# sim time 상태 파일. 이게 없으면 다음 브릿지 기동에서 /clock 이 0 으로 되감기고,
# 측위가 "The vehicle is not stopped" 로 영영 거절된다.
if [ -f "$CLOCK_STATE" ]; then
  ok "sim time 상태 파일 ($(cut -d. -f1 "$CLOCK_STATE")초)"
else
  warn "sim time 상태 파일이 없다 — 브릿지를 다시 띄우면 /clock 이 되감긴다" \
       "그때는 Autoware 파티션도 같이 재기동해야 한다 (drive_demo.sh 가 먼저 막아 준다)"
fi

echo ""
if [ "$ng" -eq 0 ]; then
  echo "✅ 주행 가능 — 이 PC 에서:"
  echo "     cd $AW"
  echo "     CONTROL_HOST=$HPC ROS_DOMAIN_ID=$DOMAIN TOWN=$TOWN LEG=<구간> ./run/drive_demo.sh"
  echo "   vehicle_data_app 수신 화면 IP: $HPC_IP"
  exit 0
fi
echo "❌ ${ng}개를 먼저 해결해라."
exit 1
