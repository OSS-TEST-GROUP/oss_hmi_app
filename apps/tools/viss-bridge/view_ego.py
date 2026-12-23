#!/usr/bin/env python3
"""브릿지가 띄운 ego 를 따라가는 CARLA 뷰어

`viss_bridge.py --carla-spawn-ego` 가 스폰한 차량(role_name=hero)에 카메라를 붙여
화면으로 보여준다. **차량을 새로 만들지 않는다** — 브릿지가 신호를 읽어 가는 바로 그 차를
그대로 본다.

`my_carla/scripts/view_carla.py` 와 다른 점: 그쪽은 자기 ego 를 스폰하고
BehaviorAgent 로 굴리므로, 브릿지와 같이 쓰면 차가 두 대가 되어 따로 논다.

────────────────────────────────────────────────────────────────────────
사용
────────────────────────────────────────────────────────────────────────
    # 터미널 1 — 브릿지 (신호 공급)
    ./.venv/bin/python viss_bridge.py --source carla --carla-spawn-ego \
        --listen 0.0.0.0:50052 --rate 20 -v

    # 터미널 2 — 뷰어 (화면만). 위처럼 직접 띄운 ego 는 role_name=hero 다.
    ./.venv/bin/python view_ego.py --role hero

oss_carla 컨테이너로 띄운 경우(브릿지가 ego_vehicle 로 스폰)는 인자 없이 된다:
    ./.venv/bin/python view_ego.py

CARLA 를 다시 띄우면 뷰어는 스스로 끝난다 — CARLA 기동이 끝난 뒤 다시 켠다.

ego 가 아직 없으면 나타날 때까지 기다린다. 브릿지만 재시작해 ego 가 바뀌면
알아서 다시 붙는다.

키: 1/2/3 시점 전환(후방/보닛/위)   TAB 다음 차량   ESC 종료
"""

from __future__ import annotations

import argparse
import math
import os
import sys
import time

try:
    import carla
except ImportError:
    sys.exit("carla 모듈이 없다. 브릿지와 같은 venv 로 실행해라:\n"
             "  ./.venv/bin/python view_ego.py")
try:
    import numpy as np
    import pygame
except ImportError:
    sys.exit("pygame/numpy 가 없다:  ./.venv/bin/pip install pygame numpy")


# (x, y, z, pitch) — 차량 기준 상대 위치
VIEWS = {
    "chase": (-6.0, 0.0, 3.0, -12.0),   # 후방 추적
    "hood":  (0.8, 0.0, 1.3, 0.0),      # 보닛
    "top":   (0.0, 0.0, 18.0, -90.0),   # 위에서
}
VIEW_ORDER = ["chase", "hood", "top"]


def find_hero(world, role: str):
    for a in world.get_actors().filter("vehicle.*"):
        if a.attributes.get("role_name") == role:
            return a
    return None


class Camera:
    """ego 에 붙는 RGB 카메라. 붙인 센서만 정리한다(차량은 건드리지 않는다)."""

    def __init__(self, world, vehicle, width, height, view):
        bp = world.get_blueprint_library().find("sensor.camera.rgb")
        bp.set_attribute("image_size_x", str(width))
        bp.set_attribute("image_size_y", str(height))
        bp.set_attribute("fov", "90")
        x, y, z, pitch = VIEWS[view]
        tf = carla.Transform(carla.Location(x=x, y=y, z=z),
                             carla.Rotation(pitch=pitch))
        self.sensor = world.spawn_actor(bp, tf, attach_to=vehicle)
        self.surface = None
        self.sensor.listen(self._on_image)

    def _on_image(self, image):
        arr = np.frombuffer(image.raw_data, dtype=np.uint8)
        arr = arr.reshape((image.height, image.width, 4))[:, :, :3][:, :, ::-1]
        self.surface = pygame.surfarray.make_surface(arr.swapaxes(0, 1))

    def stop(self):
        """스트림만 끊는다(클라이언트 쪽). 서버의 액터는 건드리지 않는다."""
        try:
            self.sensor.stop()
        except Exception:
            pass

    def destroy(self):
        self.stop()
        try:
            self.sensor.destroy()
        except Exception:
            pass


