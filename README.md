# K3s Infrastructure Repository

Infrastructure-as-code repository for managing k3s Kubernetes cluster.

## Quick Start

```bash
# Clone and setup
git clone <repo-url>
cd k3s-infra

# Apply all manifests
./scripts/apply-manifests.sh

# Check cluster status
./scripts/check-status.sh
```

## Repository Structure

```
k3s-infra/
├── archive/            # Archived manifests (restorable: apps, helm values, namespaces)
├── docs/               # Documentation
├── manifests/          # Kubernetes YAML manifests (ArgoCD-tracked)
│   ├── 00-namespace/   # Namespace definitions
│   ├── 01-networking/  # Traefik, Ingress resources
│   ├── 02-storage/     # Storage classes and PVCs
│   ├── 03-monitoring/  # Beszel, Headlamp
│   ├── 08-argocd/      # ArgoCD
│   └── 99-apps/        # Application deployments
├── scripts/            # Helper scripts
├── secrets/            # (gitignored)
└── systemd/            # Node-level systemd units (rclone gdrive mount)
```

## Prerequisites

- k3s cluster running
- kubectl configured (`~/.kube/config`)
- Access to cluster

## Common Operations

```bash
# Apply everything
./scripts/apply-manifests.sh

# Check cluster health
./scripts/check-status.sh

# Backup cluster state
./scripts/backup.sh
```

## Directory Numbering Convention

Manifests are numbered for ordered application:
- `00-*`: Namespaces (applied first)
- `01-*`: Networking (Ingress, TLS)
- `02-*`: Storage (PVs, PVCs)
- `03-*`: Monitoring (Beszel, Headlamp)
- `99-*`: Applications (applied last)

## Monitoring (Beszel)

