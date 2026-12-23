#!/usr/bin/env python3
"""Standalone CLI helper for manual SWD.6 black-box HMI verification.

Self-contained replacement (stdlib + Pillow + Xlib/Xtst) providing:
  - hmi-rosbridge : Mock rosbridge RFC 6455 WS server (:9090) + HTTP control (:9091)
  - hmi-x11       : X11 click/scroll/screenshot/pixel-diff CLI helper (:99)
"""

from __future__ import annotations

import argparse
import base64
import ctypes
import hashlib
import json
import os
import re
import signal
import socket
import struct
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

try:
    from PIL import Image, ImageChops
except ImportError:  # pragma: no cover - runtime check in hmi-x11 shot/diff
    Image = None  # type: ignore[assignment]
    ImageChops = None  # type: ignore[assignment]


class MockRosbridgeWSServer:
    """Minimal RFC 6455 WebSocket server mimicking rosbridge_websocket for black-box HMI testing."""

    def __init__(self, host: str = "127.0.0.1", port: int = 9090) -> None:
        self.host = host
        self.port = port
        self.srv: socket.socket | None = None
        self.clients: list[socket.socket] = []
        self.lock = threading.Lock()
        self.stop_evt = threading.Event()
        self.sessions: list[dict] = []
        self.thread: threading.Thread | None = None

    def start(self) -> None:
        self.stop_evt.clear()
        self.srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind((self.host, self.port))
        self.srv.listen(8)
        self.srv.settimeout(0.5)
        self.thread = threading.Thread(target=self._accept_loop, daemon=True)
        self.thread.start()

    def stop(self) -> None:
        self.stop_evt.set()
        if self.srv is not None:
            try:
                self.srv.close()
            except OSError:
                pass
            self.srv = None
        with self.lock:
            for c in self.clients:
                try:
                    c.sendall(b"\x88\x00")
                    c.close()
                except OSError:
                    pass
            self.clients.clear()
        if self.thread is not None:
            self.thread.join(timeout=2.0)

    def _accept_loop(self) -> None:
        while not self.stop_evt.is_set() and self.srv is not None:
            try:
                conn, addr = self.srv.accept()
            except (socket.timeout, OSError):
                continue
            t = threading.Thread(target=self._handle_client, args=(conn, addr), daemon=True)
            t.start()

    @staticmethod
    def _send_ws_text(sock: socket.socket, text: str) -> None:
        data = text.encode("utf-8")
        hdr = bytearray([0x81])
        n = len(data)
        if n < 126:
            hdr.append(n)
        elif n < 65536:
            hdr.append(126)
            hdr.extend(struct.pack("!H", n))
        else:
            hdr.append(127)
            hdr.extend(struct.pack("!Q", n))
        sock.sendall(bytes(hdr) + data)

    @staticmethod
    def _recv_exact(sock: socket.socket, buf: bytearray, n: int) -> bytes:
        while len(buf) < n:
            chunk = sock.recv(max(4096, n - len(buf)))
            if not chunk:
                raise EOFError("client closed")
            buf.extend(chunk)
        out = bytes(buf[:n])
        del buf[:n]
        return out

    def _handle_client(self, conn: socket.socket, addr) -> None:
        sess = {"addr": str(addr), "connected_at": time.time(), "rx": []}
        self.sessions.append(sess)
        try:
            conn.settimeout(3.0)
            req = b""
            while b"\r\n\r\n" not in req:
                c = conn.recv(4096)
                if not c:
                    return
                req += c
            hdr_part, rest = req.split(b"\r\n\r\n", 1)
            key = ""
            for line in hdr_part.decode("latin-1").splitlines():
                if line.lower().startswith("sec-websocket-key:"):
                    key = line.split(":", 1)[1].strip()
            accept = base64.b64encode(
                hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode("ascii")).digest()
            ).decode("ascii")
            resp = (
                "HTTP/1.1 101 Switching Protocols\r\n"
                "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
            )
            conn.sendall(resp.encode("ascii"))
            with self.lock:
                self.clients.append(conn)
            buf = bytearray(rest)
            conn.settimeout(0.5)
            while not self.stop_evt.is_set():
                try:
                    b1, b2 = self._recv_exact(conn, buf, 2)
                except socket.timeout:
                    continue
                op = b1 & 0x0F
                masked = (b2 & 0x80) != 0
                length = b2 & 0x7F
                if length == 126:
                    length = struct.unpack("!H", self._recv_exact(conn, buf, 2))[0]
                elif length == 127:
                    length = struct.unpack("!Q", self._recv_exact(conn, buf, 8))[0]
                mask = self._recv_exact(conn, buf, 4) if masked else b"\x00\x00\x00\x00"
                data = self._recv_exact(conn, buf, length)
                if masked:
                    data = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
                if op == 0x8:
                    break
                if op == 0x9:
                    continue
                if op in (0x1, 0x2):
                    txt = data.decode("utf-8", errors="replace")
                    try:
                        obj = json.loads(txt)
                        if isinstance(obj, dict):
                            obj["_rx_ts"] = time.time()
                            if obj.get("op") == "publish":
                                top = obj.get("topic", "")
                                msg_in = obj.get("msg", {}) if isinstance(obj.get("msg"), dict) else {}
                                req_id = msg_in.get("id", 1)
                                if top == "/mmf/otamanager/otaactor_service/GetAppList":
                                    self._send_ws_text(conn, json.dumps({
                                        "op": "publish",
                                        "topic": "/mmf/otamanager/otaactor_service/GetAppListResponse",
                                        "msg": {
                                            "id": req_id,
                                            "ret_code": 1,
                                            "app_names": ["sample-app", "hmi-launcher"],
                                            "owner_client_names": ["ros2_ota_client", "agl_ota_client"],
                                        },
                                    }))
                                elif top == "/mmf/otamanager/otaactor_service/SetAppUpdate":
                                    self._send_ws_text(conn, json.dumps({
                                        "op": "publish",
                                        "topic": "/mmf/otamanager/otaactor_service/SetAppUpdateResponse",
                                        "msg": {"id": req_id, "ret_code": 1},
                                    }))
                        sess["rx"].append(obj)
                    except Exception:  # noqa: BLE001
                        sess["rx"].append({"raw": txt, "_rx_ts": time.time()})
        except Exception:  # noqa: BLE001
            pass
        finally:
            with self.lock:
                if conn in self.clients:
                    self.clients.remove(conn)
            try:
                conn.close()
            except OSError:
                pass

    def broadcast_topic(self, topic: str, msg: dict) -> int:
        payload = json.dumps({"op": "publish", "topic": topic, "msg": msg})
        sent = 0
        with self.lock:
            for c in list(self.clients):
                try:
                    self._send_ws_text(c, payload)
                    sent += 1
                except OSError:
                    pass
        return sent


