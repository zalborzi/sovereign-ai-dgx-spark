#!/usr/bin/env bash
# Virgoal workshop content exactly as in ~/lgk-files/facilitator-sheet.md. Safe to rerun.
source "$(dirname "$0")/lib.sh"
URL="http://dgx-demo.test:18080"; FILES="$HOME/lgk-files"; HDR="$SECRETS/.auth-header"; PWF="$SECRETS/student-passwords.env"; TOPK=20
[ -s "$SECRETS/admin-api-key" ] || fail "missing secrets/admin-api-key"
[ -s "$PWF" ] || fail "missing $PWF"
(umask 077; printf 'Authorization: Bearer %s\n' "$(tr -d '\r\n' < "$SECRETS/admin-api-key")" > "$HDR")
api(){ local p="$1"; shift; curl -sS --noproxy '*' -m 300 -H @"$HDR" "$@" "$URL$p"; }
J=(-H 'Content-Type: application/json')
arr(){ jq -c 'if type=="array" then . else (.items // .users // .data // []) end'; }
api /api/v1/retrieval/config/update "${J[@]}" -d "{\"TOP_K\":$TOPK}" >/dev/null
[ "$(api /api/v1/retrieval/config | jq .TOP_K)" = "$TOPK" ] && pass "Top K $TOPK" || fail "Top K"
mc=$(api /api/v1/configs/models)
api /api/v1/configs/models "${J[@]}" -d "$(jq -c '.MODEL_ORDER_LIST //= [] | .DEFAULT_MODEL_PARAMS = ((.DEFAULT_MODEL_PARAMS // {}) + {function_calling:"legacy"})' <<<"$mc")" >/dev/null
[ "$(api /api/v1/configs/models | jq -r .DEFAULT_MODEL_PARAMS.function_calling)" = legacy ] && pass "default function calling: Legacy for every model" || fail "default model params"
chmod 600 "$PWF"; source "$PWF"
declare -A PW=([intern]=$INTERN [projects]=$PROJECTS [finance]=$FINANCE [ceo]=$CEO) NAME=([intern]=Intern [projects]=Projects [finance]=Finance [ceo]=CEO) UID_ GID_ KID_
for a in intern projects finance ceo; do e="$a@virgoal.test"
  if ! api /api/v1/users/all | arr | jq -e --arg e "$e" 'any(.[]; .email==$e)' >/dev/null; then
    r=$(api /api/v1/auths/add "${J[@]}" -d "$(jq -nc --arg n "${NAME[$a]}" --arg e "$e" --arg p "${PW[$a]}" '{name:$n,email:$e,password:$p,role:"user"}')")
    jq -e '.token // .id' <<<"$r" >/dev/null 2>&1 || fail "create $e: $(jq -c '.detail // .' <<<"$r" 2>/dev/null | cut -c1-150)"; log "created account $e"
  fi
  row=$(api /api/v1/users/all | arr | jq -c --arg e "$e" '.[] | select(.email==$e)'); UID_[$a]=$(jq -r .id <<<"$row")
  [ "$(jq -r .role <<<"$row")" = user ] && [ "$(jq -r .name <<<"$row")" = "${NAME[$a]}" ] && pass "account $e (${NAME[$a]}, role user)" || fail "account $e: $(jq -c '{name,role}' <<<"$row")"
done
for g in Projects:projects Finance:finance Executives:ceo; do n=${g%%:*}; mbr=${g#*:}
  gid=$(api /api/v1/groups/ | arr | jq -r --arg n "$n" '[.[] | select(.name==$n) | .id][0] // empty')
  [ -n "$gid" ] || { gid=$(api /api/v1/groups/create "${J[@]}" -d "$(jq -nc --arg n "$n" '{name:$n,description:("Virgoal "+$n+" group")}')" | jq -r '.id // empty'); [ -n "$gid" ] || fail "create group $n"; log "created group $n"; }
  api "/api/v1/groups/id/$gid/users/add" "${J[@]}" -d "$(jq -nc --arg u "${UID_[$mbr]}" '{user_ids:[$u]}')" >/dev/null; GID_[$n]=$gid
done
for a in intern projects finance ceo; do
  ug=$(api "/api/v1/users/${UID_[$a]}/groups" | arr | jq -r '[.[].name] | sort | join(",")')
  want=$(case $a in intern) echo "";; projects) echo Projects;; finance) echo Finance;; ceo) echo Executives;; esac)
  [ "$ug" = "$want" ] && pass "groups of $a: ${ug:-none}" || fail "groups of $a: [$ug], expected [$want]"
