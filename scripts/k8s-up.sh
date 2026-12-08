#!/usr/bin/env bash
# Create a local kind cluster and deploy the ATLAS core platform into it.
# Expects ai-inference-platform checked out next to this repository.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLATFORM="${PLATFORM_DIR:-$ROOT/../ai-inference-platform}"
CLUSTER="atlas"
NS="atlas"
OVERLAY="$ROOT/k8s/overlays/local"
METRICS_SERVER_VERSION="v0.7.2"

for tool in kind kubectl docker; do
  command -v "$tool" >/dev/null || { echo "missing: $tool" >&2; exit 1; }
done
[ -d "$PLATFORM/backend/migrations" ] || { echo "ai-inference-platform not found at $PLATFORM (set PLATFORM_DIR)" >&2; exit 1; }
[ -f "$OVERLAY/secrets.env" ] || { echo "create $OVERLAY/secrets.env from secrets.env.example first" >&2; exit 1; }

if ! kind get clusters | grep -qx "$CLUSTER"; then
  kind create cluster --config "$ROOT/k8s/kind/cluster.yaml"
fi
kubectl config use-context "kind-$CLUSTER" >/dev/null

echo "Building images (native arch, arm64 on Apple silicon)"
docker build -t atlas-backend:local -f "$PLATFORM/backend/Dockerfile" "$PLATFORM"
docker build -t atlas-frontend:local -f "$PLATFORM/frontend/Dockerfile" "$PLATFORM"
kind load docker-image atlas-backend:local atlas-frontend:local --name "$CLUSTER"

echo "Installing metrics-server for the HorizontalPodAutoscalers"
kubectl apply -f "https://github.com/kubernetes-sigs/metrics-server/releases/download/${METRICS_SERVER_VERSION}/components.yaml" >/dev/null
# kind kubelets use self-signed serving certificates.
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' >/dev/null 2>&1 || true

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n "$NS" create configmap atlas-migrations \
  --from-file="$PLATFORM/backend/migrations" --dry-run=client -o yaml | kubectl apply -f - >/dev/null

# Jobs are immutable; recreate the migration Job on every run.
kubectl -n "$NS" delete job atlas-migrate --ignore-not-found >/dev/null
kubectl apply -k "$OVERLAY"

echo "Waiting for the rollout"
kubectl -n "$NS" rollout status statefulset/db --timeout=180s
kubectl -n "$NS" wait --for=condition=complete job/atlas-migrate --timeout=300s
for d in backend worker frontend; do
  kubectl -n "$NS" rollout status "deployment/$d" --timeout=300s
done

cat <<EOF

ATLAS is running in namespace $NS.
Open it with:   kubectl -n $NS port-forward svc/frontend 8080:80
Then visit:     http://localhost:8080
EOF
