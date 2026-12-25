# Terraform (Proxmox)

Manages the guests on the standalone Proxmox host `alt` (`https://192.168.0.11:8006`, node `alt`).

| Guest | VMID | IP | Notes |
|-------|------|----|-------|
| `k3s` VM | 220 | `192.168.0.20/24` | The cluster. Pi-hole LoadBalancer and ingress also live on `.20` |
| `unifi-os` VM | 230 | `192.168.0.30/24` | UniFi OS Server. Created by hand, imported (`unifi-os.tf`); the app inside is installed with Ubiquiti's installer |
| `gpu` VM | 300 | — | Optional passthrough scaffold, off by default |
| `immich-ml` LXC | 240 | `192.168.0.21/24` | Immich machine learning on the host RTX 2060 (`immich-ml.tf`), used by `k8s/apps/immich` |

**Do not apply this module from a cloud agent against live infra.** Run it from a machine on the LAN with an SSH agent loaded. Since 2026-12-12 the working state lives on judy in `~/projects/infra/terraform/` (gitignored). After every apply, copy it to alt next to the Hermes backup as `terraform.tfstate.judy-<YYYYMMDD-HHMM>` in `/mnt/nas/share/bkp/hermes-2026-12-11/repos/homelab-infra/terraform/`. The original `terraform.tfstate` there is the pre-import copy from September.

## Replicate from scratch

After Proxmox is installed on the node, `terraform apply` (twice, see Argo below) brings up a k3s VM that installs k3s on first boot, and Argo CD pointed at this repo's app-of-apps.

### Still manual (not Terraform)

1. **Install Proxmox VE** on the host. Configure `vmbr0`, a management IP, and storage:
   - `local` (directory): ISO, LXC templates, **snippets**
   - `local-lvm` (LVM-Thin): cloud-init ISO for VMs (zfspool cannot hold that ISO)
   - `ssd` (zfspool on alt): guest disks
2. **Enable snippets** on `local`:
   ```bash
   pvesm set local --content backup,iso,vztmpl,snippets
   ```
