#!/usr/bin/env bash
# Workshop runs Mistral only: scale Qwen and Ollama to 0 if they exist (PVCs kept), clear stale pods.
source "$(dirname "$0")/lib.sh"
for d in llm/qwen ui/ollama; do ns=${d%/*}; name=${d#*/}
  kubectl -n "$ns" get deploy "$name" >/dev/null 2>&1 && kubectl -n "$ns" scale deploy "$name" --replicas=0 >/dev/null && log "scaled $d to 0"
done
kubectl get pods -A --no-headers | awk '$4=="Unknown"{print $1" "$2}' | while read -r ns p; do
  kubectl -n "$ns" delete pod "$p" --force --grace-period=0 >/dev/null 2>&1 && log "force-deleted stale pod $ns/$p"; done
for i in $(seq 1 24); do left=$(kubectl get pods -A --no-headers 2>/dev/null | awk '($1=="llm"&&$2~/^qwen-/)||($1=="ui"&&$2~/^ollama-/)||$4=="Unknown"' | wc -l); [ "$left" = 0 ] && break; sleep 5; done
[ "$left" = 0 ] && pass "no Qwen, no Ollama, no stale pods" || { kubectl get pods -A | grep -E 'qwen|ollama|Unknown'; fail "pods still present"; }
n=$(nvidia-smi --query-compute-apps=process_name --format=csv,noheader | grep -c VLLM)
[ "$n" -le 1 ] && pass "$n vLLM engine(s) on the GPU (0 is expected before Phase 2)" || fail "$n vLLM engines on the GPU"
