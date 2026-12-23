#!/usr/bin/env bash
# pubspec.lock 을 **빌더 툴체인 기준으로** 재생성/검증한다.
#
# 왜 이 스크립트가 필요한가: lock 이 어긋나는 원인은 거의 항상 "호스트 Flutter 로 pub get"
# 이다. 호스트 SDK 는 버전이 다르고, `dart pub get` 은 Flutter SDK 핀(analyzer/meta/
# test_api 등)을 아예 보지 않는다. 그래서 갱신은 반드시 빌더 이미지 안에서 해야 한다.
#
# 예전 안내는 compose 의 `<APP>_builder_x86` 서비스를 쓰라고 했지만, 빌더 서비스가 없는
# 앱(vehicle_data_app / vehicle_data_test)에는 통하지 않았다 — 정작 그 앱들이 어긋났다.
# 이 스크립트는 이미지를 직접 돌려 **모든 앱**에 같은 방법을 쓴다.
#
# 사용:
#   apps/docker/script/pub-get.sh                 # 전 앱 lock 재생성
#   apps/docker/script/pub-get.sh rviz2_panel     # 특정 앱만
#   apps/docker/script/pub-get.sh --check         # 재생성 없이 검증만 (CI 와 같은 판정)
set -euo pipefail

BUILDER="${HMI_BUILDER_IMAGE:-registry.obigo.com/oss/oss-hmi-builder:x86-flutter3.32.5}"
APPS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

CHECK=0
if [ "${1:-}" = "--check" ]; then CHECK=1; shift; fi

# 앱 목록: 인자로 주면 그것만, 없으면 pubspec.yaml 이 있는 디렉토리 전부.
# 자동 탐색이 핵심이다 — 손으로 관리하는 목록은 새 앱이 들어올 때 잊힌다.
if [ "$#" -gt 0 ]; then
    APPS=("$@")
else
    APPS=()
    for p in "$APPS_DIR"/*/pubspec.yaml; do
        [ -e "$p" ] || continue
        APPS+=("$(basename "$(dirname "$p")")")
    done
fi

if [ "$CHECK" = 1 ]; then
    PUB_ARGS="--enforce-lockfile"
    echo "▶ lock 검증 (${BUILDER})"
else
    PUB_ARGS=""
    echo "▶ lock 재생성 (${BUILDER})"
fi
echo "  대상: ${APPS[*]}"

# --user 로 호스트 uid 를 쓴다(생성 파일 소유권 유지). HOME/PUB_CACHE 는 쓰기 가능한
# 곳으로 옮기고, safe.directory 는 마운트된 /opt/flutter 를 git 이 거부하지 않게 한다.
docker run --rm \
    -v "$APPS_DIR":/workspace/apps \
    --user "$(id -u):$(id -g)" \
    -e HOME=/tmp -e PUB_CACHE=/tmp/.pub-cache \
    --entrypoint bash "$BUILDER" -c '
set -u
git config --global --add safe.directory /opt/flutter
pub_args="$1"; shift
fail=0
for app in "$@"; do
    dir="/workspace/apps/$app"
    if [ ! -f "$dir/pubspec.yaml" ]; then
        echo "  ✗ $app — pubspec.yaml 없음"; fail=1; continue
    fi
    cd "$dir"
    if flutter pub get $pub_args >/tmp/pubget.log 2>&1; then
        echo "  ✓ $app"
    else
        echo "  ✗ $app"
        sed "s/^/      /" /tmp/pubget.log | tail -12
        fail=1
    fi
done
exit $fail
' _ "$PUB_ARGS" "${APPS[@]}" || {
    echo
    if [ "$CHECK" = 1 ]; then
        echo "lock 이 빌더 툴체인과 어긋났습니다. 아래로 재생성한 뒤 pubspec.lock 을 커밋하세요:"
        echo "  apps/docker/script/pub-get.sh ${APPS[*]}"
    else
        echo "재생성 실패 — 위 로그를 확인하세요."
    fi
    exit 1
}

echo
if [ "$CHECK" = 1 ]; then
    echo "✅ 전부 빌더 툴체인과 일치합니다."
else
    echo "✅ 완료 — 변경된 pubspec.lock 을 커밋하세요 (git status 로 확인)."
fi
