# Orin 보드 이미지 플래싱 및 초기 셋업

> **대상 보드**: NVIDIA Jetson AGX Orin — AGL `agl-ivi-demo-flutter` 이미지 (agl-compositor)
> **범위**: 보드에 이미지를 플래싱하고, 첫 부팅에서 컨테이너 스택(런처 + `oss-mmf-ext-agl`)이
> 전체 화면으로 뜨게 만드는 것까지. 그 뒤의 MMF·Autoware 연동 검증은
> `oss_multisw_framework/docs/guide/integration-test-procedure-guide.md` 가 이어받는다.
> **정본**: 플래싱·보드 브링업 절차는 **이 문서가 정본**이다 (플래싱은 HMI 업무).
> MMF 통합 테스트 절차서 Step 2.0 은 이 문서를 참조한다.
> **최근 실측**: 2026-09-10, 보드 81 (`172.16.10.81`).

---

## 0. 한눈에 — 현행 흐름

```
① 플래싱                  개발 PC → doflash.sh (tegraflash 번들)
② 첫 부팅 (오프라인)       oss-container-preload  : 베이크 tar.zst → docker load → :latest 태깅
                          oss-integration        : compose up → ext-agl + hmi_launcher 기동
③ 프로비저닝 (온라인 1회)   resize2fs → 레지스트리 토큰 배치 → oss-provision --rosbridge <IP>
                          (k3s agent 로 붙일 때: k3s 토큰 배치 → … --k3s-agent <server-IP>, 3-1절)
④ 운영                    oss-provision (갱신) / --factory-reset (원복)
```

**보드에 수동으로 배포할 스크립트·유닛이 없다.** 2026-08-10 이후 이미지는 compose·서비스
목록·유닛·프로비저닝 CLI·NVIDIA GL 스테이징·컨테이너 3종을 **모두 이미지에 굽는다**
(`oss-integration-compose` 패키지). 아래 2절 표가 그 목록이다.