class X11TestDriver:
    """Pure-Python ctypes libX11 + libXtst mouse/scroll automation driver."""

    def __init__(self, display_name: str = ":99") -> None:
        self.x11 = ctypes.CDLL("libX11.so.6")
        self.xtst = ctypes.CDLL("libXtst.so.6")
        self.x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
        self.x11.XOpenDisplay.restype = ctypes.c_void_p
        self.x11.XDefaultScreen.argtypes = [ctypes.c_void_p]
        self.x11.XDefaultScreen.restype = ctypes.c_int
        self.x11.XFlush.argtypes = [ctypes.c_void_p]
        self.x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
        self.xtst.XTestFakeMotionEvent.argtypes = [
            ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_ulong,
        ]
        self.xtst.XTestFakeButtonEvent.argtypes = [
            ctypes.c_void_p, ctypes.c_uint, ctypes.c_int, ctypes.c_ulong,
        ]
        self.dpy = self.x11.XOpenDisplay(display_name.encode("ascii"))
        if not self.dpy:
            raise RuntimeError(f"XOpenDisplay({display_name}) failed")
        self.screen = self.x11.XDefaultScreen(self.dpy)
        self.ox, self.oy = self._detect_window_origin(display_name)

    @staticmethod
    def _detect_window_origin(display_name: str) -> tuple[int, int]:
        env = os.environ.copy()
        env["DISPLAY"] = display_name
        p = subprocess.run(["xwininfo", "-root", "-tree"], env=env, capture_output=True, text=True)
        if p.returncode == 0:
            for line in p.stdout.splitlines():
                if "1280x720" in line:
                    m = re.search(r"1280x720\+(\d+)\+(\d+)", line)
                    if m:
                        return int(m.group(1)), int(m.group(2))
        return 0, 0

    def click(self, x: int, y: int, pause_sec: float = 0.1) -> None:
        ax, ay = self.ox + x, self.oy + y
        self.xtst.XTestFakeMotionEvent(self.dpy, self.screen, ax, ay, 0)
        self.x11.XFlush(self.dpy)
        time.sleep(0.05)
        self.xtst.XTestFakeButtonEvent(self.dpy, 1, 1, 0)
        self.x11.XFlush(self.dpy)
        time.sleep(0.06)
        self.xtst.XTestFakeButtonEvent(self.dpy, 1, 0, 0)
        self.x11.XFlush(self.dpy)
        if pause_sec > 0:
            time.sleep(pause_sec)

    def scroll(self, x: int, y: int, button: int = 5, ticks: int = 10) -> None:
        ax, ay = self.ox + x, self.oy + y
        self.xtst.XTestFakeMotionEvent(self.dpy, self.screen, ax, ay, 0)
        self.x11.XFlush(self.dpy)
        time.sleep(0.05)
        for _ in range(ticks):
            self.xtst.XTestFakeButtonEvent(self.dpy, button, 1, 0)
            self.x11.XFlush(self.dpy)
            time.sleep(0.03)
            self.xtst.XTestFakeButtonEvent(self.dpy, button, 0, 0)
            self.x11.XFlush(self.dpy)
            time.sleep(0.03)

    def close(self) -> None:
        if self.dpy:
            self.x11.XCloseDisplay(self.dpy)
            self.dpy = None