[Beszel](https://beszel.dev) provides lightweight host-level monitoring (CPU, memory, disk, temperature, GPU, SMART) with built-in alerts and native Discord notifications. The hub runs as a Deployment in `monitoring`; agents run as a DaemonSet on every node.

### Setup

```bash
# 1. Label the always-on control-plane node for monitoring workloads
kubectl label node <oracle-node> workload=monitoring

# 2. Create secrets (admin creds + agent KEY/TOKEN)
#    First run: provide admin email/password only, leave KEY/TOKEN empty
./scripts/create-beszel-secrets.sh

# 3. Apply the hub
kubectl apply -f manifests/03-monitoring/beszel-hub.yaml

# 4. Visit https://beszel.charana.dev and log in with admin credentials

# 5. Hub UI -> Settings -> Tokens -> Create Universal Token
#    Copy the KEY and TOKEN, then re-run the script:
./scripts/create-beszel-secrets.sh

# 6. Apply the agent DaemonSet (auto-registers on every node)
kubectl apply -f manifests/03-monitoring/beszel-agent.yaml

# 7. Verify agents are online
kubectl get pods -n monitoring -l app=beszel-agent -o wide

# 8. Hub UI -> Notifications -> add Discord webhook (discord://<token>@<webhookid>)
```

### Files

| File | Description |
|------|-------------|
| `manifests/03-monitoring/beszel-hub.yaml` | Hub Deployment, Service, PVC, IngressRoute (beszel.charana.dev) |
| `manifests/03-monitoring/beszel-agent.yaml` | Agent DaemonSet (hostNetwork, tolerations for all nodes) |
| `docs/secrets-templates/beszel-secrets-template.yaml` | Template for KEY/TOKEN/admin creds (reference only - not synced; real secrets via `scripts/create-beszel-secrets.sh`) |
| `scripts/create-beszel-secrets.sh` | Creates the `beszel-secrets` Kubernetes Secret |

## Kubernetes Web UI (Headlamp)

[Headlamp](https://headlamp.dev) is an actively maintained Kubernetes web UI, replacing the unmaintained Kubernetes Dashboard. It runs in the `monitoring` namespace behind Traefik at `https://headlamp.charana.dev`. Authentication uses a ServiceAccount bearer token; the backend reaches the API via its own in-cluster service account.

Headlamp includes the AI Assistant plugin (`headlamp_ai_assistant` 0.3.0-alpha). Configure its provider in the Headlamp UI with your OpenAI-compatible/OpenRouter credentials; keep the API key in your password manager or Kubernetes Secret, not in Git.

### Setup

```bash
# 1. Label the always-on control-plane node for monitoring workloads
#    (only needed once; already done if Beszel is deployed)
kubectl label node <oracle-node> workload=monitoring

# 2. Apply RBAC (ServiceAccount + cluster-admin binding + token Secret)
kubectl apply -f manifests/03-monitoring/headlamp-rbac.yaml

# 3. Apply the Deployment, Service, IngressRoute, and TLS certificate
kubectl apply -f manifests/03-monitoring/headlamp.yaml

# 4. Retrieve the login token
./scripts/create-headlamp-token.sh

# 5. Visit https://headlamp.charana.dev, choose "Bearer token", paste the token
```

### Files

| File | Description |
|------|-------------|
| `manifests/03-monitoring/headlamp.yaml` | Deployment, AI Assistant plugin, Service, Middleware, Certificate, IngressRoutes (headlamp.charana.dev) |
| `manifests/03-monitoring/headlamp-rbac.yaml` | `headlamp-admin` ServiceAccount + cluster-admin ClusterRoleBinding + token Secret |
| `scripts/create-headlamp-token.sh` | Prints/mints a ServiceAccount token for logging in to Headlamp |

## SFTPGo (Node-Specific File Manager)

[SFTPGo](https://github.com/drakkan/sftpgo) v2.7.6 (Community Edition, free) provides a browser/Android-friendly file manager (WebClient), WebAdmin, WebDAV, and SFTP. It runs in the `nas` namespace; all resources are `sftpgo-*` prefixed. Originally deployed as a candidate Nextcloud replacement - Nextcloud has since been deprecated (see `archive/`).

### Architecture

```text
charana-vps                                   pavan-vps
  sftpgo-charana Deployment (pinned)            sftpgo-pavan Deployment (pinned)
  /srv/storage  <-  /mnt/data (hostPath rw)     /srv/storage  <-  /mnt/data (hostPath rw)
  SQLite + SSH keys <- sftpgo-state-charana     SQLite + SSH keys <- sftpgo-state-pavan
                        (local-path PVC, 1Gi)                           (local-path PVC, 1Gi)

https://cvps.charana.dev      -> Traefik -> sftpgo-charana:8080 (WebClient/WebAdmin/API)
https://cvps.charana.dev/dav  -> Traefik -> sftpgo-charana:8090 (WebDAV)
<node tailscale IP>:30022     ->                     sftpgo-charana:2022 (SFTP)
```

(and mirrored on pavan-vps via `pvps.charana.dev` / port 30023)

- One instance per storage node, pinned via `nodeSelector`. Per-node Deployments instead of a DaemonSet because each instance needs its own Service so `cvps`/`pvps` hostnames always reach their node's instance - a DaemonSet gives all pods identical labels, so per-node Services cannot select them.
- Each instance has its own SQLite database and SSH host keys on a node-local PVC; databases are never shared across nodes. Pods always return to their node (nodeSelector + node-affine local-path PVs).
- `/mnt/data` is mounted read/write at `/srv/storage` with **no ownership changes**. Writes are bounded by existing host permissions: media on `pavan-vps` (1000:1000, PUID convention) is fully read/write. Creating new top-level entries in `/srv/storage` additionally requires `/mnt/data` itself to be group-writable on that node (check with `ls -ln /mnt/data`); if not, a one-time non-recursive `sudo chown :1000 /mnt/data` on that node fixes it (decide before running - never recursive chown/chmod on `/mnt/data`).
- Container runs as the image default uid/gid 1000:1000 (no root); `fsGroup: 1000` on the state PVC. Resources: requests 50m/64Mi, limits 500m/256Mi.
- Both Ingresses are behind the shared `private-zone-only` middleware - WebClient, WebAdmin, and REST API are reachable only over Tailscale, never from the public internet.
- HTTPS URL correctness behind Traefik comes from `proxy_allowed` (k3s pod CIDR): SFTPGo trusts `X-Forwarded-For`/`X-Forwarded-Proto` only from Traefik. Traefik preserves the Host header, so WebDAV COPY/MOVE work.

### First-Time Setup

1. **Public DNS (required for Let's Encrypt HTTP-01)**: like the other private hosts, add A records at your DNS provider pointing to the Oracle public IP:
   - `cvps.charana.dev` -> `80.225.224.42`
   - `pvps.charana.dev` -> `80.225.224.42`

   Split-DNS records for Tailscale clients are already committed (`manifests/01-networking/split-dns.yaml`), and no Tailscale-admin changes are needed (the whole `charana.dev` zone is already delegated).
2. Create the initial admin secrets (prompts for per-instance credentials). There is intentionally **no template in `manifests/`** for these: the Secrets stay untracked by ArgoCD so self-heal can never revert real credentials. Until they exist, the sftpgo pods wait in `CreateContainerConfigError` (fail-closed):
   ```bash
   ./scripts/create-sftpgo-secrets.sh
   ```
3. Merge to `main` - ArgoCD deploys within 3 minutes.
4. In each WebAdmin (`https://cvps.charana.dev/web/admin`, `https://pvps.charana.dev/web/admin`) create a file-manager user:
   - home directory `/srv/storage`, permissions `*` (or narrower subsets)
   - a strong, unique password (stored in that node's SQLite)
   
   Users are jailed to their home directory - nothing outside `/srv/storage` is reachable.

### Access

| Protocol | charana-vps | pavan-vps |
|----------|-------------|-----------|
| WebClient (browser/Android) | `https://cvps.charana.dev/web/client` | `https://pvps.charana.dev/web/client` |
| WebAdmin | `https://cvps.charana.dev/web/admin` | `https://pvps.charana.dev/web/admin` |
| WebDAV | `https://cvps.charana.dev/dav` | `https://pvps.charana.dev/dav` |
| SFTP | `<charana tailscale IP>:30022` | `<pavan tailscale IP>:30023` |

- All HTTP endpoints require Tailscale (private zone).
- SFTP NodePorts are Tailscale/LAN-only in practice (Oracle INPUT firewall blocks 30022 from the internet; `pavan-vps` sits behind home NAT). To use SFTP on `charana-vps` over Tailscale, open the port on that node: `sudo iptables -I INPUT -p tcp --dport 30022 -j ACCEPT && sudo netfilter-persistent save`.

### Authentication and Secrets

- Admins are seeded once from `sftpgo-secrets-<node>` on first start (`data_provider.create_default_admin` has no effect if an admin already exists). Later secret changes do **not** rotate passwords - use the WebAdmin UI.
- The Secrets are created out-of-band by `scripts/create-sftpgo-secrets.sh` and are **not tracked by ArgoCD** (no git template), so self-heal can never revert real credentials to placeholders - unlike the older template-based secrets (Beszel/tg-media), which carry that latent risk.

### Persistence, Backup, and Recovery

- Per-instance state: `sftpgo-state-<node>` PVC (1Gi, local-path) - `sftpgo.db` (SQLite, WAL mode) and SSH host keys, stored on the node's disk under `/var/lib/rancher/k3s/storage/`. No `emptyDir` anywhere.
- Backups: the existing PV restic backup (`./scripts/trigger-backup.sh pv`) covers these PVCs, or copy the PV directory directly.
- Crash/restart: SQLite WAL + graceful SIGTERM shutdown (`SFTPGO_GRACE_TIME=20`); health/readiness via unauthenticated `/healthz`. Pods return to their pinned node and their own database.

### Upgrade

1. Change the pinned `image:` tag in `manifests/99-apps/sftpgo/sftpgo.yaml` (e.g. `v2.7.7`).
2. Merge to `main`; ArgoCD restarts each Deployment normally. SQLite schema upgrades run automatically at startup.

### Rollback

```bash
# Remove SFTPGo entirely (files in /mnt/data are never touched):
kubectl delete -f manifests/99-apps/sftpgo/
kubectl -n nas delete pvc sftpgo-state-charana sftpgo-state-pavan   # optional: also drop DBs
# Or simply git-revert the merge commit and let ArgoCD prune.
```

Also remove the two public DNS A records if you want them gone. Every other workload is unaffected.

### Post-Deploy Validation Checklist

```bash
# 1. Placement + health (pods on the right nodes, 1/1 Running)
kubectl -n nas get pods -l app=sftpgo-charana -o wide
kubectl -n nas get pods -l app=sftpgo-pavan  -o wide

# 2. HTTPS + node-specific routing (Tailscale on; wrong-node LB impossible by design)
curl -I https://cvps.charana.dev/web/client    # 200
curl -I https://pvps.charana.dev/web/client    # 200

# 3. File operations in the WebClient (dedicated sftpgo-test/ dir only):
#    create dir, upload, download, rename, move, overwrite, delete.
#    Verify on the matching node's disk:  ls -la /mnt/data/sftpgo-test

# 4. Restart persistence: delete a pod, confirm it returns to its node
#    with the admin login and SQLite state intact.
kubectl -n nas delete pod -l app=sftpgo-charana

# 5. No collateral damage: other deployments running, PVCs bound as before.
kubectl -n nas get deploy,sts,cronjob -o wide
kubectl -n nas get pvc
```

### Files

| File | Description |
|------|-------------|
| `manifests/99-apps/sftpgo/sftpgo.yaml` | Both Deployments, Services (http+webdav), SFTP NodePorts, private-zone Ingresses (cvps/pvps) |
| `manifests/99-apps/sftpgo/sftpgo-pvcs.yaml` | Per-node state PVCs (local-path, 1Gi) |
| `scripts/create-sftpgo-secrets.sh` | Creates `sftpgo-secrets-{charana,pavan}` in `nas` (no git template, by design) |
| `manifests/01-networking/split-dns.yaml` | cvps/pvps split-DNS records for Tailscale clients |

## Immich Backup (Dell Laptop)

Nightly incremental backup of the Immich library from `charana-vps` to the Dell laptop's 1TB disk, with Discord notifications. The database is covered by Immich's built-in dumps (`/mnt/data/immich-library/backups/`, daily 02:00 UTC, 14 kept), which this backup ships together with the files - so every backup on the Dell contains a matched database + library pair.

### Architecture

```text
charana-vps (control plane, always on)        dell (backup node, NixOS laptop)
┌──────────────────────────────────┐          ┌────────────────────────────────┐
│ CronJob immich-backup 03:30 UTC  │ pod net  │ Deployment immich-backup-serve │
│  1. Dell Ready? (K8s API, RBAC)  │ ───────► │  rclone serve webdav :8080     │
│  2. not Ready -> Discord ping    │ (flannel │  --user immich-backup          │
│  3. rclone copy (essentials)     │  over    │  hostPath /mnt/backup          │
│  4. result -> Discord ping       │ Tailscale)│  tolerates dedicated=backup   │
│  source: /mnt/data/immich-       │          │  Service immich-backup-serve   │
│         library (readOnly)       │          │  writes /mnt/backup/immich/... │
└──────────────────────────────────┘          └────────────────────────────────┘
```

- Backed up: `library/`, `upload/` (originals), `profile/`, `backups/` (DB dumps). Skipped: `thumbs/`, `encoded-video/`, `model-cache/` - regenerable via Immich's job UI.
- `rclone copy --size-only`: incremental, and never deletes from the laptop - photos deleted in Immich stay in the backup. Originals are immutable, so size comparison is sufficient and immune to WebDAV modtime quirks.
- The backup job runs on `charana-vps`, **not** on the Dell - when the Dell is powered off, the readiness check fails from an always-on node and the Discord notification still fires (a job scheduled on the Dell could never report its own node being down).
- When the Dell drops mid-transfer, rclone fails, the failure pings Discord, and the next run recopies anything partially uploaded (truncated files have a different size).

### Setup

1. On the control plane, dedicate the node and clean up the stale jobs from the old manual backup experiment:
   ```bash
   kubectl label node dell workload=backup storage=local-1tb
   kubectl taint node dell dedicated=backup:NoSchedule
   kubectl -n backup delete job etcd-snapshot-backup pv-restic-backup
   ```
2. On the Dell (NixOS), keep it from suspending on the stand:
   ```nix
   systemd.targets.sleep.enable = false;
   systemd.targets.suspend.enable = false;
   ```
   The agent service is named `k3s` (not `k3s-agent`) by the NixOS k3s module - verify with `systemctl is-active k3s`.
3. Create the secrets (run wherever kubectl works):
   ```bash
   ./scripts/create-immich-backup-secrets.sh
   ```
   Reuses the same Discord webhook Beszel alerts through.
4. Merge to `main` - ArgoCD deploys `manifests/06-backup/` within ~3 minutes. Until the secrets exist, the serve pod waits in `CreateContainerConfigError` (fail-closed, same pattern as SFTPGo).

### Manual trigger

```bash
./scripts/trigger-immich-backup.sh
# or directly:
kubectl create job --from=cronjob/immich-backup -n backup immich-manual-$(date +%s)
kubectl -n backup logs -f job/immich-manual-<timestamp>
```

### Validation

Run a manual trigger twice. The first copies the library; the second should finish in seconds with ~0 bytes transferred - proof the incremental comparison works:

```bash
./scripts/trigger-immich-backup.sh   # full copy
./scripts/trigger-immich-backup.sh   # "Transferred: 0 B"
```

On the Dell: `ls -la /mnt/backup/immich/` and `du -sh /mnt/backup/immich`. Also sanity-check sizes on both ends: `df -h /` on the Dell vs `du -sh /mnt/data/immich-library` on `charana-vps`.

### Restore

- **Files**: copy `/mnt/backup/immich/{library,upload,profile}` from the Dell back to `/mnt/data/immich-library/` on `charana-vps` (scp over Tailscale, or rclone in reverse).
- **Database**: once the `backups/` dumps are back in `/mnt/data/immich-library/backups/`, use Immich's Administration > Maintenance > Restore database backup.

### Notes and limits

- `rclone copy` never deletes on the laptop: Immich's 14-dump DB rotation means old dumps accumulate in the backup - prune `/mnt/backup/immich/backups/` manually when needed.
- Auth is HTTP basic over the pod network; traffic crosses the WireGuard-encrypted Tailscale mesh between nodes.
- The 1TB is the ceiling - when it fills, rclone errors and Discord reports it.
- The old `scripts/trigger-backup.sh` etcd/pv jobs are known-broken (their hostPaths resolve on the backup node, where no data lives) - do not rely on them; fixing them is a separate task.

### Files

| File | Description |
|------|-------------|
| `manifests/06-backup/immich-backup-rbac.yaml` | ServiceAccount + ClusterRole (get/list nodes) for the readiness pre-flight |
| `manifests/06-backup/immich-backup-serve.yaml` | rclone serve WebDAV Deployment (Dell) + ClusterIP Service |
| `manifests/06-backup/immich-backup-cronjob.yaml` | Nightly backup CronJob (charana-vps) with readiness check + Discord notifications |
| `scripts/create-immich-backup-secrets.sh` | Creates `immich-backup-secrets` (Discord webhook + serve password, no git template by design) |
| `scripts/trigger-immich-backup.sh` | Manual backup trigger |

## GitOps with ArgoCD

ArgoCD provides automated deployment on every push to `main`. Changes merged to `main` are automatically synced to the cluster.

### Setup

```bash
# 1. Apply namespace
kubectl apply -f manifests/08-argocd/namespace.yaml

# 2. Install ArgoCD (runs official install.yaml via Job)
kubectl apply -f manifests/08-argocd/install.yaml

# 3. Wait for ArgoCD to be ready
kubectl wait --for=condition=ready pod -l app.kubernetes.io/name=argocd-server -n argocd --timeout=300s

# 4. Create the Application (points to this repo's manifests/)
kubectl apply -f manifests/08-argocd/application.yaml

# 5. Apply ingress for UI access
kubectl apply -f manifests/08-argocd/ingress.yaml

# 6. Get initial admin password
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d && echo

# 7. Visit https://argocd.charana.dev
#    Username: admin
#    Password: (from step 6)
```

### Auto-Sync Behavior

- **Enabled**: ArgoCD watches `main` branch every 3 minutes
- **Self-Heal**: Reverts manual `kubectl` changes back to Git state
- **Prune**: Deletes resources removed from Git
- **Retry**: 5 attempts with exponential backoff on sync failures

After merging to `main`, changes appear in cluster within 3 minutes. Force sync via UI or:

```bash
argocd app sync k3s-infra
```

### Directory recursion (required or the app manages nothing)

Every app in this repo lives in a **subdirectory** of `manifests/`, and ArgoCD directory-type sources do **not** recurse into subdirectories by default. `spec.source.directory.recurse: true` in `application.yaml` enables it. Without it the Application tracks zero resources yet still shows "Synced/Healthy" - which is exactly how ArgoCD sat green doing nothing until the SFTPGo deploy surfaced it. The Application does not manage itself, so apply any change to it manually:

```bash
kubectl apply -f manifests/08-argocd/application.yaml
```

Conventions that keep `selfHeal` safe now that the app manages everything under `manifests/`:

- **No Secret manifests under `manifests/`.** Real secrets are created out-of-band by `scripts/create-*-secrets.sh`; placeholder templates live in `docs/secrets-templates/` as reference only and are never synced. A committed template would let ArgoCD self-heal revert real credentials to their placeholder values.
- **One-shot bootstrap Jobs are annotated `argocd.argoproj.io/sync-options: Skip`** (`argocd-install`): Job specs are immutable, and re-applying a completed Job errors forever.
- **Controller-owned fields are ignored via `spec.ignoreDifferences`** (the `headlamp-admin` service-account token Secret, whose `/data` is populated by the token controller).

### Files

| File | Description |
|------|-------------|
| `manifests/08-argocd/namespace.yaml` | argocd namespace |
| `manifests/08-argocd/install.yaml` | Job that runs official ArgoCD install manifest (v3.6.1, server-side apply) |
| `manifests/08-argocd/argocd-cmd-params.yaml` | `server.insecure=true` - argocd-server accepts the plain-HTTP hop from TLS-terminating Traefik (prevents redirect loop) |
| `manifests/08-argocd/application.yaml` | Application resource tracking this repo's manifests/ on main (directory recursion + self-heal safety conventions) |
| `manifests/08-argocd/ingress.yaml` | Ingress + Certificate for argocd.charana.dev (private zone) |


## Network Zones (Private / Public)

Cluster services are split into two access zones behind Traefik. URLs stay the same for everyone; the only difference is whether the client is connected to Tailscale.

| Zone | Reachable from | Mechanism |
|------|----------------|-----------|
| **public** | Anyone on the internet | No access-control middleware |
| **private** | Tailscale-connected clients only | `private-zone-only` middleware (Traefik `ipAllowList`) |

Non-Tailscale clients hitting a private service get a **403 Forbidden** from Traefik.

### Zone assignment

| Host | Zone |
|------|------|
| `charana.dev`, `www.charana.dev` (portfolio) | public |
| `media.charana.dev` (jellyfin) | public |
| `photos.charana.dev` (immich) | private |
| `radarr` / `prowlarr` / `torrent` / `sonarr` / `lidarr` `.charana.dev` | private |
| `ai.charana.dev` (hermes) | private |
| `beszel.charana.dev` | private |
| `headlamp.charana.dev` | private |
| `bernoulli.charana.dev` (proxy to dsd, a Tailscale-only external server) | private |
| `cvps.charana.dev` / `pvps.charana.dev` (sftpgo) | private |

### How it works

The shared middleware `private-zone-only` lives in `kube-system` (`manifests/01-networking/private-zone.yaml`) and allows only the Tailscale CGNAT ranges (`100.64.0.0/10`, `fd7a:115c:a1::/48`). It is attached to each private Ingress / IngressRoute. Public ingresses have no such middleware.

Let's Encrypt cert issuance/renewal is unaffected: cert-manager's HTTP-01 solver creates its own challenge Ingress that is not gated by the per-app middleware.

### Source IP preservation (REQUIRED for ipAllowList to work)

The `ipAllowList` middleware only sees the Tailscale `100.x` source IP if Traefik receives the **real** client address. By default, k3s's klipper ServiceLB + flannel CNI SNAT traffic before it reaches Traefik, so Traefik sees an internal node IP — not the client IP. `externalTrafficPolicy: Local` does **not** fix this with klipper: klipper's iptables DNAT rules only match traffic destined for the node's primary IP (`10.0.0.167`), not the Tailscale interface IP (`100.126.165.111`). So split-DNS traffic to the Tailscale IP never reaches Traefik via klipper.

The fix is `manifests/01-networking/traefik-sourceip.yaml` — a k3s `HelmChartConfig` that sets `hostNetwork: true`. Traefik binds `0.0.0.0:80/443` directly on the node, listening on **all** interfaces including `tailscale0`. No klipper, no flannel hop, no SNAT — the real source IP is preserved. The Service is changed to `ClusterIP` so klipper stops owning 80/443. Since there's no Service doing port translation, Traefik listens on 80/443 directly (requires `NET_BIND_SERVICE` capability). Pinned to `charana-vps` via `nodeSelector` because split-DNS points Tailscale clients to that node's Tailscale IP.

### Split-DNS (REQUIRED for Tailscale clients to reach private services)

Public DNS resolves `*.charana.dev` to the Oracle node's **public** IP (`80.225.224.42`). On a cloud VM with 1:1 NAT, Tailscale-on clients reaching the public IP arrive at Traefik with their **ISP IP** (not a Tailscale `100.x` address), so the ipAllowList rejects them (403) — even with `externalTrafficPolicy: Local` preserving the real source.

The fix is split-DNS: an in-cluster CoreDNS (`manifests/01-networking/split-dns.yaml`) resolves private `*.charana.dev` subdomains to the Oracle node's **Tailscale IP** (`100.126.165.111`) instead of the public IP. Traffic stays inside the Tailscale tunnel and arrives at Traefik with a `100.x` source → ipAllowList passes → 200. Public subdomains (`charana.dev`, `www.charana.dev`, `media.charana.dev`) still resolve to the public IP.

| Client | DNS resolves private services to | Source Traefik sees | Result |
|--------|-----------------------------------|--------------------|--------|
| Tailscale ON | `100.126.165.111` (Tailscale IP) | `100.x` | 200 |
| Tailscale OFF | `80.225.224.42` (public IP) | ISP IP | 403 |

### In-cluster server-to-server access

When a workload inside the cluster needs to reach a private service via its **public hostname**, in-cluster pods can't use the split-DNS resolver (it `bind`s only to the Tailscale IP), so kube-dns resolves the name to the node's **public** IP and the request reaches hostNetwork Traefik with a source IP in the pod CIDR or node IP — not a Tailscale `100.x` address — which `private-zone-only` would otherwise 403.

To allow these trusted server-to-server flows, `private-zone-only` also lists the in-cluster pod CIDR (`10.42.0.0/16`), the node's internal IP (`10.0.0.167/32`), and the node's public IP (`80.225.224.42/32`, for hairpin self-loop via Oracle 1:1 NAT). This does **not** weaken the external gate: an external client's source is its ISP IP (still rejected), and the cluster already permits unrestricted pod-to-pod traffic (no `NetworkPolicy`).

| Source | Resolves private service to | Source Traefik sees | Result |
|--------|-----------------------------|--------------------|--------|
| Tailscale ON (browser) | `100.126.165.111` (Tailscale IP) | `100.x` | 200 |
| Tailscale OFF (browser) | `80.225.224.42` (public IP) | ISP IP | 403 |
| In-cluster pod (WOPI / automation) | `80.225.224.42` (public IP) | `10.42.x.x` / node IP | 200 |

### Node prerequisites (on charana-vps)

hostNetwork Traefik binds ports 80/443 directly on the node, so two node-level changes are required:

```bash
# 1. Allow non-root Traefik to bind ports < 1024
sudo sysctl -w net.ipv4.ip_unprivileged_port_start=0
echo 'net.ipv4.ip_unprivileged_port_start=0' | sudo tee /etc/sysctl.d/99-unprivileged-ports.conf

# 2. Open ports 80/443 in the INPUT chain
#    (Oracle Cloud's default firewall only allows SSH; with klipper, traffic
#     went through FORWARD, but hostNetwork traffic hits INPUT instead)
sudo iptables -I INPUT -p tcp --dport 80 -j ACCEPT
sudo iptables -I INPUT -p tcp --dport 443 -j ACCEPT
sudo netfilter-persistent save
```

### Setup

```bash
# 1. Remove any previous Traefik HelmChartConfig (e.g. externalTrafficPolicy)
kubectl delete helmchartconfig traefik -n kube-system 2>/dev/null || true

# 2. Apply the shared middleware + Traefik hostNetwork config + split-DNS
kubectl apply -f manifests/01-networking/private-zone.yaml
kubectl apply -f manifests/01-networking/traefik-sourceip.yaml
kubectl apply -f manifests/01-networking/split-dns.yaml

# 3. Delete the Traefik deployment to force k3s to re-render with new values
kubectl delete deploy traefik -n kube-system

# 4. Wait for Traefik to restart
kubectl rollout status deployment/traefik -n kube-system

# 5. Clean up any lingering klipper DaemonSet
kubectl delete ds svclb-traefik -n kube-system 2>/dev/null || true

# 6. Apply the updated ingresses + namespace labels
./scripts/apply-manifests.sh

# 7. Verify CoreDNS is serving the right records
dig @100.126.165.111 photos.charana.dev   # -> 100.126.165.111
dig @100.126.165.111 charana.dev          # -> 80.225.224.42

# 8. Verify Traefik is on hostNetwork
kubectl get deploy -n kube-system traefik \
  -o jsonpath='{.spec.template.spec.hostNetwork}{"\n"}'   # true
```

### Tailscale-side setup (REQUIRED, out-of-cluster)

```bash
# 1. In the Tailscale admin console, configure split-DNS:
#    https://login.tailscale.com/admin/dns
#    Nameservers -> Add nameserver -> Custom
#    IP: 100.126.165.111   Restrict to domain: charana.dev
#    Save
```

### Verify

```bash
# CoreDNS is serving the right records
dig @100.126.165.111 photos.charana.dev   # -> 100.126.165.111
dig @100.126.165.111 charana.dev          # -> 80.225.224.42

# Tailscale OFF -> private service returns 403, public returns 200
curl -I https://photos.charana.dev    # 403
curl -I https://charana.dev          # 200

# Tailscale ON -> both return 200
curl -I https://photos.charana.dev    # 200
curl -I https://charana.dev           # 200
```

## Google Drive Media Storage

Movies and TV shows are stored on Google Drive (5TB personal storage) and streamed to Jellyfin via an rclone FUSE mount on `pavan-vps`. Downloads, music, and Immich photos stay on local disk.

```text
Google Drive (gdrive:media/)
    │  rclone mount (FUSE, vfs-cache full)
    ▼
/mnt/gdrive/media/{movies,tv}  ←  systemd service on pavan-vps
    │  hostPath (same pattern as local volumes)
    ▼
Jellyfin / Radarr / Sonarr pods
```

Downloads remain at `/mnt/data/media/downloads` (local disk). qBittorrent downloads to fast local storage, then Radarr/Sonarr move completed files to the gdrive mount. The VFS cache (`--vfs-cache-mode full`) makes writes appear instantly - rclone uploads in the background.

### Setup

```bash
# Run on pavan-vps (the node hosting media pods)
./scripts/setup-rclone-gdrive.sh

# Create folder structure on Google Drive
rclone mkdir gdrive:media/movies
rclone mkdir gdrive:media/tv

# Upload existing media (run from the node that has the files)
rclone copy /path/to/movies gdrive:media/movies -P
rclone copy /path/to/tv gdrive:media/tv -P
# 750GB/day upload limit on personal Google Drive

# Start the mount
sudo systemctl enable --now rclone-gdrive

# Verify
systemctl status rclone-gdrive
ls /mnt/gdrive/media/

# Apply updated k8s manifests (movies/tv now point to gdrive mount)
kubectl apply -f manifests/99-apps/media/jellyfin.yaml
kubectl apply -f manifests/99-apps/media/radarr.yaml
kubectl apply -f manifests/99-apps/media/sonarr.yaml
```

### Key rclone flags

| Flag | Purpose |
|------|---------|
| `--vfs-cache-mode full` | Downloads chunks locally so Jellyfin can seek/scrub |
| `--vfs-cache-max-size 50G` | Caps local VFS cache (on `/mnt/data/rclone-cache`) |
| `--dir-cache-time 1000h` | Long directory cache to reduce API calls during library scans |
| `--tpslimit 8` | Rate-limit Google Drive API calls (avoid bans on personal drives) |
| `--allow-other` | Let k8s pods read the FUSE mount |

### Caveats

- **API limits**: Personal Google Drive has strict rate limits. Jellyfin library scans are API-heavy. `--tpslimit 8` + `--dir-cache-time 1000h` mitigate this. If bans occur, consider a Workspace Shared Drive.
- **Upload limit**: 750GB/day on personal drives. Large libraries may take multiple days to upload.
- **Boot order**: The rclone mount is a systemd service, not a k8s resource. If pods start before the mount is ready, restart them after the mount comes up: `kubectl rollout restart deploy jellyfin radarr sonarr -n media`.
- **VFS cache disk**: 50GB cache lives at `/mnt/data/rclone-cache`. Adjust `--vfs-cache-max-size` in the systemd unit if disk space is tight.

### Files

| File | Description |
|------|-------------|
| `systemd/rclone-gdrive.service` | systemd unit for the rclone FUSE mount |
| `scripts/setup-rclone-gdrive.sh` | Installs rclone, configures remote, installs systemd unit |

> The rclone config (`/etc/rclone/rclone.conf`) contains OAuth tokens and is NOT tracked in this repo.

## Security Notes

- Never commit secrets to this repo
- Use Kubernetes Secrets or external secret management
- Keep `secrets/` directory in `.gitignore`

## Contributing

1. Create feature branch
2. Test changes with `kubectl apply --dry-run=client`
3. Submit PR with description of changes
