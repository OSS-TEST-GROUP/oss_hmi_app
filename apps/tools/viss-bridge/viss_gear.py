#!/usr/bin/env python3
"""VISS 서버에서 현재 기어 한 값만 읽어 찍는다 — 셸 스크립트에서 쓰려고 만들었다.

    ./.venv/bin/python viss_gear.py                    # 126(P) 또는 127(D)
    ./.venv/bin/python viss_gear.py --host <VISS 서버>:5443 --path Vehicle.Speed

브릿지가 보낸 값이 **서버까지 실제로 도달했는지** 확인하는 용도다. 브릿지가
기어 P 를 보고해도 서버에 반영되기 전에 다음 단계로 넘어가면, P→D 전이로 주행
시작을 판정하는 구독 앱이 엣지를 놓칠 수 있다.

서버 주소는 --host 또는 환경변수 VISS_ADDR 로 준다(기본은 우리 구성 172.16.10.223:5443).
proto 는 환경변수 VISS_PROTO, 이 폴더의 VISSv3_0.proto(README §3 준비 단계),
oss_carla 컨테이너의 사본 순서로 찾는다.
"""
from __future__ import annotations

import argparse
import os
import subprocess
import sys
import tempfile

PROTO_CANDIDATES = [p for p in (
    os.environ.get("VISS_PROTO", ""),
    # README §3 준비 단계에서 이 폴더에 복사해 둔 사본
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "VISSv3_0.proto"),
    # oss_carla 컨테이너 안에서 돌 때. 이미지에 구워 둔 사본이다 —
    # 파일명의 점은 이미 빼 둔 상태다(VISSv3_0.proto).
    "/opt/oss-carla/VISSv3_0.proto",
) if p]


def load_stub():
    """VISS proto 스텁을 임시 디렉터리에 만들어 import 한다.

    파일명의 점을 없애고 복사한다 — 'VISSv3.0.proto' 그대로 generate 하면
    모듈명이 'VISSv3.0_pb2' 가 되어 import 가 불가능하다.
    """
    proto = next((p for p in PROTO_CANDIDATES if os.path.isfile(p)), None)
    if proto is None:
        sys.exit("VISSv3.0.proto 를 찾지 못했다:\n  " + "\n  ".join(PROTO_CANDIDATES))
    out = tempfile.mkdtemp(prefix="viss_stub_")
    dst = os.path.join(out, "VISSv3_0.proto")
    with open(proto, "rb") as src, open(dst, "wb") as f:
        f.write(src.read())
    subprocess.run([sys.executable, "-m", "grpc_tools.protoc", f"-I{out}",
                    f"--python_out={out}", f"--grpc_python_out={out}", dst],
                   check=True, capture_output=True)
    sys.path.insert(0, out)
    import VISSv3_0_pb2 as pb           # noqa: E402
    import VISSv3_0_pb2_grpc as rpc     # noqa: E402
    return pb, rpc


def main() -> int:
    ap = argparse.ArgumentParser(description="VISS 신호 한 개를 읽는다")
    ap.add_argument("--host", default=os.environ.get("VISS_ADDR", "172.16.10.223:5443"),
                    help="VISS 서버 주소 (기본: 환경변수 VISS_ADDR 또는 우리 구성 172.16.10.223:5443)")
    ap.add_argument("--path", default="Vehicle.Powertrain.Transmission.SelectedGear")
    args = ap.parse_args()

    pb, rpc = load_stub()
    import grpc
    stub = rpc.VISSStub(grpc.insecure_channel(args.host))
    try:
        r = stub.GetRequest(pb.GetRequestMessage(Path=args.path), timeout=8)
    except grpc.RpcError as e:
        print(f"조회 실패: {e.code()}", file=sys.stderr)
        return 1
    if not r.HasField("SuccessResponse") or not r.SuccessResponse.HasField("DataPack"):
        print("값 없음", file=sys.stderr)
        return 1
    print(r.SuccessResponse.DataPack.Data[0].Dp[0].Value)
    return 0


if __name__ == "__main__":
    sys.exit(main())
