#!/usr/bin/env bash
# Verify Open WebUI settings via the admin API, prove offline RAG, count the Virgoal chunks, clean up.
source "$(dirname "$0")/lib.sh"
URL="http://dgx-demo.test:18080"; KEYF="$SECRETS/admin-api-key"; HDR="$SECRETS/.auth-header"; FILES="$HOME/lgk-files"
[ -s "$KEYF" ] || fail "missing secrets/admin-api-key"
(umask 077; printf 'Authorization: Bearer %s\n' "$(tr -d '\r\n' < "$KEYF")" > "$HDR")
api(){ local p="$1"; shift; curl -sS --noproxy '*' -m 180 -H @"$HDR" "$@" "$URL$p"; }
JSON=(-H 'Content-Type: application/json')
me=$(api /api/v1/auths/); [ "$(jq -r .role <<<"$me" 2>/dev/null)" = admin ] && pass "API key works (role admin)" || fail "API key rejected: $(cut -c1-200 <<<"$me")"
oc=$(api /openai/config); echo "  openai: $(jq -c '{ENABLE_OPENAI_API, OPENAI_API_BASE_URLS, key_lengths:[.OPENAI_API_KEYS[]?|length]}' <<<"$oc")"
jq -e '.ENABLE_OPENAI_API==true and .OPENAI_API_BASE_URLS==["http://mistral.llm.svc.cluster.local:8000/v1"] and ([.OPENAI_API_KEYS[]?|length]|add // 0)==0' <<<"$oc" >/dev/null \
  && pass "connection: http://mistral.llm.svc.cluster.local:8000/v1, empty key" || fail "OpenAI connection settings"
[ "$(api /ollama/config | jq -r .ENABLE_OLLAMA_API)" = false ] && pass "Ollama API disabled" || fail "Ollama API not disabled"
ids=$(api /api/models | jq -r '.data[].id' | sort | tr '\n' ' ')
[ "$ids" = "$MODEL_ID " ] && pass "model list: only $MODEL_ID (no arena, no Ollama)" || fail "model list: $ids"
rc=$(api /api/v1/retrieval/config); echo "  retrieval: $(jq -c 'with_entries(select(.key|test("TOP_K$|HYBRID_SEARCH$|FULL_CONTEXT|BYPASS|CHUNK|SPLITTER")))' <<<"$rc")"
jq -e '.TOP_K==20 and .ENABLE_RAG_HYBRID_SEARCH==false and .RAG_FULL_CONTEXT==false and .BYPASS_EMBEDDING_AND_RETRIEVAL==false' <<<"$rc" >/dev/null \
  && pass "documents: Top K 20, hybrid off, full context off, bypass off" || fail "documents settings"
ec=$(api /api/v1/retrieval/embedding); jq -e '.RAG_EMBEDDING_MODEL|test("all-MiniLM-L6-v2")' <<<"$ec" >/dev/null && pass "default embedding model (MiniLM)" || fail "embedding model"
tc=$(api /api/v1/tasks/config)
jq -e --arg m "$MODEL_ID" '.TASK_MODEL_EXTERNAL==$m and ([.ENABLE_TITLE_GENERATION,.ENABLE_TAGS_GENERATION,.ENABLE_FOLLOW_UP_GENERATION,.ENABLE_AUTOCOMPLETE_GENERATION,.ENABLE_SEARCH_QUERY_GENERATION,.ENABLE_RETRIEVAL_QUERY_GENERATION]|all(.==false))' <<<"$tc" >/dev/null \
  && pass "task model is local Mistral; title, tags, follow-up, autocomplete, query generation off" || fail "task settings"