def _require_pil() -> None:
    if Image is None or ImageChops is None:
        raise RuntimeError("Pillow(PIL) 패키지가 필요합니다: pip install pillow 또는 python3-pil 설치 후 재실행하세요.")


def _image_diff_ratio(p1: Path, p2: Path, crop_box: tuple[int, int, int, int] = (0, 0, 1280, 720)) -> float:
    _require_pil()
    if not p1.exists() or not p2.exists():
        return 0.0
    i1 = Image.open(p1).convert("RGB").crop(crop_box)
    i2 = Image.open(p2).convert("RGB").crop(crop_box)
    diff = ImageChops.difference(i1, i2)
    px = diff.get_flattened_data() if hasattr(diff, "get_flattened_data") else diff.getdata()
    changed = sum(1 for r, g, b in px if (r + g + b) > 20)
    return round(changed / max(1, i1.width * i1.height), 5)


def _non_black_ratio(png_path: Path) -> float:
    _require_pil()
    if not png_path.exists():
        return 0.0
    img = Image.open(png_path).convert("RGB")
    px = img.get_flattened_data() if hasattr(img, "get_flattened_data") else img.getdata()
    total = img.width * img.height
    non_black = sum(1 for r, g, b in px if (r + g + b) > 15)
    return round(non_black / max(1, total), 4)


def _serve_until_signal(srv: ThreadingHTTPServer, on_ready_msg: str, on_close=None) -> int:
    stop_evt = threading.Event()

    def _on_sig(_signum, _frame) -> None:
        stop_evt.set()

    signal.signal(signal.SIGINT, _on_sig)
    signal.signal(signal.SIGTERM, _on_sig)

    th = threading.Thread(target=srv.serve_forever, daemon=True)
    th.start()
    print(on_ready_msg, flush=True)
    try:
        while not stop_evt.wait(0.25):
            pass
    finally:
        srv.shutdown()
        srv.server_close()
        if on_close is not None:
            on_close()
    return 0


def _extract_ws_topics(ws_srv: MockRosbridgeWSServer) -> tuple[list[str], list[str]]:
    subs: set[str] = set()
    pubs: set[str] = set()
    for sess in list(ws_srv.sessions):
        for obj in list(sess.get("rx", [])):
            if not isinstance(obj, dict):
                continue
            top = obj.get("topic")
            if not top:
                continue
            op = obj.get("op")
            if op == "subscribe":
                subs.add(str(top))
            elif op == "publish":
                pubs.add(str(top))
    return sorted(subs), sorted(pubs)


