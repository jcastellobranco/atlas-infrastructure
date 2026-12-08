# ATLAS on Kubernetes (local)

Runs the ATLAS core platform (PostgreSQL 17, migrations, FastAPI API, job worker and React frontend) on a local kind cluster, with the same production practices the ECS design uses: health probes, resource limits, autoscaling, disruption budgets, least-privilege containers and default-deny networking.

This is a local, zero-cost environment. The AWS reference architecture in `terraform/` (ECS Fargate + RDS) is unchanged.

## Architecture

```mermaid
flowchart LR
  user([Browser]) -->|port-forward :8080| fe[frontend<br/>nginx x2]
  fe -->|/api/ -> :8000| be[backend<br/>FastAPI x2-5, HPA]
  be --> db[(db<br/>PostgreSQL 17<br/>StatefulSet)]
  wk[worker<br/>SKIP LOCKED x1-4, HPA] --> db
  mig[atlas-migrate<br/>Job] --> db
  mig -. schema ready .-> be
  mig -. schema ready .-> wk
```

| Workload | Kind | Replicas | Notes |
| --- | --- | --- | --- |
| `db` | StatefulSet + PVC (2 Gi) | 1 | Local only; RDS on AWS |
| `atlas-migrate` | Job | 1 | Runs `backend/migrations/*.sql` in order, same logic as Compose |
| `backend` | Deployment + HPA | 2 to 5 | Waits for the schema in an init container; rolling update with zero unavailable |
| `worker` | Deployment + HPA | 1 to 4 | PostgreSQL lease queue, safe to scale; 60 s graceful shutdown |
| `frontend` | Deployment | 2 | nginx, proxies `/api/` to the `backend` Service |

## Requirements

- macOS on Apple silicon (an M-series MacBook Air with 16 GB is enough) or Linux.
- A container runtime: [OrbStack](https://orbstack.dev) or [Colima](https://github.com/abiosoft/colima) use less memory than Docker Desktop.
- `kind` and `kubectl`: `brew install kind kubectl`.
- `ai-inference-platform` cloned next to this repository (or set `PLATFORM_DIR`).

Images build natively for arm64 on Apple silicon; no emulation is involved.

## Run it

```bash
cp k8s/overlays/local/secrets.env.example k8s/overlays/local/secrets.env
# Set JWT_SECRET to the output of: openssl rand -hex 32
./scripts/k8s-up.sh
kubectl -n atlas port-forward svc/frontend 8080:80
# open http://localhost:8080
```

`scripts/k8s-up.sh` creates the cluster, builds and loads the images, installs metrics-server, loads the migrations into a ConfigMap, applies `k8s/overlays/local` and waits for every rollout. It is safe to run again after code changes.

Tear down with `./scripts/k8s-down.sh` (deletes the cluster and its database data).

## Useful checks

```bash
kubectl -n atlas get pods,hpa
kubectl -n atlas logs job/atlas-migrate
kubectl -n atlas top pods
# Watch the worker scale under load
kubectl -n atlas get hpa worker --watch
```

## Security choices

- Every pod runs with the `RuntimeDefault` seccomp profile, drops all Linux capabilities and blocks privilege escalation.
- API, worker and migration containers run as non-root with a read-only root filesystem.
- Service account tokens are not mounted; no workload talks to the Kubernetes API.
- NetworkPolicies deny all traffic by default, then allow only frontend to backend, the database clients to PostgreSQL, and DNS. kind (0.24 and later) and k3d enforce them.
- Secrets come from a gitignored `secrets.env`. The database role passwords match the local development roles created by the platform migrations and must never be used outside a laptop.

## Known limits and next steps

- **Readiness:** the API only exposes `/health/live`, so readiness reuses it. A `/health/ready` endpoint that checks the database would make rollouts safer.
- **Frontend user:** the upstream nginx image runs as root to bind port 80. Moving to `nginx-unprivileged` on port 8080 would allow `runAsNonRoot`.
- **Worker autoscaling:** scales on CPU. Scaling on queue depth (KEDA with a PostgreSQL trigger) is the better signal.
- **Observability:** pods carry Prometheus scrape annotations (`/metrics/` on the API, `:9101` on the worker), but no Prometheus is installed to keep memory low on a laptop, and the default-deny policies would need an allow rule for it.
- **Scope:** the RAG, evaluation and agent services are not included yet; add them as further Deployments in `k8s/base`.
- **Cloud:** to show a live demo, an EKS or managed cluster can reuse `k8s/base` with a new overlay pointing at RDS and ECR. Shut it down after demos to avoid charges.
