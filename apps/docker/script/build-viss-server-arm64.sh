#!/bin/bash
# =============================================================================
# build-viss-server-arm64.sh — obigo_viss_server 를 aarch64(AGL/오린)용으로
#                              크로스 빌드한다.
#
# VISS 서버는 CARLA 등 시뮬레이터 데이터를 표준 VISS 규격으로 중계해 pickcare
# 데몬에 공급하는 계층이다. 데이터 경로:
#   CARLA → UDP JSON → VISS 서버(SimulatorAdapter) → gRPC :5443
#     → pickcare_daemon → gRPC :50051 → 픽케어 앱(런처 임베드)
#
# obigo_viss_server/build.sh 는 linux/android/macos 만 지원하고 aarch64 크로스
# 타깃이 없어 cmake 를 직접 호출한다. 실측으로 확인한 걸림돌 5개(2026-09-09):
#
#   1. find_package(Protobuf) 가 모듈 모드라 크로스에서 못 찾음
#      → Protobuf_INCLUDE_DIR / _LIBRARY / _LITE_LIBRARY 명시
#   2. Linux 경로는 pkg_check_modules(grpc++) 로 pkg-config 를 쓰는데,
#      grpc.pb 의 Requires.private 가 openssl/re2/zlib 를 참조한다. gRPC 가
#      이들을 module 로 내장 빌드해 .a 는 설치하지만 .pc 는 만들지 않는다
#      → prefix 에 .pc 스텁 3개를 생성한다(아래 write_pc)
#   3. pkg_check_modules 는 라이브러리 "이름"만 주고 GRPC_LIBRARY_DIRS 를
#      link_directories 로 걸지 않아 -labsl_* 를 못 찾는다
#      → CMAKE_EXE_LINKER_FLAGS 에 -L<prefix>/lib
#   4. Requires.private 는 --static 모드에서만 반영되므로 BoringSSL 심볼이
#      빠진다 → pkg-config --static --libs 결과를 CMAKE_CXX_STANDARD_LIBRARIES
#      (링크 라인 끝)에 --start-group 으로 붙인다
#   5. 컨테이너 apt 의 grpc_cpp_plugin 은 1.30.2 라 생성 코드가 ::grpc_impl
#      (신 gRPC 에서 삭제된 네임스페이스)을 참조해 컴파일이 깨진다
#      → host 에 설치한 1.78 플러그인을 쓴다
#   그리고 sqlite3 는 packages/sqlite3 amalgamation 을 aarch64 로 컴파일해
#   prefix 에 넣는다(크로스에서 find_package(SQLite3) 가 못 찾음).
#
# 산출물: <oasis>/build-viss-aarch64/vehicle_info_manager_app
#         (약 24MB, glibc>=2.34 / GLIBCXX>=3.4.30 — 오린 AGL 은 2.39/3.4.32)
#
# 실행 인자(main.cpp): --him --schema --grpc-provider-addr --replay
#                     --replay-mapper --serial-device --vdc-signals --raw-db --verbose
#
# 사용 (apps/ 에서):
#   ./docker/script/build-viss-server-arm64.sh
#
# Env:
#   OASIS_DIR   obigo-oasis 체크아웃 (default ~/projects/ai_sdk/obigo-oasis)
#   HOST_GRPC   host 용 gRPC 1.78 설치 prefix (protoc + grpc_cpp_plugin 제공)
#   IMAGE       aarch64 크로스 빌더 이미지
# =============================================================================
set -euo pipefail

OASIS_DIR="${OASIS_DIR:-$HOME/projects/ai_sdk/obigo-oasis}"
HOST_GRPC="${HOST_GRPC:-$HOME/obigo-sdk/output/linux-x86_64}"
IMAGE="${IMAGE:-oais-arm64-cross-glibc235:latest}"