def _cmd_hmi_rosbridge(host: str, ws_port: int, ctrl_port: int, start_offline: bool) -> int:
    ws_srv = MockRosbridgeWSServer(host, ws_port)
    ws_lock = threading.Lock()
    if not start_offline:
        ws_srv.start()

    class ControlHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *args) -> None:  # noqa: A002
            return

        def _reply(self, code: int, payload: dict, status_text: str = "OK") -> None:
            raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(code, status_text)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _handle(self, method: str) -> None:
            parsed = urlparse(self.path)
            path = parsed.path

            if path == "/status":
                if method != "GET":
                    self._reply(405, {"error": "Method Not Allowed"}, "Method Not Allowed")
                    return
                sub_topics, pub_topics = _extract_ws_topics(ws_srv)
                with ws_srv.lock:
                    cli_cnt = len(ws_srv.clients)
                self._reply(200, {
                    "ws_listening": ws_srv.srv is not None,
                    "connected_clients": cli_cnt,
                    "session_count": len(ws_srv.sessions),
                    "sub_topics": sub_topics,
                    "pub_topics": pub_topics,
                })
                return

            if method not in ("GET", "POST"):
                self._reply(405, {"error": "Method Not Allowed"}, "Method Not Allowed")
                return

            if path == "/start":
                with ws_lock:
                    if ws_srv.srv is None:
                        ws_srv.start()
                self._reply(200, {"ws_listening": True})
                return

            if path == "/stop":
                with ws_lock:
                    ws_srv.stop()
                self._reply(200, {"ws_listening": False})
                return

            if path == "/disconnect":
                sec_vals = parse_qs(parsed.query).get("sec", ["4.5"])
                try:
                    sec = float(sec_vals[0])
                except ValueError:
                    self._reply(400, {"error": "Invalid sec query parameter"}, "Bad Request")
                    return
                if not (0.1 <= sec <= 30.0):
                    self._reply(400, {"error": "sec must be between 0.1 and 30.0"}, "Bad Request")
                    return
                with ws_lock:
                    ws_srv.stop()
                    time.sleep(sec)
                    ws_srv.start()
                self._reply(200, {"disconnected_sec": sec, "ws_listening": True})
                return

            if path == "/broadcast/nominal":
                c1 = ws_srv.broadcast_topic(
                    "/mmf/domain/state",
                    {"data": "file_dds=77;file_ros=77;running_dds=77;running_ros=77"},
                )
                c2 = ws_srv.broadcast_topic("/mmf/lifecyclemgr/LifecycleDiagReport", {
                    "is_started": True, "total_services_num": 4, "running_service_num": 4, "services": [],
                })
                c3 = ws_srv.broadcast_topic(
                    "/mmf/otamanager/diagnostic_service/NotifyOtaMgrHeartbeat",
                    {"timestamp": int(time.time())},
                )
                self._reply(200, {"broadcast": "nominal", "sent": [c1, c2, c3]})
                return

            if path == "/broadcast/lfc":
                c1 = ws_srv.broadcast_topic("/mmf/lifecyclemgr/NotifyContainerState", {
                    "container_list": ["swd6_workload_ros2"], "container_state_list": [2], "exit_code_list": [0],
                })
                c2 = ws_srv.broadcast_topic("/mmf/lifecyclemgr/LifecycleDiagReport", {
                    "is_started": True, "total_services_num": 1, "running_service_num": 1,
                    "service_list": [{
                        "name": "swd6_workload_ros2", "service_type": 0, "service_state": 2,
                        "is_enabled": True, "recovered_count": 0, "recovery_policy": 0,
                        "exit_code": 0, "container_name": "swd6_workload_ros2",
                    }],
                })
                self._reply(200, {"broadcast": "lfc", "sent": [c1, c2]})
                return

            if path == "/broadcast/fatal":
                c1 = ws_srv.broadcast_topic("/mmf/diagnosticmgr/DiagnosticNotification", {
                    "diag_code": 10, "diag_name": "lifecyclemanager", "status": 2,
                    "message": "All services are not alive.",
                    "source_message_name": "LifecycleDiagReport",
                    "raw_data": '{"is_started": true, "total_services_num": 2, "running_service_num": 0}',
                })
                self._reply(200, {"broadcast": "fatal", "sent": c1})
                return

            self._reply(404, {"error": f"Unknown endpoint: {path}"}, "Not Found")

        def do_GET(self) -> None:
            self._handle("GET")

        def do_POST(self) -> None:
            self._handle("POST")

    ThreadingHTTPServer.allow_reuse_address = True
    ctrl_srv = ThreadingHTTPServer((host, ctrl_port), ControlHandler)
    ctrl_srv.daemon_threads = True
    state_str = "offline (use /start)" if start_offline else f"ws://{host}:{ws_port}"
    msg = (
        f"[SWD6-MOCK] HMI rosbridge={state_str} | "
        f"control=http://{host}:{ctrl_port} (/status|/start|/stop|/disconnect|/broadcast/nominal|lfc|fatal)"
    )
    return _serve_until_signal(ctrl_srv, msg, on_close=ws_srv.stop)