flag(){ api "$1" | jq -r --arg k "$2" '[.. | objects | select(has($k)) | .[$k]][0]'; }
fws=$(flag /api/v1/retrieval/config ENABLE_WEB_SEARCH); fim=$(flag /api/v1/images/config ENABLE_IMAGE_GENERATION); fci=$(flag /api/v1/configs/code_execution ENABLE_CODE_INTERPRETER)
adm=$(api /api/v1/auths/admin/config); fcs=$(jq -r .ENABLE_COMMUNITY_SHARING <<<"$adm"); fak=$(jq -r .ENABLE_API_KEYS <<<"$adm")
[ "$fws$fim$fci$fcs$fak" = "falsefalsefalsefalsetrue" ] && pass "web search, image generation, code interpreter, community sharing off; API keys on" || fail "feature flags: $fws $fim $fci $fcs $fak"
pc=$(api /api/v1/users/default/permissions | jq -c '.chat|{controls,params}')
jq -e '.controls==true and .params==true' <<<"$pc" >/dev/null && pass "users can open chat controls and change temperature" || fail "user permissions"
ans=$(api /api/chat/completions "${JSON[@]}" -d "$(jq -nc --arg m "$MODEL_ID" '{model:$m,stream:false,messages:[{role:"user",content:"Explain Kubernetes in one sentence."}]}')" | jq -r '.choices[0].message.content // empty')
[ -n "$ans" ] && { echo "  answer: $(tr '\n' ' ' <<<"$ans" | cut -c1-200)"; pass "chat through Open WebUI -> vLLM works"; } || fail "chat through Open WebUI"
for id in $(api /api/v1/knowledge/ | jq -r '.. | objects | select(.name? == "lgk-selftest") | .id' | sort -u); do api "/api/v1/knowledge/$id/delete" -X DELETE >/dev/null; done
kid=$(api /api/v1/knowledge/create "${JSON[@]}" -d '{"name":"lgk-selftest","description":"temporary test"}' | jq -r .id)
{ [ -n "$kid" ] && [ "$kid" != null ]; } || fail "knowledge create"
tf="$WS/selftest.md"; printf '# Self test\n\nThe secret test word for the box is BLUEBERRY-7.\n' > "$tf"; fids=()
for f in "$tf" "$FILES/virgoal-public.md" "$FILES/virgoal-projects-q3-2026.md" "$FILES/virgoal-finance-q3-2026.md"; do
  r=$(api "/api/v1/files/?process=true&process_in_background=false" -F "file=@$f;type=text/markdown")
  fid=$(jq -r .id <<<"$r" 2>/dev/null); { [ -n "$fid" ] && [ "$fid" != null ]; } || fail "upload $(basename "$f"): $(cut -c1-200 <<<"$r")"; fids+=("$fid")
  a=$(api "/api/v1/knowledge/$kid/file/add" "${JSON[@]}" -d "{\"file_id\":\"$fid\"}")
  jq -e .id <<<"$a" >/dev/null 2>&1 || fail "add $(basename "$f") to the test KB: $(cut -c1-200 <<<"$a")"
done
q=$(api /api/v1/retrieval/query/collection "${JSON[@]}" -d "$(jq -nc --arg k "$kid" '{collection_names:[$k],query:"What is the secret test word?",k:3}')")
jq -r '.documents[0][0] // empty' <<<"$q" | grep -q 'BLUEBERRY-7' && pass "retrieval returns the test chunk first (MiniLM, offline)" || fail "retrieval"
all=$(api /api/v1/retrieval/query/collection "${JSON[@]}" -d "$(jq -nc --arg k "$kid" '{collection_names:[$k],query:"Virgoal Glitch Cup",k:200}')")
virg=$(jq '[.metadatas[0][] | select((.name // .source // "") | test("virgoal"))] | length' <<<"$all"); echo "$virg" > "$WS/virgoal-chunk-count"
[ "$virg" -le 20 ] && pass "the 3 Virgoal files make $virg chunks (Top K 20 covers them)" || fail "$virg chunks: more than Top K 20"
api "/api/v1/knowledge/$kid/delete" -X DELETE >/dev/null; for fid in "${fids[@]}"; do api "/api/v1/files/$fid" -X DELETE >/dev/null; done
pass "test knowledge base and files deleted"
