#!/usr/bin/env bash
# GPU Operator pinned (installed only if missing, flags from docs/INSTALL.md section 4) and GPU smoke test.
source "$(dirname "$0")/lib.sh"
if ! command -v helm >/dev/null; then need_sudo
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | sudo DESIRED_VERSION="$HELM_VERSION" bash || fail "helm install"; fi
if ! helm -n gpu-operator status gpu-operator >/dev/null 2>&1; then
  helm repo add nvidia https://helm.ngc.nvidia.com/nvidia >/dev/null 2>&1; helm repo update >/dev/null
  helm upgrade --install gpu-operator nvidia/gpu-operator --version "$GPU_OPERATOR_CHART_VERSION" -n gpu-operator --create-namespace \
    --set driver.enabled=false \
    --set toolkit.env[0].name=CONTAINERD_CONFIG --set toolkit.env[0].value=/var/lib/rancher/k3s/agent/etc/containerd/config.toml \
    --set toolkit.env[1].name=CONTAINERD_SOCKET --set toolkit.env[1].value=/run/k3s/containerd/containerd.sock || fail "gpu-operator install"
  log "installed gpu-operator $GPU_OPERATOR_CHART_VERSION"; fi
chart=$(helm -n gpu-operator list -o json | jq -r '.[0].chart')
[ "$chart" = "gpu-operator-$GPU_OPERATOR_CHART_VERSION" ] && pass "$chart (pinned)" || warn "$chart differs from pinned $GPU_OPERATOR_CHART_VERSION"
t0=$(date +%s)
until g=$(kubectl get node -o jsonpath='{.items[0].status.allocatable.nvidia\.com/gpu}' 2>/dev/null); [ "${g:-0}" -ge 1 ] 2>/dev/null; do
  el=$(( $(date +%s) - t0 )); [ "$el" -gt 1200 ] && { kubectl -n gpu-operator get pods; fail "no GPU allocatable after 20 min"; }
  echo "  ... ${el}s waiting for nvidia.com/gpu: $(kubectl -n gpu-operator get pods --no-headers 2>/dev/null | awk '{c[$3]++} END{for (s in c) printf "%d %s  ", c[s], s}')"; sleep 20
done
pass "allocatable nvidia.com/gpu: $g"
kubectl -n llm delete job gpu-smoke --ignore-not-found >/dev/null 2>&1
kubectl apply -f "$REPO/manifests/00-gpu-smoke.yaml" >/dev/null
echo "  gpu-smoke: first run pulls the 6 GB vLLM image, up to 20 min"
kubectl -n llm wait --for=condition=complete job/gpu-smoke --timeout=1200s >/dev/null || { kubectl -n llm get pods; kubectl -n llm logs job/gpu-smoke --tail=20; fail "gpu-smoke did not complete"; }
kubectl -n llm logs job/gpu-smoke | grep -E 'NVIDIA GB10|Driver Version' | head -2
kubectl -n llm logs job/gpu-smoke | grep -q 'NVIDIA GB10' && pass "gpu-smoke ran nvidia-smi on GB10 inside a pod" || fail "gpu-smoke output"
