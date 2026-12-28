# Immich

Self-hosted photo library at https://photos.homelab.krymancer.dev (LAN + Tailscale only).
Release **v4.0.1**, every image pinned by digest.

| Piece | Where | Storage |
|-------|-------|---------|
| `immich-server` (API + workers) | k3s, this directory | library on NFS `alt:/mnt/nas/share/immich`, scratch on `immich-cache` (local-path) |
| Postgres 19 + VectorChord 1.5 | k3s, `postgres.yaml` | `immich-postgres` 20Gi local-path (never NFS) |
| Valkey 9 | k3s, `redis.yaml` | none (queue only) |
| `immich-machine-learning` **CUDA** | LXC 240 `immich-ml` on alt, [terraform/immich-ml.tf](../../../terraform/immich-ml.tf) | model cache in the LXC |

Machine learning runs outside the cluster on the host RTX 2060. The server reaches it through
`IMMICH_CONFIG_MACHINE_LEARNING_URLS=http://192.168.0.21:3003`, which locks that field in the admin
UI. Face recognition, smart search and OCR all go to the GPU; thumbnails and transcoding stay on the
k3s VM's CPU.

## First deployment

1. On alt, create the library directory on the NAS (the NFS export `/mnt/nas/share` already covers it):
   ```sh
   ssh root@alt 'install -d -m 2775 -o nas -g nas /mnt/nas/share/immich'
   ```
2. Create the database password Secret (see `immich-secret.example.yaml`). Postgres and the server
   both read `DB_PASSWORD`; the server fails its startup probe until the Secret exists.
   ```sh
   kubectl -n immich create secret generic immich \
     --from-literal=DB_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
   ```
3. Bring up the GPU LXC: `terraform apply` on judy, then on alt (as root, it also adds the GPU
   devices) `bash terraform/scripts/immich-ml-provision.sh 240 v4.0.1`. See the
   [Terraform guide](../../../terraform/README.md#immich-ml-lxc-gpu).
4. Merge to `main`; Argo creates the namespace and the pods. Open the URL and create the admin
   account on first visit. Do not commit that password.
5. Admin settings to review once: Machine Learning shows the locked URL and must say the server can
   reach it; Storage Template can stay off; Video Transcoding is CPU only (no GPU in the k3s VM).

## Importing Google Takeout

Download the Takeout zips to the NAS (`/mnt/nas/share/takeout`) and run `immich-go` from any
workstation against the API. It merges the sidecar JSON back into each file, keeps albums, skips
duplicates, and can be re-run:

```sh
immich-go upload from-google-photos \
  --server https://photos.homelab.krymancer.dev \
  --api-key <key from Account settings> \
  /path/to/takeout-*.zip
```

Keep the raw zips until the import is verified in the UI.

## Resource budget

Server requests 768Mi / 250m and may use up to 3Gi / 4 cores while importing; Postgres up to 1Gi.
The ML LXC has 4 cores / 4 GiB on the host and uses roughly 2 GiB VRAM with the default models.
The k3s VM had ~7 GiB free and alt ~6 GiB before this app; watch Grafana during the first import.

## Upgrading

Immich ships breaking changes between minor versions. Read the release notes, bump the three
`ghcr.io/immich-app/*` digests here and the version passed to `immich-ml-provision.sh` together,
and apply the Postgres image change first if the notes say the vector extension moved.
`DB_PASSWORD` and the library on the NAS are the only things that cannot be recreated.

## Backup

FUTO Backups uses the **Local** backend at `/backup/warm` inside the server pod.
This is a dedicated NFS export on alt's WARM disk, separate from the NAS holding
`/data`. The server pod needs both mounts to start. Database dumps in
`/data/backups` alone do not contain the photos.

To provision the destination on alt, verify the WARM disk is mounted before creating
the directory. For a fresh directory use `mountpoint -q /mnt/warm && install -d -m 0700 -o 39010 -g 39010 /mnt/warm/backup/immich`.
In `/etc/exports.d/immich-warm.exports` use this export and load it with `exportfs -ra`:

```text
/mnt/warm/backup/immich 192.168.0.20(rw,sync,no_subtree_check,all_squash,anonuid=39010,anongid=39010,mountpoint=/mnt/warm)
```

Check the latest successful snapshot in FUTO Backups. Keep the recovery key in a
password manager outside alt. Both disks share a host and power supply, so keep
an independent off-site copy of irreplaceable originals.
