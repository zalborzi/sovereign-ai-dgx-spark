#!/usr/bin/env bash
# Tools used by the scripts, and exactly one dgx-demo.test entry.
source "$(dirname "$0")/lib.sh"; need_sudo
missing=(); for p in wmctrl xdotool socat jq nvtop; do command -v "$p" >/dev/null || missing+=("$p"); done
if [ ${#missing[@]} -gt 0 ]; then
  sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}" >/dev/null && log "installed ${missing[*]}"
fi
for p in socat nvtop jq; do command -v "$p" >/dev/null && pass "$p present" || fail "$p missing"; done
if [ "$(grep -c 'dgx-demo\.test' /etc/hosts)" != 1 ] || ! grep -qE '^127\.0\.0\.1[[:space:]]+dgx-demo\.test$' /etc/hosts; then
  sudo cp -a /etc/hosts /etc/hosts.bak.lgk; sudo sed -i '/dgx-demo\.test/d' /etc/hosts
  echo '127.0.0.1 dgx-demo.test' | sudo tee -a /etc/hosts >/dev/null; log "normalized dgx-demo.test in /etc/hosts"
fi
getent hosts dgx-demo.test | grep -q '^127\.0\.0\.1 ' && pass "dgx-demo.test -> 127.0.0.1 (one entry)" || fail "dgx-demo.test entry"