done
PUB='[{"principal_type":"user","principal_id":"*","permission":"read"}]'
g1(){ jq -nc --arg a "$1" '[{principal_type:"group",principal_id:$a,permission:"read"}]'; }
g2(){ jq -nc --arg a "$1" --arg b "$2" '[{principal_type:"group",principal_id:$a,permission:"read"},{principal_type:"group",principal_id:$b,permission:"read"}]'; }
KB(){ local name="$1" file="$2" grants="$3" kid r fid a
  kid=$(api /api/v1/knowledge/ | arr | jq -r --arg n "$name" '[.[] | select(.name==$n) | .id][0] // empty')
  if [ -z "$kid" ]; then kid=$(api /api/v1/knowledge/create "${J[@]}" -d "$(jq -nc --arg n "$name" --argjson g "$grants" '{name:$n,description:("Workshop knowledge: "+$n),access_grants:$g}')" | jq -r '.id // empty')
    [ -n "$kid" ] || fail "create knowledge $name"; log "created knowledge $name"; fi
  api "/api/v1/knowledge/$kid/access/update" "${J[@]}" -d "$(jq -nc --argjson g "$grants" '{access_grants:$g}')" >/dev/null
  if ! api "/api/v1/knowledge/$kid/files" | grep -qF "\"$file\""; then
    r=$(api "/api/v1/files/?process=true&process_in_background=false" -F "file=@$FILES/$file;type=text/markdown"); fid=$(jq -r '.id // empty' <<<"$r" 2>/dev/null)
    [ -n "$fid" ] || fail "upload $file: $(cut -c1-150 <<<"$r")"
    a=$(api "/api/v1/knowledge/$kid/file/add" "${J[@]}" -d "{\"file_id\":\"$fid\"}"); jq -e .id <<<"$a" >/dev/null 2>&1 || fail "add $file to $name: $(cut -c1-150 <<<"$a")"
    log "indexed $file into $name"; fi
  KID_[$name]=$kid; pass "knowledge $name <- $file, grants: $(jq -c '[.[] | .principal_type+":"+.principal_id]' <<<"$grants")"
}
KB "Virgoal Public" virgoal-public.md "$PUB"
KB "Virgoal Projects" virgoal-projects-q3-2026.md "$(g2 "${GID_[Projects]}" "${GID_[Executives]}")"
KB "Virgoal Finance" virgoal-finance-q3-2026.md "$(g2 "${GID_[Finance]}" "${GID_[Executives]}")"
prompt(){ python3 -I - "$FILES/facilitator-sheet.md" "$1" <<'PY'
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"^### " + re.escape(sys.argv[2]) + r"\s*\n+```text\n(.*?)\n```", t, re.S | re.M)
sys.stdout.write(m.group(1) if m else "")
PY
}
ki(){ local out="[]" n; for n in "$@"; do out=$(jq -c --arg id "${KID_[$n]}" --arg n "$n" '. + [{id:$id,name:$n,type:"collection"}]' <<<"$out"); done; echo "$out"; }
mk(){ jq -nc --arg id "$1" --arg base "$MODEL_ID" --arg n "$2" --argjson g "$3" --argjson k "$4" --arg s "$5" --arg d "$6" \
  '{id:$id, base_model_id:$base, name:$n, is_active:true, access_grants:$g,
    meta:{description:$d, knowledge:$k, capabilities:{citations:true, builtin_tools:false, web_search:false, image_generation:false, code_interpreter:false, file_upload:false, vision:false}},
    params:{system:$s, temperature:0, function_calling:"legacy"}}'; }
