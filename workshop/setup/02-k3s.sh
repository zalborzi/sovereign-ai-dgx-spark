#!/usr/bin/env bash
# k3s pinned, node IP on the dummy interface, Traefik and servicelb disabled (no Ingress, no LoadBalancer).
source "$(dirname "$0")/lib.sh"; need_sudo
CFG=/etc/rancher/k3s/config.yaml
want="write-kubeconfig-mode: \"0644\"
node-ip: ${NODE_IP}
advertise-address: ${NODE_IP}
flannel-iface: ${DUMMY_IF}
disable:
  - traefik
  - servicelb"
sudo mkdir -p /etc/rancher/k3s; changed=0
if [ "$(sudo cat "$CFG" 2>/dev/null)" != "$want" ]; then
  [ -f "$CFG" ] && sudo cp -a "$CFG" "$CFG.bak.$(date +%Y%m%d%H%M%S)"
  printf '%s\n' "$want" | sudo tee "$CFG" >/dev/null; changed=1; log "wrote $CFG (traefik and servicelb disabled)"
fi
if ! command -v k3s >/dev/null; then
  curl -sfL https://get.k3s.io | sudo INSTALL_K3S_VERSION="$K3S_VERSION" sh -s - --write-kubeconfig-mode 644 || fail "k3s install"
  log "installed k3s $K3S_VERSION"
elif [ "$changed" = 1 ]; then
  sudo systemctl restart k3s; log "restarted k3s to apply $CFG"
fi
cur=$(k3s --version | awk 'NR==1{print $3}')
[ "$cur" = "$K3S_VERSION" ] && pass "k3s $cur (pinned)" || warn "k3s $cur differs from pinned $K3S_VERSION"
for i in $(seq 1 60); do kubectl get node --no-headers 2>/dev/null | grep -q ' Ready ' && break; sleep 5; done
kubectl get node --no-headers | grep -q ' Ready ' && pass "node Ready" || fail "node not Ready"
ip=$(kubectl get node -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
[ "$ip" = "$NODE_IP" ] && pass "node InternalIP $ip" || fail "node InternalIP is $ip"
for i in $(seq 1 24); do kubectl -n kube-system get deploy traefik >/dev/null 2>&1 || break; sleep 5; done
if kubectl -n kube-system get svc traefik >/dev/null 2>&1 && ! kubectl -n kube-system get deploy traefik >/dev/null 2>&1; then
  echo "--- evidence before cleanup"
  kubectl -n kube-system get svc traefik -o jsonpath='deletionTimestamp={.metadata.deletionTimestamp} finalizers={.metadata.finalizers}{"\n"}'
  kubectl -n kube-system patch svc traefik --type=merge -p '{"metadata":{"finalizers":null}}' >/dev/null 2>&1
  kubectl -n kube-system delete svc traefik --ignore-not-found --wait=true --timeout=60s >/dev/null 2>&1
  log "removed leftover traefik Service"
fi
n=$(kubectl -n kube-system get deploy,svc,ds -o name 2>/dev/null | grep -cE 'traefik|svclb')
[ "$n" = 0 ] && pass "traefik and servicelb removed" || { kubectl -n kube-system get deploy,svc,ds | grep -E 'traefik|svclb'; fail "traefik/servicelb still present"; }
kubectl get svc -A --no-headers | awk '$3=="LoadBalancer"||$3=="NodePort"' | grep -q . && fail "LoadBalancer/NodePort service exists" || pass "no LoadBalancer or NodePort services"
kubectl -n llm rollout status deploy/mistral --timeout=120s >/dev/null 2>&1 && pass "mistral Ready" || warn "mistral not deployed yet (expected on a fresh box)"
