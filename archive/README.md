# Archived Manifests

Archived on: 2026-11-12

## Reason
Unused services identified for removal

## Contents

### Monitoring Stack
- Prometheus (helm)
- Loki (helm)
- Alloy (helm)
- Grafana admin secrets
- deploy-observability.sh (helm releases uninstalled from cluster 2026-11-21; Beszel + Headlamp kept)

### Backup
- etcd backup CronJob
- PV backup CronJob (Restic)

### GPU
- NVIDIA device plugin

### AI/LLM
- Ollama
- Open-WebUI
- Hermes Agent (prashan instance)
- Omniroute
- OpenClaw

### Tools
- Stirling PDF
- sample-deployment.yaml template

### NAS (archived 2026-12-25)
- Nextcloud (`cloud.charana.dev`) - deployment, cron, redis, `postgres-shared` StatefulSet, init job, PVC
- Collabora (`office.charana.dev`) - Nextcloud's WOPI office suite (aliasgroup allowed only `cloud.charana.dev`, useless without it)

Data was wiped on deprecation (`/mnt/data/nextcloud-data`, `postgres-data-postgres-shared-0` PVC; `nextcloud-html` PVC pruned by ArgoCD). Restore requires recreating the out-of-band Secrets first:

```bash
kubectl -n nas create secret generic postgres-shared-secrets --from-literal=postgres-password=<pw>
kubectl -n nas create secret generic nextcloud-secrets --from-literal=db-password=<pw> --from-literal=admin-password=<pw>
kubectl -n nas create secret generic collabora-admin-secret --from-literal=username=<user> --from-literal=password=<pw>
```

### Namespaces (archived 2026-11-21)
- production
- staging
- llm

## Restore
To restore any service, move manifests back and apply:
```bash
kubectl apply -f <manifest>
```
