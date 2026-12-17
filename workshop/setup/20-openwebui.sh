#!/usr/bin/env bash
# Open WebUI v0.10.2: fresh PVC, offline from first boot, secret key in a Secret,
# localhost-only access on 127.0.0.1:18080 through a systemd socat unit to a fixed ClusterIP.
source "$(dirname "$0")/lib.sh"; need_sudo
M="$REPO/workshop/manifests/openwebui.yaml"; SVC_IP="10.43.180.80"; URL="http://dgx-demo.test:18080"
VARS="WEBUI_SECRET_KEY WEBUI_NAME OFFLINE_MODE RAG_EMBEDDING_MODEL_AUTO_UPDATE ENABLE_OLLAMA_API ENABLE_OPENAI_API OPENAI_API_BASE_URLS OPENAI_API_KEYS DEFAULT_MODELS TASK_MODEL TASK_MODEL_EXTERNAL ENABLE_TITLE_GENERATION ENABLE_TAGS_GENERATION ENABLE_FOLLOW_UP_GENERATION ENABLE_AUTOCOMPLETE_GENERATION ENABLE_RETRIEVAL_QUERY_GENERATION ENABLE_SEARCH_QUERY_GENERATION ENABLE_WEB_SEARCH ENABLE_IMAGE_GENERATION ENABLE_CODE_INTERPRETER ENABLE_CODE_EXECUTION ENABLE_EVALUATION_ARENA_MODELS ENABLE_COMMUNITY_SHARING ENABLE_API_KEYS RAG_TOP_K DEFAULT_MODEL_PARAMS ENABLE_RAG_HYBRID_SEARCH RAG_FULL_CONTEXT BYPASS_EMBEDDING_AND_RETRIEVAL USER_PERMISSIONS_CHAT_CONTROLS USER_PERMISSIONS_CHAT_PARAMS"
[ -s "$SECRETS/webui-secret-key" ] || { (umask 077; printf '%s' "$(openssl rand -hex 32)" > "$SECRETS/webui-secret-key"); log "generated WEBUI_SECRET_KEY into secrets/"; }
chmod 600 "$SECRETS/webui-secret-key"
kubectl get ns ui >/dev/null 2>&1 || kubectl create ns ui >/dev/null
kubectl -n ui get secret openwebui-secret >/dev/null 2>&1 || { kubectl -n ui create secret generic openwebui-secret --from-file=WEBUI_SECRET_KEY="$SECRETS/webui-secret-key" >/dev/null && log "created Secret ui/openwebui-secret"; }
pass "WEBUI_SECRET_KEY in Secret ui/openwebui-secret (value not shown)"
if [ "$(kubectl -n ui get deploy openwebui -o jsonpath='{.spec.template.spec.volumes[0].persistentVolumeClaim.claimName}' 2>/dev/null)" = "openwebui-data" ]; then
  kubectl -n ui delete deploy openwebui --wait=true >/dev/null && log "deleted old openwebui Deployment (PVC openwebui-data kept)"; fi
cur_ip=$(kubectl -n ui get svc openwebui -o jsonpath='{.spec.clusterIP}' 2>/dev/null)
[ -n "$cur_ip" ] && [ "$cur_ip" != "$SVC_IP" ] && kubectl -n ui delete svc openwebui >/dev/null && log "recreating Service openwebui with ClusterIP $SVC_IP"
kubectl get svc -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name} {.spec.clusterIP}{"\n"}{end}' | grep " $SVC_IP$" | grep -v '^ui/openwebui ' && fail "ClusterIP $SVC_IP already in use"
t0=$(date +%s); kubectl apply -f "$M" >/dev/null || fail "apply openwebui.yaml"; log "applied workshop/manifests/openwebui.yaml"
until kubectl -n ui rollout status deploy/openwebui --timeout=20s >/dev/null 2>&1; do
  el=$(( $(date +%s) - t0 )); [ "$el" -gt 1200 ] && { kubectl -n ui logs deploy/openwebui --all-containers --tail=30; fail "openwebui not Ready after 20 min"; }
  echo "  ... ${el}s $(kubectl -n ui get pods -l app=openwebui --no-headers | awk '{print $1,$2,$3}' | tr '\n' ' ')"