> 이미지를 굽기 전의 구 방식(호스트에 `run-on-board-no-ai.sh` + `oss-hmi-launcher.service` 를
> `scp` 하는 절차, 2026-06)은 **현행이 아니다** — [부록 B](#부록-b-구-방식--systemd-직접기동-2026-06--현행-아님) 에 보존해 둔다.

---

## 1. 이미지 플래싱

이미지는 AGL 빌드 에이전트(`agl_image_agent`)가 생성한 tegraflash 번들이다
(meta-oss `feature/jetson-aiml-trout-20.0.3`). 플래싱 절차는 **이 절이 정본**이다
(예전에 가리키던 `docs/guides/jetson-agx-orin-flash-ubuntu.md` 는 저장소에 없다 — 2026-12-18 확인).

```bash
# 개발 PC(Ubuntu/Debian) 에서
sudo apt install -y python3 lbzip2 libxml2-utils
sudo systemctl stop ModemManager            # USB 점유 해제 (Return value 8 예방)

mkdir -p ~/jetson-flash && cd ~/jetson-flash
tar xzf agl-ivi-demo-flutter-p3737-0000-p3701-0005.rootfs-<빌드ID>.tegraflash.tar.gz

# 보드를 Force Recovery 로 진입시킨 뒤(FC REC 버튼 누른 채 전원/리셋) USB-C 연결
lsusb | grep -i nvidia                      # 0955:7023 등 APX 장치가 보여야 한다
sudo ./doflash.sh 2>&1 | tee flash-$(date +%Y%m%d-%H%M%S).log
```

> ⚠️ **플래싱은 rootfs 를 초기화한다.** 이미지에 굽히지 않는 것 —
> 레지스트리 토큰(`/etc/oss/registry-token`), rosbridge URL, k3s join 토큰, 도메인 변경분 —
> 은 **매 플래시 후 다시 넣어야** 한다 (3절).

---

## 2. 이미지에 이미 들어 있는 것

| 항목 | 보드 경로 |
|---|---|
| 통합 compose + 보드 오버라이드 | `/etc/oss/compose/docker-compose-integration.yaml`, `…-agl-board.override.yaml` |
| 보드 런타임 env (`HMI_RUNTIME_UID=1001`, `DOCKER_GID=999`, `ROS_DOMAIN_ID=42`) | `/etc/oss/compose/board.env` |
| AGL 서비스 목록 | `/opt/adsw/config/agl-service-list.yaml` |
| DDS/ROS 도메인 파일 | `/opt/mmf/config/domain.env` |
| 부팅 기동 유닛 / 프로비저닝 CLI | `oss-integration.service` / `oss-provision` |
| **컨테이너용 NVIDIA(Tegra) GL 스테이징** — 부팅 시 자동 (`ExecStartPre`) | `oss-nv-gl-stage` → `/opt/nv-gl` |
| **베이크된 컨테이너 3종**(`:provision`) — ext-agl · hmi_launcher · rviz2. 첫 부팅에 `docker load` 후 **`:latest` 로 태깅** → **오프라인 기동** | `/opt/oss/images/{oss-mmf-ext-agl,oss-hmi-launcher,rviz2-agl}.tar.zst`, `oss-container-preload` |
| 서비스 목록 2벌 (활성=minimal: 런처만 / full: 모니터 3종 포함) | `/usr/share/oss/agl-service-list.{minimal,full}.yaml` |
| **k3s** `v1.28.7+k3s1` + server/agent 유닛 (**둘 다 비활성** — 역할은 프로비저닝에서) | `/usr/local/bin/k3s`, `k3s.service`, `k3s-agent.service` |
| Docker 25.0.3 + **Compose v2.26.0** | — |
| 화면 방향 **가로(landscape) 기본** | — |
| **AGL 홈스크린은 비활성 출하** (`flutter-ics-homescreen` = `SYSTEMD_AUTO_ENABLE = "disable"`) — 배경(BACKGROUND) 역할은 **런처가** 맡는다 | 런처가 `--window-type BG` 로 기동 |

> [!IMPORTANT]
> **BACKGROUND 슬롯의 주인은 런처다** (보드 81 실측 2026-09-10:
> `flutter-ics-homescreen = disabled/inactive`, 런처 인자 `[hmi_launcher --window-type BG]`).
> agl-compositor 는 출력에 BACKGROUND surface 가 없으면 black curtain 을 걷지 않으므로
> **둘 중 하나는 반드시 BG** 를 잡아야 하고, 가로 출력에서는 홈스크린을 쓸 수 없다 —
> 홈스크린은 세로 1080x1920 전용이라 activation area 를 1080x1712 로 고정해 런처가
> **좌측 1080px 만** 그리거나 기동 15초 뒤 사라진다.
> 두 클라이언트가 동시에 BG 를 노리면 `agl_shell extension already in use` 로 **둘 다 크래시 루프**가 된다.
> 트레이드오프: 런처가 BG 롤이면 rviz2 실행 중 입력 포커스가 cage 에 잔류해 패널로 rviz2 를
> 정지할 수 없다 (8-1 절 마지막 행).
> ※ 2026-08-10 판 문서의 "홈스크린을 유지한다"는 서술은 **폐기**됐다. meta-oss 의
> `flutter-ics-homescreen` bbappend 가 비활성으로 굽는 것이 현재 설계다.

### 2-1. 컨테이너 태그 정책 — `:provision`(베이크) → `:latest`(운영)

| 시점 | 동작 |
|---|---|
| **Yocto 빌드** | 레지스트리의 **`:provision`** 3종을 `/opt/oss/images/*.tar.zst` 로 굽는다 (약 774MB) |
| **첫 부팅** (`oss-container-preload.service`) | `docker load` → **`docker tag …:provision …:latest`** — 운영 태그를 오프라인에서 만든다 |
| **프로비저닝** (`oss-provision`) | 레지스트리에서 **`:latest`** 를 pull 해 최신본으로 갱신 |

`:provision` 태그는 보드에 남겨 둔다 — "이미지에 구워진 기준선"이라 롤백·추적에 쓴다
(`docker images` 에 같은 IMAGE ID 로 두 줄 보이지만 디스크는 1회분).
compose·서비스 목록은 모두 **`:latest`** 를 참조하므로, 오프라인 첫 부팅과 온라인 갱신이
**같은 태그 하나로** 동작한다 (목록을 다시 쓰거나 태그를 바꿀 필요 없음).

> `:provision` 은 **아무 앱도 설치되지 않은 기준선**이어야 한다 — 런처 `:provision` 은
> 앱 타일이 비어 있는 상태로 굽는다. 레지스트리에 `:provision` 을 올리는 쪽(HMI/MMF 빌드)이
> 이 계약을 지켜야 Yocto 이미지가 깨끗한 초기 상태로 출하된다.

---

## 3. 첫 부팅 후 프로비저닝

> [!NOTE]
> 프로비저닝 **전에도 런처는 뜬다** — 베이크된 `:provision` 이미지가 첫 부팅에
> `:latest` 로 태깅되기 때문이다(2-1). 화면이 **완전히 검다면** BG 를 잡은 클라이언트가
> 없는 것이므로 8-1 절을 본다.

```bash
ssh root@<보드IP>

# 1) rootfs 확장 (플래싱 직후 1회 — 컨테이너 이미지가 수 GB 이므로 반드시 수행)
df -h /                                     # 17G 등으로 작게 나오면 필요
resize2fs /dev/mmcblk0p1
df -h /                                     # ~55G 확인

# 2) (선택, 권장) 레지스트리 로봇 토큰 배치 — 이후 프로비저닝이 **무인**이 된다
#    자격증명은 이미지에 굽지 않으므로 보드에서 1회 배치한다. 파일 권한을 반드시 죈다.
install -d -m 0700 /etc/oss
read -rs REGISTRY_TOKEN                   # 입력이 화면에 표시되지 않음; 셸 히스토리에 남지 않음
printf '%s' "$REGISTRY_TOKEN" > /etc/oss/registry-token
unset REGISTRY_TOKEN
chmod 600 /etc/oss/registry-token
#   ※ 계정은 Harbor 로봇 계정(pull 전용)을 사용한다.
#     다른 계정이면 REGISTRY_USER 로 덮는다: REGISTRY_USER='robot$xxx' oss-provision …
#     토큰을 두지 않으면 oss-provision 이 대화형 docker login 으로 넘어간다.
#     (oss 프로젝트가 public 인 동안은 익명 pull 도 동작한다)

# 3) ⭐ 프로비저닝 — 런처 config(rosbridge IP) + 로그인 + pull + 스택 기동을 한 번에
oss-provision --rosbridge <2세부HW-IP>
#   IP 만 주면 ws://IP:9090 으로 확장된다. host:port 나 완전한 ws:// URL 도 받는다.
#   런처 config·설정 디렉토리·소유권(uid 1001)은 **이미지가 이미 갖추고 있어** 수동
#   mkdir/chown 이 필요 없다.
```

> [!CAUTION]
> **토큰 취급** — `/etc/oss/registry-token` 은 이미지에 포함되지 않는다(보드마다 배치).
> 토큰 문자열을 명령 인수나 리다이렉트 대상(`printf '%s' '<토큰>' > 파일`)으로 직접 입력하면 셸 히스토리에 그대로 남는다.
> 위처럼 `read -rs` 로 받으면 입력 에코와 히스토리 저장이 모두 억제된다.
> 개발 PC 에서 옮길 때는 `scp token.txt root@<보드>:/etc/oss/registry-token && ssh root@<보드> chmod 600 /etc/oss/registry-token` 도 안전하다.
> 토큰이 유출되면 레지스트리 콘솔에서 로봇 계정을 재발급하고 보드의 파일을 교체한다.
> 임시로 1회만 쓰려면 파일 대신 환경변수도 된다: `REGISTRY_TOKEN=… oss-provision --rosbridge …`

> [!TIP]
> 환경 의존 값이 rosbridge URL **하나로 모여 있다.** 네트워크가 바뀌거나 새 보드를 셋업할
> 때 이미지를 다시 만들 필요 없이 `oss-provision --rosbridge <IP>` 만 다시 실행하면 된다.
> 현재 값 확인은 `oss-provision --status`.

`oss-provision` 이 수행하는 일:
1. `--rosbridge` 를 주면 런처 config 의 rosbridge URL 갱신 (+ `/cfg` 사본·소유권 정리)
2. `docker login registry.obigo.com` — 로봇 토큰(`/etc/oss/registry-token` 또는
   `REGISTRY_TOKEN`)이 있으면 **무인**, 없으면 대화형 (oss 프로젝트가 public 이면 익명 pull)
3. `mmf-ext-agl` · **런처**(서비스 목록의 태그를 읽어 자동 선택) · 모니터 앱 · `rviz2-agl` pull
4. 서비스 목록을 **full** 로 전환 (베이크 이미지는 minimal=런처만으로 출하 — 이전 목록은 `.bak`)
5. `oss-integration.service` 재시작 → 스택 기동

완료되면 화면에 **hmi_launcher 가 표출**된다. 이후 재부팅은 로컬 이미지 캐시와
`restart: unless-stopped` 로 **오프라인에서도 자동 복원**된다([부록 A](#부록-a-부팅-자동시작-메커니즘)).

### 3-1. k3s 노드 역할 (OTA 클러스터에 합류할 때만)

이미지는 역할 중립으로 출하된다 — server/agent 유닛이 둘 다 비활성이고, join 토큰과
server 주소는 **이미지에 넣지 않는다**(유출 시 회수 불가). 클러스터 구성 전체는
`oss_multisw_framework/docs/guide/integration-test-procedure-guide.md` **Step 2.0.2** 를 따른다.

HMI 보드를 **agent** 로 붙일 때는 `oss-provision --k3s-agent` 한 줄이면 된다
(v0.3.0 이미지부터. `oss-provision --help` 에 이 옵션이 없으면 이전 이미지 → 위 Step 2.0.2 의 수동 절차).

```bash
# 1) 조인 토큰 배치 — server 의 node-token 을 보드 /etc/oss/k3s-token(0600) 으로.
#    개발 PC 에서 파이프로 옮기면 화면·셸 히스토리에 남지 않는다.
ssh <server-user>@<server-IP> 'sudo cat /var/lib/rancher/k3s/server/node-token' \
  | ssh root@<보드IP> 'umask 077; cat > /etc/oss/k3s-token'

# 2) 보드에서 — 3절 프로비저닝(1~4)을 마친 뒤 k3s agent 로 연결
oss-provision --rosbridge <2세부HW-IP> --k3s-agent <server-IP>
#   IP 만 주면 https://IP:6443. host:port, https://host:port 도 받는다.
#   이미 프로비저닝한 보드면 --rosbridge 없이 `oss-provision --k3s-agent <server-IP>` 도 된다.

# 3) 확인 — Ready 는 보드가 아니라 server 에서 본다
oss-provision --status                                  # k3s: 유닛·연결 정보·토큰 파일 있음/없음
ssh <server-user>@<server-IP> 'sudo k3s kubectl get nodes'
```

- 실제 연결은 MMF 번들 `/opt/mmf/k3s/oss-vehicle-setup.sh` 가 한다(ext-agl 컨테이너가 기동하면서
  호스트에 복사). 번들이 아직 없으면 `K3S_WAIT`(기본 180초)까지 기다린다.
- **`oss-provision` 은 런처 실행 모드를 바꾸지 않는다.** 모드는 adsw_manager 가 정한다
  (런처 Settings → `domain.env` 의 `OSS_WORKLOAD_MODE`, 또는 rosbridge 로 연결된 차량 컴퓨트를 따라감).
  - 모드가 **docker**(출하·공장 초기화 기본)면 Pod 가 배치돼도 런처 Pod 는 기다리기만 하고 화면은 docker 런처가 유지한다.
  - 모드가 이미 **k3s** 면 연결 직후 **런처 Pod 가 화면을 넘겨받는다** (3-2 실측).
- **재플래싱한 보드를 다시 붙일 때**: server 에 옛 노드가 `NotReady` 로 남아 있다. 먼저 server 에서
  옛 노드를 지운다 (`sudo k3s kubectl delete node <보드 호스트명>` — 그 노드의 node-password secret 과
  Pod 기록도 함께 정리된다). 같은 호스트명으로 새 node password 가 오면 k3s 가 조인을 거절하기 때문이다.
  절차 전체는 3-2.
- 토큰을 바꾸려면 `oss-provision --factory-reset` 후 다시 `--k3s-agent` 로 연결한다
  (server 주소가 같으면 기존 `config.yaml` 의 토큰을 그대로 쓴다).
- 보드에서는 `k3s kubectl` 대신 `/usr/local/bin/kubectl` 을 쓴다. root ssh PATH 에 `/usr/local/bin` 이
  없어 `which k3s` 는 실패해도 정상이다.

### 3-2. 재플래싱한 HMI 보드를 k3s 클러스터에 agent 로 다시 붙이기

**상황**: 보드를 재플래싱했을 때, k3s server 에 이전 노드가 `NotReady` 로 남아 있는 경우의 처리 절차.
3절 프로비저닝(`oss-provision --rosbridge <SERVER-IP>`)은 이미 완료된 상태를 전제한다.

> **참고**: 재플래싱 후 실측 결과 — `oss-provision` 완료까지 `⚠️ 런처가 아직 없다 (실행 모드 k3s)` 경고가 나오는 것은 k3s 가 붙기 전의 정상 동작이다. 번들이 `config.yaml`(0600)·KillMode drop-in 을 작성하고 `k3s-agent` 를 enable --now 한다. 이미지 pull 에 약 40초 소요. Pod 가 뜨기 전에는 docker 런처가 대체(fallback)로 잠깐 뜨다가 Pod 가 올라오면 정리된다.

```bash
# 0) (개발 PC) 재플래싱으로 <HMI 보드> 의 SSH 호스트 키가 바뀐다 — 옛 키를 지운다
ssh-keygen -R <HMI-보드-IP>

# 1) (SERVER) 옛 노드 삭제 — NotReady 인지 먼저 확인
sudo k3s kubectl get node <보드-호스트명>          # NotReady 확인
sudo k3s kubectl delete node <보드-호스트명>
sudo k3s kubectl -n kube-system get secret | grep node-password   # secret 이 사라졌는지 확인

# 2) (개발 PC) 조인 토큰을 화면에 출력하지 않고 <HMI 보드> 로 옮긴다
ssh <SERVER-USER>@<SERVER-IP> 'sudo cat /var/lib/rancher/k3s/server/node-token' \
  | ssh root@<HMI-보드-IP> 'umask 077; cat > /etc/oss/k3s-token'

# 3) (<HMI 보드>) 연결
oss-provision --status                        # 조인 토큰 파일: 있음 / 설치 번들 경로 확인
oss-provision --k3s-agent <SERVER-IP>         # → EXIT 0, "k3s agent 연결 설정 완료"
#   rosbridge 주소가 아직 설정되지 않았으면: oss-provision --rosbridge <SERVER-IP> --k3s-agent <SERVER-IP>

# 4) 확인 — Ready 는 보드가 아니라 server 에서 본다
ssh <SERVER-USER>@<SERVER-IP> 'sudo k3s kubectl get nodes'
ssh <SERVER-USER>@<SERVER-IP> 'sudo k3s kubectl -n hmi get pods -o wide'
systemctl is-enabled k3s-agent; systemctl is-active k3s-agent    # (<HMI 보드>) enabled / active
```

**확인 포인트**

| 시점 | 기대 동작 |
|---|---|
| `oss-provision` 진행 중 | pull → 컨테이너 재생성 → k3s-agent enable --now. `⚠️ 런처 없음(k3s 모드)` 경고는 정상 |
| 연결 직후 | server 에서 노드 **Ready** 확인. 런처 Pod: `FailedScheduling` → 배정 → pull → Running (약 40초) |
| Pod 가 뜨기 전 | docker 런처가 fallback 으로 잠깐 대체 |
| 최종 | 런처 Pod 가 화면 표출. `oss-mmf-ext-agl` 은 docker 그대로 |

- 보드 모드가 **k3s**(`domain.env`: `OSS_WORKLOAD_MODE=k3s`)일 때 Pod 가 화면을 넘겨받는다. docker 로 운영하려면 런처 Settings → Workload Mode 를 변경한다.
- **런처 Pod 이미지는 `:latest` 가 아니다** — ArgoCD 매니페스트에 고정된 태그로 뜬다. docker 런처(`:latest`)와 버전이 다를 수 있으므로 릴리즈 시 GitOps 매니페스트의 런처 이미지도 함께 갱신한다.
- 옛 노드를 삭제하지 않고 조인하면 k3s 의 node-password 검증으로 거절된다 — 같은 호스트명으로 재조인 시 반드시 먼저 삭제한다.

---

## 4. 검증

```bash
# 부팅 유닛 + 컨테이너
systemctl status oss-integration      # active (exited) 가 정상 (Type=oneshot)
systemctl status oss-container-preload # active (exited) 가 정상
docker ps                             # oss-mmf-ext-agl, hmi_launcher 확인
docker compose version                # Docker Compose version v2.26.0

# 베이크 컨테이너 적재 + :latest 태깅 확인 (오프라인 기동의 근거)
docker images | grep -E 'oss-mmf-ext-agl|oss-hmi-launcher|rviz2-agl'
#  기대: 각 repo 가 :provision 과 :latest **두 줄**(같은 IMAGE ID = 디스크 1회분)

# 런처가 BG 롤인지
docker inspect hmi_launcher --format '{{.Args}} | restart={{.HostConfig.RestartPolicy.Name}}'
#  기대: [hmi_launcher --window-type BG] | restart=unless-stopped
systemctl is-enabled flutter-ics-homescreen   # → disabled (BG 슬롯 경합 방지)

# GPU 경로 — 스테이징된 GL 스택과 런처의 EGL 상태
ls /opt/nv-gl/libEGL_nvidia.so.0      # 없으면: systemctl restart oss-integration (ExecStartPre 재실행)
docker logs hmi_launcher 2>&1 | grep -iE 'WAYLAND_DISPLAY|MESA-LOADER|libEGL warning'
#  기대: `WAYLAND_DISPLAY=wayland-0` 한 줄만. `MESA-LOADER … failed` 가 보이면
#  GL 스택이 컨테이너에 주입되지 않은 것 → 8-1 절 참조

# BACKGROUND 획득 확인 (전체 화면 home)
CPID=$(pgrep -x agl-compositor); journalctl _PID=$CPID --no-pager | grep -iE "curtain|background" | tail
#  기대: "Removed black curtain from output DP-1"

# 화면 캡처로 확인 (원격에서도 실제 IVI 화면 그대로 확인 가능)
sudo -u agl-driver env XDG_RUNTIME_DIR=/run/user/1001 WAYLAND_DISPLAY=wayland-0 agl-screenshooter
ls /tmp/agl-screenshot-*.png
```

---

## 5. 컨테이너 업데이트 (레지스트리에 새 이미지가 올라온 뒤)

```bash
oss-provision            # pull + 컨테이너 재생성 → 화면까지 갱신 (권장)
oss-provision --pull-only # 이미지 pull 만 수행 (컨테이너 재생성 없음 — 화면은 구 버전 유지)
oss-provision --status   # 실행 이미지 / 목록 상태 / 로그인 여부 확인
```

> ⚠️ **`--pull-only` 는 화면을 갱신하지 않는다**.
> `oss-integration.service` 는 `up -d --no-recreate` 이고 런처는 `--restart unless-stopped`
> 컨테이너라, 새 이미지를 받아도 기존 컨테이너가 **구 이미지로 계속** 뜬다.
> 그래서 `oss-provision` 이 pull 후 `hmi_launcher`·`oss-mmf-ext-agl` 을 제거하고 재생성한 뒤,
> 실행 이미지가 목록의 태그와 일치하는지 90초까지 폴링해 보고한다.

> 컨테이너 업데이트는 **호스트 쪽 도메인 적용 도구도 함께 갱신**한다 —
> `oss-mmf-ext-agl` / `oss-mmf-ext-ros2` 기동 시 엔트리포인트가
> `/opt/mmf/bin/oss-domain-apply` + `oss-domain-apply.{service,path}` 를 호스트에 설치한다
> (`oss_multisw_framework/docs/guide/dds-ros-domain-guide.md` §3-1).
> 유닛은 **다음 재부팅부터** 활성화된다(컨테이너에서 호스트 `daemon-reload` 불가).

---

## 6. 공장 초기화 (프로비저닝 이전 상태로 되돌리기)

```bash
oss-provision --help                      # 옵션 전체 (사용법·환경변수·예시)
oss-provision --factory-reset --dry-run   # 무엇이 바뀌는지 먼저 확인 (변경 없음)
oss-provision --factory-reset             # 대화형 확인 후 실행
oss-provision --factory-reset --yes --prune-dangling --purge-token   # 무인 + 완전 정리
```

**재플래싱이 필요 없다** — `oss-provision` 이 바꾼 것만 정확히 원복한다.

| 대상 | 복원 결과 |
|---|---|
| 활성 서비스 목록 | 공장 기본(런처만) + `.bak-*` 정리 |
| 런처 config | rosbridge URL → 베이크된 placeholder (cfg 사본까지, uid 1001) |
| `domain.env` | 런처 Settings 가 바꾼 `DDS_DOMAIN_ID` / `ROS_DOMAIN_ID` → 공장값(둘 다 42) |
| 컨테이너 | `hmi_launcher`·`oss-mmf-ext-agl`·`rviz2` 제거 후 재기동 |
| 이미지 | `:latest` → 베이크 `:provision` 재태깅, 스냅샷 태그(`develop-*-arm64`)·모니터 앱 이미지 제거 |
| 레지스트리 로그인 | 로그아웃 (`--purge-token` 이면 `/etc/oss/registry-token` 도 삭제) |
| k3s agent 연결 | 해제 — `k3s-agent` disable, 연결 정보(`config.yaml`·drop-in) 제거 (`--purge-token` 이면 `/etc/oss/k3s-token` 도 삭제). k3s **server** 보드는 건드리지 않는다 |

건드리지 않는 것: rootfs, `/opt/nv-gl` 스테이징(부팅 때 재생성), 로그, 네트워크 설정,
`/opt/mmf/bin/oss-domain-apply` 와 그 유닛(컨테이너가 다시 설치한다).
초기화 후에는 3절(토큰 배치 → `oss-provision --rosbridge <IP>`)을 그대로 반복한다.

---

## 7. 이후 운영

| 작업 | 명령 |
|---|---|
| 컨테이너 이미지 갱신 (화면까지) | `oss-provision` (pull + 재생성) |
| 이미지 pull 만 (화면 유지) | `oss-provision --pull-only` |
| **rosbridge(MMF) 주소 변경** | `oss-provision --rosbridge <새IP>` — 이미지 재빌드 불필요 |
| 현재 설정 확인 | `oss-provision --status` (활성 목록 · 런처 태그 · rosbridge URL · 베이크 이미지) |
| **레지스트리 토큰 교체** | `/etc/oss/registry-token` 갱신(0600) → 다음 `oss-provision` 부터 적용 |
| **k3s agent 로 연결** | `/etc/oss/k3s-token` 배치(0600) → `oss-provision --k3s-agent <server-IP>` (3-1절) |
| 런처 태그 변경 | `/opt/adsw/config/agl-service-list.yaml` 의 `image:` 수정 → `systemctl restart oss-integration` |
| **DDS/ROS 도메인 변경** | 런처 Settings 에서 값만 바꾼다 → `oss-domain-apply.path` 가 각 보드의 컨테이너를 자동 재생성. 상세: `oss_multisw_framework/docs/guide/dds-ros-domain-guide.md` |
| 수동 기동/중지 | `systemctl start\|stop oss-integration` |

---

## 8. 트러블슈팅

### 8-1. 화면 / GPU (보드 실측 2026-08-10, 2026-09-10 재확인)

| 증상 | 원인 | 해결 |
|---|---|---|
| 런처는 `docker ps` 에 보이는데 **화면이 검다** | 출력에 BACKGROUND surface 가 없어 black curtain 이 걷히지 않는다 | `docker inspect hmi_launcher --format '{{.Args}}'` 에 `--window-type BG` 가 있어야 한다. 없으면 서비스 목록의 `command_args` 확인. 컴포지터 로그에 "Removed black curtain" 이 나오는지도 함께 본다 |
| 런처가 **좌측 1080px 만** 그리거나 기동 15초 뒤 사라짐 (`xdg_surface geometry (1080x1712) is larger than … (1920x1080)`) | AGL 홈스크린이 켜져 있다 — 세로 1080x1920 전용이라 가로 출력에서 activation area 를 1080x1712 로 고정한다 | `systemctl disable --now flutter-ics-homescreen` (현행 이미지는 기본 비활성) |
| 홈스크린·런처가 **둘 다 크래시 루프** (`agl_shell extension already in use by other shell client`) | 두 클라이언트가 BG 슬롯을 다툰다. 죽은 클라이언트가 슬롯을 잡은 채 남는다 | 홈스크린을 끄고 `systemctl restart agl-compositor` 로 슬롯을 비운 뒤 `docker stop hmi_launcher && docker rm hmi_launcher` (adsw_manager 가 재생성) |
| `output already has background` | 재배포 시 이전 background 슬롯 잔존 | `systemctl restart agl-compositor` 후 런처 재기동 |
| 로그에 `libEGL warning: MESA-LOADER: failed to retrieve device information` / `egl: failed to create dri2 screen` | 컨테이너에 **Tegra 유저스페이스 GL 이 없어** glvnd 가 mesa 로 폴백. `--device /dev/dri` 는 커널 노드 접근권만 준다 | `/opt/nv-gl` 스테이징 확인 + 서비스 목록에 `LD_LIBRARY_PATH=/opt/nv-gl`, `/opt/nv-gl`·glvnd·egl_external_platform.d 마운트가 있는지 확인 |
| 로그 첫 줄이 `[INFO] WAYLAND_DISPLAY=` (빈 값) | 소켓 디렉토리만 마운트되고 `XDG_RUNTIME_DIR`/`WAYLAND_DISPLAY` env 가 없어 컴포지터에 붙지 못함 | 서비스 목록의 env 2종 확인 |
| 컨테이너 **재시작 루프** + "Failed to connect to Wayland display" | wayland 소켓 경로 불일치 | `/run/wayland-0` vs `/run/user/1001/wayland-0` — 서비스 목록의 `XDG_RUNTIME_DIR` 과 `systemctl is-active agl-compositor` 확인 |
| 런처 UI 는 뜨는데 rviz2 실행 후 **타일·Stop 이 무반응** | 런처가 BG 롤이라 입력 포커스가 cage 에 잔류 (BG 구성의 알려진 트레이드오프) | 현재는 SSH 로 `docker stop rviz2`. 가로 출력에서 NORMAL 롤은 위의 geometry 충돌로 쓸 수 없다 — 앱 팀과 재조정 필요 |

### 8-2. 모니터 전원 / 터치

| 증상 | 조치 |
|---|---|
| **모니터 전원 OFF→ON(또는 케이블 재연결) 후 검정** | DP 핫플러그로 컴포지터가 출력 disable→re-enable 하지만 background 표면을 재배치하지 않음("Removed black curtain" 안 나옴). 런처 재기동만으론 부족 → **`systemctl restart agl-compositor` 후 런처 재기동** 순으로 복구 |
| **모니터 전원 재투입 후 터치 안 됨** | 모니터 케이블이 비디오(DP)+터치(USB)를 함께 물면, 전원 OFF 시 USB 터치가 끊겼다 **다른 포트로 재열거**됨(`dmesg` 에 `usb 1-4.x: USB disconnect` → 새 번호로 재연결). 컴포지터 재시작이 새 event 노드를 다시 잡아야 함(위와 동일). 그래도 무반응이면 USB 컨트롤러 hang → USB 재바인드(`echo <port> > /sys/bus/usb/drivers/usb/unbind; …/bind`) 또는 재부팅. 파이프라인 확인: event1 에 합성 탭 주입 시 UI 가 반응하면 컴포지터→런처는 정상(=물리 패널/USB 문제) |

> **모니터 전원 재투입 = 비디오+터치 동시 끊김.** DP 핫플러그로 화면(검정)과 USB 터치(재열거)가 함께 영향받는다.
> 운영에서 무인 복구가 필요하면 DP connector 핫플러그 udev 룰로 `agl-compositor`+런처를 자동 재기동하는 훅을 두는 것을 권장.

### 8-3. pull / 인증 / 앱 동작

| 증상 | 조치 |
|---|---|
| pull 실패 (`unauthorized`) | `/etc/oss/registry-token` 배치(3절) 또는 `docker login registry.obigo.com`. 사내망이 막혀 있으면 개발 PC 에서 전송: `docker save registry.obigo.com/oss/oss-hmi-launcher:latest \| gzip \| ssh root@<보드> 'gunzip \| docker load'` |
| pull 은 됐는데 **화면이 구 버전** | `oss-integration` 은 `--no-recreate` 다 → `oss-provision` 으로 재생성 (5절) |
| 도메인을 바꿨는데 컨테이너가 옛 도메인 | `docker restart` 는 **생성 당시 env 를 재사용**한다 → 재생성이 필요하다. `oss-domain-apply` 가 그 일을 한다 — `oss_multisw_framework/docs/guide/dds-ros-domain-guide.md` |

---

## 부록 A. 부팅 자동시작 메커니즘

재부팅 후 런처가 자동으로 뜨는 경로는 **"도커 데몬이 뜬다 + 컨테이너 restart 정책"** 두 조각으로 이뤄진다.

### (A) 데몬을 부팅 시 깨우는 주체

```bash
systemctl is-enabled oss-integration docker.service docker.socket
# 현행 이미지 실측(보드 81, 2026-09-10):
#   oss-integration  enabled    ← 부팅 때 compose up 을 호출한다
#   docker.service   disabled
#   docker.socket    enabled
```

`oss-integration.service`(`Type=oneshot`, `WantedBy=multi-user.target`)가 부팅 때
`docker compose up -d --no-recreate` 를 실행하고, 그 접속이 소켓 활성화로 데몬을 깨운다.
그래서 `docker.service` 가 disabled 여도 부팅 자동 기동이 성립한다.

> ⚠️ **부팅 유닛 없이 컨테이너 restart 정책만으로** 복구하려는 구성(예: 컴퓨트 보드에
> compose 유닛을 두지 않는 경우)이라면 `docker.service` 를 **직접 enable** 해야 한다.
> `docker.socket` 만 enabled 면 소켓 활성화는 **클라이언트가 접속하는 순간에만** 데몬을
> 깨우므로, 부팅 직후엔 데몬이 없고 `--restart` 컨테이너도 복구되지 않는다 —
> 누군가 `docker ps` 를 한 번 쳐야 비로소 뜬다.
> ```bash
> systemctl enable docker.service && systemctl is-enabled docker.service   # → enabled
> ```

### (B) 컨테이너 restart policy — `--restart unless-stopped`

```bash
docker inspect <container> --format '{{.HostConfig.RestartPolicy.Name}}'   # → unless-stopped
```

- `unless-stopped`: 데몬 기동 시 자동 복구. 단, 사용자가 명시적으로 `docker stop` 한
  컨테이너는 복구하지 않는다(의도적 정지 존중).
- `always` 와의 차이: `always` 는 `docker stop` 후에도 데몬 재시작 시 다시 켠다.
  운영상 의도적 정지를 존중하려면 **`unless-stopped` 권장**.

### (A)+(B) 조합

| 구성 | 데몬 기동 경로 | restart policy | 결과 |
|---|---|---|---|
| **현행 — compose 유닛**<br>(`oss-integration.service`) | 유닛이 부팅 때 `compose up` 호출 → 소켓 활성화로 데몬 기동 | `oss-mmf-ext-agl` + `hmi_launcher` 모두 `unless-stopped` | 유닛이 스택을 세우고, 이후 데몬 재시작에도 정책이 복구한다 |
| **컨테이너 정책 단독**<br>(부팅 유닛 없음) | **`docker.service` enable 필수** | `unless-stopped` | 데몬 기동 → `oss-mmf-ext-agl` 복구 → 내부 adsw_manager 가 `hmi_launcher` 기동 |

> ⚠️ **부팅 순서**: 도커 데몬이 `agl-compositor`(wayland) 보다 먼저 떠서 런처 컨테이너
> 첫 기동이 wayland 소켓을 못 찾고 실패할 수 있다. adsw_manager 구성은
> **1Hz 모니터가 컴포지터 준비 후 자동 재기동**(self-heal)하므로 한두 번 실패해도 결국 올라온다.

---

## 부록 B. 구 방식 — systemd 직접기동 (2026-06 · 현행 아님)

이미지에 compose·컨테이너를 굽기 전에는, 플래시마다 호스트에 실행 스크립트와 systemd
유닛을 `scp` 해서 런처를 직접 띄웠다. **현행 이미지에는 `oss-hmi-launcher.service` 가 없다**
(보드 81 실측: `not-found`). 아래는 구 이미지·수동 실험 환경을 위해 보존한다.

```bash
# 0) 전제 — docker 부팅 기동 + Flutter 런타임 확인
which docker && systemctl enable docker.service && systemctl is-active docker
ls /usr/bin/flutter-auto /usr/share/flutter/3.32.5/release/lib/libflutter_engine.so

# 1) 홈스크린 비활성 (BG 슬롯 확보)
systemctl disable --now flutter-ics-homescreen.service

# 2) 이미지 pull
docker login registry.obigo.com
docker pull registry.obigo.com/oss/oss-hmi-launcher:latest

# 3) 호스트 스크립트/유닛 배포 (매 플래시 후 필요)
scp apps/docker/script/run-on-board-no-ai.sh root@<보드IP>:/opt/run-oss-hmi-launcher.sh
scp apps/docker/script/oss-hmi-launcher.service root@<보드IP>:/etc/systemd/system/

# 4) 스크립트의 IMAGE 기본값을 레지스트리 이미지로
ssh root@<보드IP> \
  "sed -i 's|IMAGE=\"\${IMAGE:-.*}\"|IMAGE=\"\${IMAGE:-registry.obigo.com/oss/oss-hmi-launcher:latest}\"|' \
   /opt/run-oss-hmi-launcher.sh"

# 5) 부팅 자동 실행 등록
ssh root@<보드IP> 'systemctl daemon-reload && systemctl enable --now oss-hmi-launcher.service'

# 6) 검증
systemctl is-active oss-hmi-launcher.service                  # → active
docker ps --filter name=oss-hmi-launcher                      # → Up
```

`run-on-board-no-ai.sh` 는 `docker run … --window-type BG --restart unless-stopped` 로
컨테이너를 띄운다(이름은 예전 그대로지만, 런처에 AI 런처봇이 없어진 뒤로는
`run-on-board-arm64.sh` 와 동작이 같다).
유닛의 핵심은 부팅 순서 보장이다:

```ini
[Unit]
Requires=agl-compositor.service docker.service
After=agl-compositor.service docker.service graphical.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh /opt/run-oss-hmi-launcher.sh
ExecStop=/usr/bin/docker stop oss-hmi-launcher
TimeoutStartSec=120

[Install]
WantedBy=graphical.target
```

> 구 방식의 컨테이너 이름은 `oss-hmi-launcher`, 현행(adsw_manager 기동)은 `hmi_launcher` 다 —
> 트러블슈팅 명령을 옮겨 쓸 때 이름을 확인한다.

---

## 참고 문서·파일

| 무엇 | 어디 |
|---|---|
| MMF·Autoware 통합 테스트 절차 (이 문서 다음 단계) | `oss_multisw_framework/docs/guide/integration-test-procedure-guide.md` |
| DDS/ROS 도메인 갱신 (`oss-domain-apply`) | `oss_multisw_framework/docs/guide/dds-ros-domain-guide.md` |
| 주요 시나리오 시퀀스 다이어그램 (슬라이드) | `oss_multisw_framework/docs/guide/operation-sequences.html` |
| Yocto 이미지 빌드 | meta-oss Yocto 레이어 (`feature/jetson-aiml-trout-20.0.3` — 내부 저장소) |
| 런처 전체화면·BG 롤 배경 | [default-launcher-setup.md](default-launcher-setup.md), [launcher-fullscreen-guide.md](launcher-fullscreen-guide.md) |
| 런타임 이미지 빌드 / 레지스트리 push | [DOCKER_GUIDE.md](../../apps/docker/docs/DOCKER_GUIDE.md) §6 |
| 구 방식 실행 스크립트·유닛 | `oss_hmi_app/apps/docker/script/{run-on-board-no-ai.sh,run-on-board-arm64.sh,oss-hmi-launcher.service}` |