3. **Ubuntu cloud-init template VMID 9000** with `qemu-guest-agent` installed and enabled. Apply waits on the guest agent; baking it into the template avoids a long first-boot hang. Cloud-init also installs the agent as a backup. Typical shape: Ubuntu cloud image, cloud-init drive, QEMU guest agent, DHCP or a dummy IP (the clone overwrites network via cloud-init).
4. **Proxmox API token** on alt (`terraform@pam!terraform`). See [API token](#api-token).
5. **Secrets in `terraform.tfvars`** (copy `terraform.tfvars.example`, gitignored): API token secrets, `ci_password`, `ssh_public_key`, optional GitHub PAT (`argocd_git_token`).
6. **SSH agent** on the Terraform runner with the private key that matches `ssh_public_key`. The k3s kubeconfig fetch SSHes to `192.168.0.20`.
7. Optional: GitHub PAT if Argo must clone private repos or you hit GitHub rate limits.

### What `terraform apply` does

| Layer | How |
|-------|-----|
| Cloud-init snippet | Upload `cloud-init/k3s-user-data.yaml.tftpl` to `local:snippets/` |
| k3s VM 220 | Clone template 9000, LAN `192.168.0.20/24`. **First boot** installs `qemu-guest-agent` + k3s (`tls-san` / `node-ip` = `.20`) |
| kubeconfig | SSH wait/retry, write `terraform/.kube/k3s.yaml` (gitignored) |
| Argo CD | Helm release `argocd` into namespace `argocd` (second apply) |
| Root Application | Points at `k8s/argocd/apps` in this repo (same as `k8s/argocd/root.yaml`) |

### Two applies for Argo

Set `bootstrap = true`; it gates the cloud-init snippet, the kubeconfig fetch and Argo. The Helm provider needs a kubeconfig at **plan** time, so the first apply creates the VM, runs cloud-init, and fetches kubeconfig. The second apply sees `terraform/.kube/k3s.yaml` and installs Argo + the root Application.

```bash
cd terraform
terraform init
terraform apply    # VM + k3s + kubeconfig
terraform apply    # Helm Argo CD + root Application
```

The live cluster's Argo CD was installed from upstream `install.yaml`, not this Helm release. Keep `bootstrap = false` against the live guests.

After Argo is up:

```bash
export KUBECONFIG=terraform/.kube/k3s.yaml
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
kubectl -n argocd port-forward svc/argocd-server 8080:80
```

Apps that need secrets (TLS, Cloudflare tunnel, Tailscale auth keys, …) stay degraded until those secrets exist on the new cluster. `argocd_exclude_app_files` can keep specific apps off a fresh cluster.

## API token

On alt (as root):

```bash
pveum user add terraform@pam
pveum role add Terraform -privs "Datastore.Allocate Datastore.AllocateSpace Datastore.AllocateTemplate Datastore.Audit Mapping.Audit Mapping.Modify Mapping.Use Sys.Audit Sys.Console Sys.Modify VM.Allocate VM.Audit VM.Clone VM.Config.CDROM VM.Config.Cloudinit VM.Config.CPU VM.Config.Disk VM.Config.HWType VM.Config.Memory VM.Config.Network VM.Config.Options VM.Migrate VM.Monitor VM.PowerMgmt"
pveum aclmod / -user terraform@pam -role Terraform
pveum user token add terraform@pam terraform --privsep=0
```

Copy `terraform.tfvars.example` to `terraform.tfvars` (gitignored). Never commit `terraform.tfvars` or `terraform/.kube/`.

## k3s VM

`proxmox_virtual_environment_vm.k3s` clones Ubuntu cloud-init template **VMID 9000** into VMID 220 (`k3s`), 8 cores / 16 GiB (balloon floor 8 GiB, matching the live VM) / 120G on datastore `ssd`, virtio on `vmbr0`. It used to be `k3s_alt` (staging next to the old pve host); a `moved` block renames it in state.

Clone and scsi0 stay on `ssd` (zfspool). Cloud-init ISO (`initialization.datastore_id`) must be `local-lvm`, because Proxmox cannot store that ISO on a zfspool. `initialization.hostname` is not valid on this resource in bpg/proxmox 0.113; hostname is set in the user_data snippet. bpg also rejects `user_account` together with `user_data_file_id`, so SSH user/key/password live in the snippet.

Create the Ubuntu cloud template as VMID 9000 **before** a from-scratch apply. Bake `qemu-guest-agent` into it (`apt install qemu-guest-agent` and enable the service) so apply does not hang waiting for the guest agent.

`lifecycle.ignore_changes` includes `initialization`, so cloud-init changes never replace the running VM, and user_data changes do not re-run cloud-init on a disk that has already booted. `terraform apply -replace='proxmox_virtual_environment_vm.k3s'` reinstalls from scratch and **destroys the cluster**.

## GPU passthrough scaffold (`alt`)

Optional, off by default (`enable_gpu_vm = false` → `count = 0`, nothing created):

```hcl
enable_gpu_vm  = false
gpu_vm_started = false
```

When enabled, Terraform creates Datacenter PCI mappings plus a **stopped** q35 + OVMF VM (VMID 300) on `ssd`. PCI (verified on the live host):

- `0000:03:00.0` `[10de:1f03]` GPU and `0000:03:00.1` `[10de:10f9]` HD audio
- IOMMU group 28 is clean (those two functions only)
- Attached via `hostpci.mapping` (`rtx2060`, `rtx2060-audio`) because bpg/proxmox `hostpci.id` is incompatible with API tokens

Host VFIO prep (GRUB `intel_iommu=on iommu=pt`, `vfio-pci` ids `10de:1f03,10de:10f9`, nouveau blacklist) is **not** managed by Terraform. Do not enable this while k3s 16 GiB is competing for the 32 GiB host unless you have confirmed headroom. The Terraform role needs `Mapping.Audit Mapping.Modify Mapping.Use` for the PCI mappings.

## immich-ml LXC (GPU)

`immich-ml.tf` creates an unprivileged Debian 13 container (VMID 240, 4 cores, 4 GiB, 24G on `ssd`,
`192.168.0.21`). The host keeps the NVIDIA driver; nothing is rebound to vfio and VM 220 is
untouched. Turn it off with `enable_immich_ml = false`.

Proxmox only lets `root@pam` configure device passthrough (`devN`), and the Terraform token is
not root, so the GPU devices are added by the provisioning script instead, and the resource has
`device_passthrough` in `ignore_changes`. After the first apply:

```bash
scp terraform/scripts/immich-ml-provision.sh root@alt:/root/
ssh root@alt 'bash /root/immich-ml-provision.sh 240 v4.0.1'
```

The script passes `/dev/nvidia*` into the container (`pct set --devN`, restarting it once), then
installs the NVIDIA userspace libraries that match the host driver (`nvidia-smi` on alt tells the
version), podman and nvidia-container-toolkit with `no-cgroups = true`, and a quadlet unit for
`immich-machine-learning:<ver>-cuda` on port 3003. Re-run it with a new version to upgrade. When
the host driver is upgraded, re-run it too so the guest libraries match.

Host facts it relies on: nvidia/nvidia_uvm loaded and `/dev/nvidia-uvm` present (`nvidia-modprobe -u -c=0`
recreates it after a reboot if nothing else has opened the card). Those are not managed by Terraform.