upsert_model(){ local body="$1" id q r got; id=$(jq -r .id <<<"$body"); q=$(jq -rn --arg x "$id" '$x|@uri')
  if [ "$(api "/api/v1/models/model?id=$q" | jq -r '.id // empty' 2>/dev/null)" = "$id" ]; then api /api/v1/models/model/update "${J[@]}" -d "$body" >/dev/null
  else r=$(api /api/v1/models/create "${J[@]}" -d "$body"); jq -e .id <<<"$r" >/dev/null 2>&1 || fail "create model $id: $(cut -c1-200 <<<"$r")"; log "created model $id"; fi
  api /api/v1/models/model/access/update "${J[@]}" -d "$(jq -c '{id, name, access_grants}' <<<"$body")" >/dev/null
  got=$(api "/api/v1/models/model?id=$q")
  echo "  $id: $(jq -c '{name, temp: .params.temperature, fc: .params.function_calling, max_tokens: .params.max_tokens, knowledge: [.meta.knowledge[]?.name], grants: [.access_grants[]? | .principal_type+":"+.principal_id]}' <<<"$got")"
  [ "$(jq -r '.params.system // ""' <<<"$got")" = "$(jq -r '.params.system // ""' <<<"$body")" ] || fail "$id system prompt not stored exactly"
}
base=$(jq -nc --arg id "$MODEL_ID" --argjson g "$PUB" '{id:$id, base_model_id:null, name:$id, is_active:true, access_grants:$g,
  meta:{description:"Local Mistral 7B on this box. No documents.", capabilities:{citations:true, builtin_tools:false}}, params:{function_calling:"legacy", max_tokens:150}}')
upsert_model "$base"; pass "plain model public, Legacy, max_tokens 150"
P_V=$(prompt "Virgoal Assistant"); P_P=$(prompt "Projects Assistant"); P_F=$(prompt "Finance Assistant"); P_C=$(prompt "CEO Assistant")
for p in "$P_V" "$P_P" "$P_F" "$P_C"; do [ -n "$p" ] || fail "a system prompt was not found in facilitator-sheet.md"; done
upsert_model "$(mk virgoal-assistant "Virgoal Assistant" "$PUB" "$(ki "Virgoal Public")" "$P_V" "Public assistant of Virgoal Cloud")"
upsert_model "$(mk projects-assistant "Projects Assistant" "$(g1 "${GID_[Projects]}")" "$(ki "Virgoal Public" "Virgoal Projects")" "$P_P" "For the Projects team")"
upsert_model "$(mk finance-assistant "Finance Assistant" "$(g1 "${GID_[Finance]}")" "$(ki "Virgoal Public" "Virgoal Finance")" "$P_F" "For the Finance team")"
upsert_model "$(mk ceo-assistant "CEO Assistant" "$(g1 "${GID_[Executives]}")" "$(ki "Virgoal Public" "Virgoal Projects" "Virgoal Finance")" "$P_C" "For the CEO")"
pass "4 assistants: system prompts exactly as in the sheet, temperature 0, Legacy, citations on"
declare -A AM=([intern]=virgoal-assistant [projects]=projects-assistant [finance]=finance-assistant [ceo]=ceo-assistant)
for a in intern projects finance ceo; do
  tok=$(curl -sS --noproxy '*' -m 30 "${J[@]}" -d "$(jq -nc --arg e "$a@virgoal.test" --arg p "${PW[$a]}" '{email:$e,password:$p}')" "$URL/api/v1/auths/signin" | jq -r '.token // empty')
  [ -n "$tok" ] || fail "sign-in $a@virgoal.test"
  ua(){ curl -sS --noproxy '*' -m 30 -H @<(printf 'Authorization: Bearer %s\n' "$tok") "$@"; }
  cur=$(ua "$URL/api/v1/users/user/settings"); case "$cur" in ""|null) cur='{}';; esac
  ua "${J[@]}" -d "$(jq -c --arg m "${AM[$a]}" '.ui = ((.ui // {}) + {models:[$m]})' <<<"$cur")" "$URL/api/v1/users/user/settings/update" >/dev/null
  got=$(ua "$URL/api/v1/users/user/settings" | jq -r '.ui.models[0] // empty')
  [ "$got" = "${AM[$a]}" ] && pass "$a default model: $got" || fail "$a default model: $got"
done
ac=$(api /api/v1/auths/admin/config)
[ "$(jq -r .ENABLE_SIGNUP <<<"$ac")" = false ] || api /api/v1/auths/admin/config "${J[@]}" -d "$(jq -c '.ENABLE_SIGNUP=false' <<<"$ac")" >/dev/null
[ "$(api /api/v1/auths/admin/config | jq -r .ENABLE_SIGNUP)" = false ] && pass "signups disabled" || fail "signups still enabled"
