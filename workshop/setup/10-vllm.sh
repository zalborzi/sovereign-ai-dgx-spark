#!/usr/bin/env bash
# vLLM serving Mistral 7B from the hf-cache PVC, offline by default.
# Empty cache: FIRST_DOWNLOAD=1 bash 10-vllm.sh, then rerun WITHOUT it to prove the offline start.
source "$(dirname "$0")/lib.sh"
MODEL_DIR="models--${MODEL_ID//\//--}"
OFF=1; [ "${FIRST_DOWNLOAD:-0}" = 1 ] && OFF=0
SED="s/__HF_OFFLINE__/$OFF/g"; TMO=1200
[ "$OFF" = 0 ] && { SED="$SED; s/failureThreshold: 120/failureThreshold: 720/"; TMO=7200; }
kubectl get ns llm >/dev/null 2>&1 || kubectl create ns llm >/dev/null
kubectl -n llm get secret hf-token >/dev/null 2>&1 && pass "hf-token secret exists (value not shown)" \
  || fail 'hf-token missing. Run: read -rs HF_TOKEN && kubectl -n llm create secret generic hf-token --from-literal=token="$HF_TOKEN"; unset HF_TOKEN'
kubectl apply -f "$REPO/manifests/01-hf-cache-pvc.yaml" >/dev/null
t0=$(date +%s)
sed "$SED" "$REPO/workshop/manifests/mistral.yaml" | kubectl apply -f - >/dev/null
[ "${RESTART:-0}" = 1 ] && kubectl -n llm rollout restart deploy/mistral >/dev/null
log "applied workshop/manifests/mistral.yaml (HF_HUB_OFFLINE=$OFF)"
until kubectl -n llm rollout status deploy/mistral --timeout=30s >/dev/null 2>&1; do
  el=$(( $(date +%s) - t0 )); [ "$el" -gt "$TMO" ] && fail "mistral not Ready after $((TMO/60)) min"
  echo "  ... ${el}s  $(kubectl -n llm get pods -l app=mistral --no-headers | awk '{print $1, $3}' | tr '\n' ' ') | $(kubectl -n llm logs deploy/mistral --tail=1 2>/dev/null | cut -c1-90)"
done
pass "mistral Ready, $(( $(date +%s) - t0 ))s from apply"
pod=$(kubectl -n llm get pods -l app=mistral --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}')
envoff=$(kubectl -n llm get deploy mistral -o json | jq -r '.spec.template.spec.containers[0].env[] | select(.name=="HF_HUB_OFFLINE") | .value')
[ "$envoff" = "1" ] && pass "HF_HUB_OFFLINE=1 in the running spec" || warn "HF_HUB_OFFLINE=$envoff (first download run: rerun without FIRST_DOWNLOAD)"
kubectl -n llm get deploy mistral -o jsonpath='{.spec.template.spec.containers[0].args}' | grep -q auto-tool-choice && fail "native tool calling still enabled" || pass "native tool calling not enabled in vLLM"
kubectl -n llm logs "$pod" > "$WS/vllm-start.log" 2>&1
grep -q "Application startup complete" "$WS/vllm-start.log" && pass "log: Application startup complete" || fail "no startup line in log"
hf=$(grep -ciE 'huggingface\.co|resolve/main|Failed to resolve|MaxRetryError' "$WS/vllm-start.log")
if [ "$OFF" = 0 ]; then warn "first download run: Hugging Face access expected. Now rerun: bash workshop/setup/10-vllm.sh"
else [ "$hf" = 0 ] && pass "no Hugging Face access in the startup log ($(wc -l < "$WS/vllm-start.log") lines)" || { grep -iE 'huggingface\.co|resolve/main|Failed to resolve' "$WS/vllm-start.log" | head -3; fail "$hf Hugging Face lines in log"; }; fi
echo "  cache: $(kubectl -n llm exec "$pod" -- du -sh "/root/.cache/huggingface/hub/$MODEL_DIR" 2>/dev/null | cut -f1) in $MODEL_DIR"
out=$(kubectl -n llm exec -i "$pod" -- python3 - "$MODEL_ID" <<'PY'
import json, sys, time, urllib.request
model = sys.argv[1]; base = "http://mistral.llm.svc.cluster.local:8000/v1"
m = json.load(urllib.request.urlopen(base + "/models", timeout=10))
print("MODELS", ",".join(d["id"] for d in m["data"]))
body = {"model": model, "temperature": 0, "max_tokens": 80, "messages": [{"role": "user", "content": "Explain Kubernetes in one sentence."}]}
req = urllib.request.Request(base + "/chat/completions", data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
t = time.time(); r = json.load(urllib.request.urlopen(req, timeout=120))
print("ANSWER", r["choices"][0]["message"]["content"].strip().replace("\n", " "))
print("SECONDS %.1f" % (time.time() - t))
PY
)
echo "$out" | sed 's/^/  /'
echo "$out" | grep -q "^MODELS.*$MODEL_ID" && pass "/v1/models lists $MODEL_ID (called via cluster DNS)" || fail "/v1/models"
echo "$out" | grep -qE '^ANSWER .{20,}' && pass "chat completion returned" || fail "chat completion"