def _pick_fonts():
    """HUD 폰트. 한글이 들어가므로 CJK 폰트를 우선 찾는다 —
    monospace 만 쓰면 한글이 두부(□)로 깨진다."""
    for name in ("notosanscjkkr", "notosansmonocjkkr", "nanumgothic",
                 "notosanskr", "malgungothic"):
        path = pygame.font.match_font(name)
        if path:
            return pygame.font.Font(path, 15), pygame.font.Font(path, 28)
    print("[viewer] 경고: 한글 폰트를 못 찾았다 — HUD 한글이 깨질 수 있다")
    return (pygame.font.SysFont("monospace", 14),
            pygame.font.SysFont("monospace", 28, bold=True))


def draw_hud(screen, font, big, ego, view_name, width, role):
    v = ego.get_velocity()
    kmh = 3.6 * math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
    c = ego.get_control()
    tf = ego.get_transform()
    try:
        limit = ego.get_speed_limit()
    except Exception:
        limit = None

    # 반투명 배경
    panel = pygame.Surface((250, 150), pygame.SRCALPHA)
    panel.fill((0, 0, 0, 150))
    screen.blit(panel, (10, 10))

    screen.blit(big.render(f"{kmh:5.1f} km/h", True, (255, 255, 255)), (20, 18))
    lines = [
        f"throttle {c.throttle:.2f}   brake {c.brake:.2f}",
        f"steer    {c.steer:+.2f}   gear  {c.gear}",
        f"제한속도 {limit if limit else '-'} km/h",
        f"위치     ({tf.location.x:7.1f}, {tf.location.y:7.1f})",
        f"시점     {view_name}   (1/2/3 전환)",
    ]
    for i, t in enumerate(lines):
        screen.blit(font.render(t, True, (210, 210, 210)), (20, 62 + i * 18))

    # 어느 차를 따라가는지 표시
    tag = font.render(f"따라가는 차량: role_name={role}", True, (140, 200, 255))
    screen.blit(tag, (10, screen.get_height() - 24))