[ -d "$OASIS_DIR" ] || { echo "ERR: OASIS_DIR 없음: $OASIS_DIR" >&2; exit 1; }
[ -x "$HOST_GRPC/bin/protoc" ] || { echo "ERR: host protoc 없음: $HOST_GRPC/bin/protoc" >&2; exit 1; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "ERR: 이미지 없음: $IMAGE" >&2; exit 1; }

docker run --rm -i -v "$OASIS_DIR:/workspace" -v "$HOST_GRPC:/hostgrpc:ro" \
  -w /workspace "$IMAGE" bash -s <<'EOF'
set -euo pipefail
git config --global --add safe.directory "*"
G=/workspace/packages/prebuilt/linux-aarch64-g235/grpc
B=/workspace/build-viss-aarch64
P="$G/lib/pkgconfig"
[ -d "$G" ] || { echo "ERR: aarch64 gRPC prefix 없음: $G" >&2
                 echo "     docker/script/build-tts-arm64.sh 가 만드는 것과 같은 prefix 다." >&2; exit 1; }

write_pc() {
  cat > "$P/$1.pc" <<PC
prefix=$G
exec_prefix=\${prefix}
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: $1
Description: bundled with gRPC (module build) - pkg-config stub
Version: $2
Libs: -L\${libdir} $3
Cflags: -I\${includedir}
PC
  echo "  pkg-config 스텁 생성: $1.pc"
}
[ -f "$P/openssl.pc" ] || write_pc openssl 1.1.1 "-lssl -lcrypto"
[ -f "$P/re2.pc" ]     || write_pc re2 11.0.0 "-lre2"
[ -f "$P/zlib.pc" ]    || write_pc zlib 1.3.1 "-lz"

if [ ! -f "$G/lib/libsqlite3.a" ]; then
  echo "  sqlite3 amalgamation aarch64 빌드"
  aarch64-linux-gnu-gcc -O2 -fPIC -c /workspace/packages/sqlite3/sqlite3.c -o /tmp/sqlite3.o \
      -DSQLITE_ENABLE_COLUMN_METADATA -DSQLITE_THREADSAFE=1
  aarch64-linux-gnu-ar rcs "$G/lib/libsqlite3.a" /tmp/sqlite3.o
  cp /workspace/packages/sqlite3/sqlite3.h "$G/include/"
  cp /workspace/packages/sqlite3/sqlite3ext.h "$G/include/" 2>/dev/null || true
fi

export PKG_CONFIG_LIBDIR="$P" PKG_CONFIG_PATH="$P"
STATIC_LIBS="$(pkg-config --static --libs grpc++)"

cmake -B "$B" -S /workspace/data/obigo_viss_server/core \
  -DCMAKE_TOOLCHAIN_FILE=/workspace/cmake/toolchains/aarch64-linux-gnu.cmake \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH="$G" \
  -DProtobuf_INCLUDE_DIR="$G/include" \
  -DProtobuf_LIBRARY="$G/lib/libprotobuf.a" \
  -DProtobuf_LITE_LIBRARY="$G/lib/libprotobuf-lite.a" \
  -DProtobuf_PROTOC_EXECUTABLE=/hostgrpc/bin/protoc \
  -DHOST_PROTOC_EXECUTABLE=/hostgrpc/bin/protoc \
  -DGRPC_CPP_PLUGIN_EXECUTABLE=/hostgrpc/bin/grpc_cpp_plugin \
  -DENABLE_INTEGRATION=ON \
  -DSQLite3_INCLUDE_DIR="$G/include" \
  -DSQLite3_LIBRARY="$G/lib/libsqlite3.a" \
  -DCMAKE_EXE_LINKER_FLAGS="-L$G/lib" \
  -DCMAKE_CXX_STANDARD_LIBRARIES="-Wl,--start-group $STATIC_LIBS -lsqlite3 -Wl,--end-group"

cmake --build "$B" -j"$(nproc)"
echo ""
echo "=== 완료 ==="
ls -lh "$B/vehicle_info_manager_app"
EOF
