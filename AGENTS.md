# AGENTS.md

Infrastructure-as-code for my homelab: the Proxmox guests via Terraform, and most Kubernetes
workloads via ArgoCD app-of-apps on k3s. The fleet as a whole (workstations, SSH, conventions) is
described in the global agent context that the dotfiles repo generates (`~/.claude/CLAUDE.md`,
`~/.codex/AGENTS.md`, ...).

## Topology

One standalone Proxmox host, `alt`, runs everything. There is a single cluster and no staging.

| Guest | IP | What | In Terraform |
|-------|----|------|--------------|
| `alt` (host) | 192.168.0.11 | Proxmox VE, node `alt` | - |
| VM 220 `k3s` | 192.168.0.20 | The cluster: Traefik, ArgoCD, Pi-hole LoadBalancer (LAN DNS) | yes |
| VM 230 `unifi-os` | 192.168.0.30 | UniFi OS Server (manages the U7 AP and USW-Lite-8-PoE); UI at `uos.homelab.krymancer.dev` | yes (imported) |
| VM 300 `gpu` | - | RTX 2060 passthrough scaffold, off by default | yes (count 0) |

Networking:
- LAN `192.168.0.0/24`. Tailscale subnet router `homelab` (`k8s/apps/tailscale`) advertises it to the tailnet.
- DNS: Pi-hole at `192.168.0.20`. Every `*.homelab.krymancer.dev` name is a record in
  `k8s/apps/pihole/configmap.yaml` pointing at `192.168.0.20` (Traefik).
- TLS: one wildcard cert `*.homelab.krymancer.dev` (cert-manager, Let's Encrypt DNS-01 via Cloudflare)
  in `default/homelab-wildcard-tls`. Reflector mirrors it into the namespaces listed in
  `k8s/apps/cert-manager/wildcard-cert.yaml`.
- Check `k8s/apps/cloudflared/configmap.yaml` for public tunnel routes. For private apps, verify
  the ingress references the namespace's `lan-only` Traefik middleware.

## Layout

```
k8s/argocd/root.yaml          root Application (syncs k8s/argocd/apps)
k8s/argocd/apps/<app>.yaml    one Application per app
k8s/apps/<app>/               plain manifests (or kustomization) for that app
k8s/apps/ingress/             ingresses for apps without their own ingress.yaml
k8s/apps/monitoring/          values.yaml = kube-prom Helm release (NOT Argo-synced); extras/ is synced
terraform/                    Proxmox guests on alt; read terraform/README.md first
```

Most Applications point at this repo's `main`. `discord-bot` and `pjc-artifact-syncer` pull manifests
from their own repos.

## How changes reach the cluster

- Check the Application for its source, target revision and sync policy. With automated sync,
  merging to the tracked branch can deploy immediately. With self-healing enabled, Argo CD
  can revert manual edits. Change the manifests in the source repo.
- Start with read-only checks. A restart or pod deletion can interrupt single-replica services.
- Own apps (compass, car-info) are built in their repos. Their CI commits `Deploy <App> <sha>` here,
  bumping the image digest in `k8s/apps/<app>/workloads.yaml`. Don't edit those digests by hand.
- Pin third-party images by digest or exact tag. Check init containers when updating an image.
- `k8s/apps/monitoring/values.yaml` is applied with `helm upgrade kube-prom` (command in the file).
- The live ArgoCD was installed from upstream `install.yaml`, not the Terraform Helm release.

## Adding an app

Use [Home Assistant](k8s/apps/home-assistant/) as an example for a private, stateful app.

1. `k8s/apps/<app>/`: `namespace.yaml`, deployment (pinned image, resource requests and limits),
   `service.yaml`, `pvc.yaml` (local-path, RWO) if stateful.
2. Ingress: host `<app>.homelab.krymancer.dev`, `ingressClassName: traefik`, entrypoint `websecure`,
   `tls.secretName: homelab-wildcard-tls`, middleware `<ns>-lan-only@kubernetescrd` with a `lan-only`
   Middleware in the namespace.
3. `k8s/argocd/apps/<app>.yaml` (with `CreateNamespace=true`).
4. Add the namespace to **both** reflector lists in `k8s/apps/cert-manager/wildcard-cert.yaml`.
5. Add `192.168.0.20 <app>.homelab.krymancer.dev` to `k8s/apps/pihole/configmap.yaml`.

## Secrets

Never commit real secrets. The repo carries `*-secret.example.yaml` / `config.example.txt` templates
and app-specific scripts such as [provision-secrets.py](k8s/apps/reactive-resume/provision-secrets.py).
Keep real secret values out of Git. `terraform.tfvars`, `*.tfstate` and `terraform/.kube/` are
gitignored. Keep it that way.

## Guardrails

- The cluster is live and there is nowhere else to test. Prefer small changes that are easy to revert.
- Run Terraform only from the LAN with an SSH agent loaded. Never apply from a cloud agent.
  See [the Terraform guide](terraform/README.md) for the latest documented state backup on
  `alt`. Verify the working state before planning. Stop if it is missing or stale.
- Show `terraform plan` and get approval before `apply`. Stop if the plan replaces or destroys
  VM 220. Replacing `proxmox_virtual_environment_vm.k3s` destroys the cluster.
- Keep `bootstrap = false` on the live cluster. Bootstrap is for fresh builds and enables
  cloud-init, kubeconfig retrieval and Argo CD installation.
- VM 230 (`unifi-os`) was created by hand and imported. Never clone it: UniFi OS remote-access tokens would be shared.
- Persistence is not backup. Don't delete PVCs, TSDB/WAL data or app databases to free space.
- Many app READMEs (`k8s/apps/<app>/README.md`) document resource budgets and pinned versions. Read
  the app's README before changing it.

## Checking live state

```sh
export KUBECONFIG=~/.kube/config-k3s          # the cluster (192.168.0.20)
kubectl -n argocd get applications            # sync/health of every app
kubectl -n home-assistant get pods,svc,ingress,pvc
kubectl -n home-assistant logs deploy/home-assistant -c home-assistant --tail=200
ssh root@alt qm list                         # Proxmox VMs
```