def main() -> int:
    ap = argparse.ArgumentParser(description="브릿지 ego 를 따라가는 CARLA 뷰어")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=2000)
    # oss_carla 의 브릿지는 ego 를 role_name=ego_vehicle 로 띄운다.
    # viss_bridge --carla-spawn-ego 로 직접 띄운 경우는 --role hero.
    ap.add_argument("--role", default="ego_vehicle", help="따라갈 차량의 role_name")
    ap.add_argument("--width", type=int, default=1280)
    ap.add_argument("--height", type=int, default=720)
    ap.add_argument("--view", choices=VIEW_ORDER, default="chase")
    args = ap.parse_args()

    client = carla.Client(args.host, args.port)
    client.set_timeout(15.0)
    world = client.get_world()
    print(f"[viewer] 맵={world.get_map().name}")

    # 브릿지가 월드를 동기 모드로 돌리면(기본값), 틱을 기다리지 않은 클라이언트는
    # **스냅샷이 비어 있어 액터가 하나도 안 보인다**. 실측:
    #     wait_for_tick 없이 → vehicle 0대 / 직후 호출하면 → 1대(hero, 29km/h)
    # 뷰어는 tick() 을 부르면 안 된다(동기 모드의 틱 주인은 브릿지 하나뿐이다).
    # 대신 매 프레임 wait_for_tick() 으로 브릿지가 돌린 스텝에 얹혀 간다.
    sync = False
    try:
        sync = world.get_settings().synchronous_mode
    except Exception:
        pass
    if sync:
        print("[viewer] 월드가 동기 모드 — wait_for_tick() 으로 브릿지 스텝에 동기화한다")
        world.wait_for_tick()

    # CARLA 서버가 다시 뜨면 월드 id 가 바뀐다. 옛 월드 객체로 계속 붙어 있으면
    # 지난 서버의 센서 스트림을 새 서버에 요청하게 되는데, 그때 서버 로그에
    # "Invalid session: no stream available" 이 쏟아지다 CARLA 가 SIGSEGV 로 죽은
    # 적이 있다(2026-10-28, 뷰어를 켜 둔 채 oss_carla 재기동). 서버가 바뀐 것이
    # 보이면 재접속하지 않고 끝낸다 — 뷰어는 CARLA 를 다시 띄운 뒤에 새로 켠다.
    world_id = world.id

    pygame.init()
    screen = pygame.display.set_mode((args.width, args.height))
    pygame.display.set_caption(f"CARLA 뷰어 — {args.role}")
    font, big = _pick_fonts()
    clock = pygame.time.Clock()

    ego = None
    cam = None
    view = args.view
    waiting_logged = False

    try:
        while True:
            if sync:
                # 브릿지가 죽어 아무도 tick 을 안 돌리면 여기서 멈춘다 — 타임아웃을
                # 두고 빠져나와 화면과 키 입력이 얼지 않게 한다.
                try:
                    world.wait_for_tick(seconds=2.0)
                except RuntimeError:
                    # 틱이 안 온다 — 브릿지가 멈췄거나 CARLA 가 재시작 중이다. 재시작이면
                    # 카메라 스트림이 새 서버에 옛 스트림을 요청해 서버 로그에
                    # "Invalid session" 이 쌓인다(실측 1,095회, 그 끝에 SIGSEGV 도 있었다).
                    # 스트림부터 끊고, 아래 ego 재탐색에서 서버가 바뀌었는지 본다.
                    # destroy 는 하지 않는다 — 아래 설명.
                    if cam:
                        cam.stop()
                    ego = None
            for e in pygame.event.get():
                if e.type == pygame.QUIT:
                    return 0
                if e.type == pygame.KEYDOWN:
                    if e.key == pygame.K_ESCAPE:
                        return 0
                    if e.key in (pygame.K_1, pygame.K_2, pygame.K_3):
                        view = VIEW_ORDER[e.key - pygame.K_1]
                        if cam:
                            cam.destroy()
                            cam = Camera(world, ego, args.width, args.height, view)

            # ego 확보 — 없거나 사라졌으면 다시 찾는다(브릿지 재시작 대응)
            if ego is None or not ego.is_alive:
                # 서버가 바뀌었는지 **먼저** 본다. 바뀌었으면 카메라를 destroy 하면 안
                # 된다 — 액터 번호는 서버마다 새로 매겨지므로, 옛 카메라 번호가 새
                # 서버에서는 브릿지의 센서일 수 있다. 실제로 그렇게 브릿지 IMU 가
                # 지워져 CARLA 가 SIGSEGV 로 죽었다(2026-10-28).
                try:
                    restarted = client.get_world().id != world_id
                except RuntimeError:
                    restarted = True
                if cam:
                    cam.stop() if restarted else cam.destroy()
                    cam = None
                if restarted:
                    print("[viewer] CARLA 서버가 다시 떴다 — 뷰어를 종료한다. "
                          "CARLA 기동이 끝난 뒤 다시 실행해라.", flush=True)
                    # return 으로는 안 끝난다 — carla 클라이언트의 스트림 스레드가
                    # 살아남아 옛 센서 스트림을 새 서버에 계속 요청했다(실측: 서버
                    # 로그에 "Invalid session" 503회). 프로세스째 바로 끊는다.
                    pygame.quit()
                    os._exit(1)
                ego = find_hero(world, args.role)
                if ego is None:
                    if not waiting_logged:
                        print(f"[viewer] role_name='{args.role}' 차량을 기다리는 중… "
                              "(브릿지를 --carla-spawn-ego 로 띄워라)")
                        waiting_logged = True
                    screen.fill((18, 18, 22))
                    msg = big.render("브릿지 ego 를 기다리는 중…", True, (200, 200, 200))
                    screen.blit(msg, (args.width // 2 - msg.get_width() // 2,
                                      args.height // 2 - 20))
                    pygame.display.flip()
                    clock.tick(10)
                    time.sleep(0.5)
                    continue
                print(f"[viewer] ego 연결: id={ego.id} {ego.type_id}")
                waiting_logged = False
                cam = Camera(world, ego, args.width, args.height, view)

            if cam and cam.surface is not None:
                screen.blit(cam.surface, (0, 0))
            else:
                screen.fill((18, 18, 22))

            try:
                draw_hud(screen, font, big, ego, view, args.width, args.role)
            except RuntimeError:
                ego = None      # 차량이 방금 사라짐 → 다음 루프에서 재탐색
            pygame.display.flip()
            clock.tick(30)
    finally:
        if cam:
            cam.destroy()
        pygame.quit()
        print("[viewer] 종료 (차량은 그대로 둔다)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