def _cmd_hmi_x11(args: argparse.Namespace) -> int:
    if args.x11_cmd == "click":
        drv = X11TestDriver(args.display)
        try:
            drv.click(args.x, args.y, pause_sec=args.pause)
        finally:
            drv.close()
        print(f"clicked=({args.x}, {args.y})")
        return 0
    if args.x11_cmd == "scroll":
        drv = X11TestDriver(args.display)
        try:
            drv.scroll(args.x, args.y, button=args.button, ticks=args.ticks)
        finally:
            drv.close()
        print(f"scrolled=({args.x}, {args.y}, {args.ticks})")
        return 0
    if args.x11_cmd == "shot":
        args.out.parent.mkdir(parents=True, exist_ok=True)
        env = os.environ.copy()
        env["DISPLAY"] = args.display
        subprocess.run(["import", "-window", "root", str(args.out)], env=env, check=True)
        ratio = _non_black_ratio(args.out)
        print(f"shot={args.out} non_black_ratio={ratio}")
        return 0
    if args.x11_cmd == "diff":
        if not args.before.exists() or not args.after.exists():
            print(
                f"ERR: Missing screenshot file(s): before={args.before} (exists={args.before.exists()}), "
                f"after={args.after} (exists={args.after.exists()})",
                file=sys.stderr,
            )
            return 2
        ratio = _image_diff_ratio(args.before, args.after)
        print(f"diff_ratio={ratio}")
        return 0
    return 2


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="SWD.6 manual HMI black-box mock rosbridge & X11 helper")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_ws = sub.add_parser("hmi-rosbridge", help="Run Mock rosbridge WS (:9090) + HTTP control API (:9091)")
    p_ws.add_argument("--host", default="127.0.0.1")
    p_ws.add_argument("--port", type=int, default=9090)
    p_ws.add_argument("--control-port", type=int, default=9091)
    p_ws.add_argument("--start-offline", action="store_true", help="Start HTTP control API with WS :9090 stopped")

    p_x11 = sub.add_parser("hmi-x11", help="Run X11 UI click/scroll/screenshot/diff helper on DISPLAY :99")
    x11_sub = p_x11.add_subparsers(dest="x11_cmd", required=True)

    p_x_click = x11_sub.add_parser("click", help="Click X11 window-relative coordinates")
    p_x_click.add_argument("--x", type=int, required=True)
    p_x_click.add_argument("--y", type=int, required=True)
    p_x_click.add_argument("--display", default=":99")
    p_x_click.add_argument("--pause", type=float, default=0.2)

    p_x_scroll = x11_sub.add_parser("scroll", help="Scroll mouse wheel at X11 coordinates")
    p_x_scroll.add_argument("--x", type=int, required=True)
    p_x_scroll.add_argument("--y", type=int, required=True)
    p_x_scroll.add_argument("--button", type=int, default=5)
    p_x_scroll.add_argument("--ticks", type=int, default=18)
    p_x_scroll.add_argument("--display", default=":99")

    p_x_shot = x11_sub.add_parser("shot", help="Capture X11 root screenshot and compute non-black ratio")
    p_x_shot.add_argument("--out", type=Path, required=True)
    p_x_shot.add_argument("--display", default=":99")

    p_x_diff = x11_sub.add_parser("diff", help="Compute pixel diff ratio between two PNG screenshots")
    p_x_diff.add_argument("--before", type=Path, required=True)
    p_x_diff.add_argument("--after", type=Path, required=True)

    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    if args.cmd == "hmi-rosbridge":
        return _cmd_hmi_rosbridge(args.host, args.port, args.control_port, args.start_offline)
    if args.cmd == "hmi-x11":
        return _cmd_hmi_x11(args)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
