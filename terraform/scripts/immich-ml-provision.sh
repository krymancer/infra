#!/usr/bin/env bash
# Provision the immich-ml LXC (terraform/immich-ml.tf) from the Proxmox host.
#
# Run on alt as root, after `terraform apply` created and started the container:
#   bash immich-ml-provision.sh 240 v4.0.1
#
# What it does (idempotent, safe to re-run):
#   0. pct set devN: pass /dev/nvidia* into the container. Only root@pam may do
#      this, which is why Terraform (API token) does not.
# Inside the guest:
#   1. apt: podman, curl, kmod, pciutils
#   2. NVIDIA userspace libraries + nvidia-smi matching the HOST driver version
#      (no kernel module: the host owns the card, the LXC only gets /dev/nvidia*)
#   3. nvidia-container-toolkit with no-cgroups=true (required in LXC) and a CDI spec
#   4. a podman quadlet unit running immich-machine-learning:<ver>-cuda on :3003
#
# Beyond `pct set`/`pct exec`, the script does not touch the host.
set -euo pipefail

VMID="${1:?usage: $0 <vmid> <immich version, e.g. v4.0.1>}"
IMMICH_VERSION="${2:?usage: $0 <vmid> <immich version, e.g. v4.0.1>}"
IMAGE="ghcr.io/immich-app/immich-machine-learning:${IMMICH_VERSION}-cuda"

if ! command -v nvidia-smi >/dev/null; then
  echo "nvidia-smi not found on the host; the host driver must be installed first" >&2
  exit 1
fi
DRIVER_VERSION="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -1)"
echo "host driver: ${DRIVER_VERSION}"

for dev in /dev/nvidia0 /dev/nvidiactl /dev/nvidia-uvm /dev/nvidia-uvm-tools; do
  [ -e "$dev" ] || { echo "missing $dev on the host (try: nvidia-modprobe -u -c=0)" >&2; exit 1; }
done

GPU_DEVICES=(/dev/nvidia0 /dev/nvidiactl /dev/nvidia-uvm /dev/nvidia-uvm-tools /dev/nvidia-caps/nvidia-cap1 /dev/nvidia-caps/nvidia-cap2)

echo "== device passthrough"
changed=0
for i in "${!GPU_DEVICES[@]}"; do
  want="${GPU_DEVICES[$i]},mode=0666"
  have="$(pct config "$VMID" | sed -n "s/^dev$i: //p")"
  if [ "$have" != "$want" ]; then
    pct set "$VMID" --dev"$i" "$want"
    changed=1
  fi
done
pct config "$VMID" | grep '^dev'
# devN entries are read at container start.
if [ "$changed" = 1 ] && pct status "$VMID" | grep -q running; then
  pct stop "$VMID" && pct start "$VMID"
fi
pct status "$VMID" | grep -q running || pct start "$VMID"
sleep 5

run() { pct exec "$VMID" -- bash -euo pipefail -c "$*"; }

echo "== packages"
run "export DEBIAN_FRONTEND=noninteractive; apt-get update -q && apt-get install -yq --no-install-recommends curl ca-certificates gnupg podman kmod pciutils"

echo "== NVIDIA userspace ${DRIVER_VERSION}"
if ! run "command -v nvidia-smi >/dev/null && nvidia-smi --query-gpu=driver_version --format=csv,noheader | grep -qx '${DRIVER_VERSION}'"; then
  run "curl -fsSL -o /tmp/nvidia.run https://us.download.nvidia.com/XFree86/Linux-x86_64/${DRIVER_VERSION}/NVIDIA-Linux-x86_64-${DRIVER_VERSION}.run"
  run "sh /tmp/nvidia.run --silent --no-kernel-modules --no-nouveau-check --no-x-check --no-dkms && rm -f /tmp/nvidia.run"
fi
run "nvidia-smi -L"

echo "== nvidia-container-toolkit"
run "curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg --yes"
run "curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' > /etc/apt/sources.list.d/nvidia-container-toolkit.list"
run "export DEBIAN_FRONTEND=noninteractive; apt-get update -q && apt-get install -yq nvidia-container-toolkit"
# In an LXC the toolkit cannot manage cgroups; the device nodes are already there.
run "sed -i 's/^#\\?no-cgroups = .*/no-cgroups = true/' /etc/nvidia-container-runtime/config.toml"
run "mkdir -p /etc/cdi && nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml && nvidia-ctk cdi list"

echo "== quadlet"
run "mkdir -p /etc/containers/systemd && cat > /etc/containers/systemd/immich-ml.container <<UNIT
[Unit]
Description=Immich machine learning (CUDA)
After=network-online.target
Wants=network-online.target

[Container]
Image=${IMAGE}
AutoUpdate=registry
AddDevice=nvidia.com/gpu=all
PublishPort=3003:3003
Volume=immich-ml-cache:/cache
Environment=MACHINE_LEARNING_WORKERS=1
Environment=MACHINE_LEARNING_MODEL_TTL=600
# Keep the models warm so the first search after idle does not stall.
Environment=MACHINE_LEARNING_PRELOAD__CLIP__TEXTUAL=ViT-B-32__openai
Environment=MACHINE_LEARNING_PRELOAD__CLIP__VISUAL=ViT-B-32__openai
Environment=MACHINE_LEARNING_PRELOAD__FACIAL_RECOGNITION__DETECTION=buffalo_l
Environment=MACHINE_LEARNING_PRELOAD__FACIAL_RECOGNITION__RECOGNITION=buffalo_l
HealthCmd=python3 -c \"import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:3003/ping').status==200 else 1)\"
HealthInterval=30s

[Service]
Restart=always
TimeoutStartSec=900

[Install]
WantedBy=multi-user.target
UNIT"
run "systemctl daemon-reload && systemctl enable --now immich-ml.service || true"
run "podman pull ${IMAGE} >/dev/null && systemctl restart immich-ml.service"

echo "== smoke test"
sleep 20
run "curl -fsS http://127.0.0.1:3003/ping && echo"
run "podman logs --tail 20 systemd-immich-ml 2>/dev/null || journalctl -u immich-ml -n 20 --no-pager"
echo "look for 'CUDAExecutionProvider' in the ML logs once the first job runs."