done
pass "openwebui Ready, $(( $(date +%s) - t0 ))s from apply"
pod=$(kubectl -n ui get pods -l app=openwebui --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}')
echo "  seed-cache: $(kubectl -n ui logs "$pod" -c seed-cache 2>&1 | tr '\n' ' ' | cut -c1-300)"
kubectl -n ui exec "$pod" -c openwebui -- ls /app/backend/data/cache/embedding/models | grep -q 'all-MiniLM-L6-v2' && pass "MiniLM embedding model is on the PVC" || fail "MiniLM not on the PVC"
kubectl -n ui exec "$pod" -c openwebui -- sh -c 'ls /app/backend/data/cache/tiktoken | grep -q .' && pass "tiktoken cache is on the PVC" || warn "tiktoken cache empty"
kubectl -n ui exec "$pod" -c openwebui -- cat /app/backend/open_webui/env.py /app/backend/open_webui/config.py > "$WS/owui-env-config-src.txt"
tr -s '[:space:]' ' ' < "$WS/owui-env-config-src.txt" > "$WS/owui-src-flat.txt"; miss=""; for v in $VARS; do grep -qE "(getenv|environ\.get)\( ?['\"]$v['\"]" "$WS/owui-src-flat.txt" || miss="$miss $v"; done
[ -z "$miss" ] && pass "all $(wc -w <<<"$VARS") Open WebUI env vars exist in the running source" || fail "not found in running source:$miss"
command -v socat >/dev/null || { sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq socat >/dev/null && log "installed socat"; }
command -v socat >/dev/null || fail "socat missing"
UNIT=/etc/systemd/system/lgk-webui-forward.service; changed=0
cat <<U | sudo tee "$UNIT.new" >/dev/null
[Unit]
Description=LGK workshop: Open WebUI on 127.0.0.1:18080 only (to ClusterIP $SVC_IP)
After=k3s.service
Wants=k3s.service

[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:18080,bind=127.0.0.1,reuseaddr,fork TCP:$SVC_IP:80
Restart=always
RestartSec=2
DynamicUser=yes

[Install]
WantedBy=multi-user.target
U
if sudo cmp -s "$UNIT.new" "$UNIT"; then sudo rm -f "$UNIT.new"; else sudo mv "$UNIT.new" "$UNIT"; changed=1; log "wrote $UNIT"; fi
pkill -f "port-forward svc/openwebui" 2>/dev/null && log "stopped old kubectl port-forward"
sudo systemctl daemon-reload; sudo systemctl enable lgk-webui-forward.service >/dev/null 2>&1
[ "$changed" = 1 ] && sudo systemctl restart lgk-webui-forward.service || sudo systemctl start lgk-webui-forward.service
systemctl is-enabled -q lgk-webui-forward && systemctl is-active -q lgk-webui-forward && pass "lgk-webui-forward active and enabled at boot" || fail "forwarder not active"
for i in $(seq 1 15); do addrs=$(ss -ltnH 'sport = :18080' | awk '{print $4}' | sort -u | tr '\n' ' '); [ -n "$addrs" ] && break; sleep 1; done
[ "$addrs" = "127.0.0.1:18080 " ] && pass "port 18080 bound to 127.0.0.1 only" || fail "18080 bound to: $addrs"
for i in $(seq 1 20); do curl -fsS --noproxy '*' -m 5 "$URL/health" >/dev/null 2>&1 && break; sleep 2; done
curl -fsS --noproxy '*' -m 5 "$URL/health" >/dev/null && pass "$URL/health answers" || fail "$URL/health"
echo "  /api/config: $(curl -s --noproxy '*' "$URL/api/config" | jq -c '{name, version, onboarding}')"
kubectl -n ui logs deploy/openwebui -c openwebui > "$WS/openwebui-start.log" 2>&1
hf=$(grep -ciE 'huggingface\.co|Failed to resolve|Max retries' "$WS/openwebui-start.log")
[ "$hf" = 0 ] && pass "no Hugging Face access in the Open WebUI log" || warn "$hf Hugging Face lines in the log"
