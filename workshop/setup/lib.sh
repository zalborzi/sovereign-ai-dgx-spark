# Shared helpers for the workshop setup scripts.
set -uo pipefail
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WS="$HOME/lgk-workshop"; SECRETS="$WS/secrets"; LOGFILE="$WS/SETUP-LOG.md"
source "$REPO/workshop/versions.env"
mkdir -p "$SECRETS"; chmod 700 "$WS" "$SECRETS"
[ -f "$LOGFILE" ] || printf '# LGK workshop setup log\n\n' > "$LOGFILE"
log(){ printf -- '- %s `%s` %s\n' "$(date '+%F %T')" "$(basename "$0")" "$*" >> "$LOGFILE"; }
pass(){ echo "PASS  $*"; log "PASS $*"; }
warn(){ echo "WARN  $*"; log "WARN $*"; }
fail(){ echo "FAIL  $*"; log "FAIL $*"; exit 1; }
need_sudo(){ sudo -n true 2>/dev/null || { echo "Run: sudo -v   then rerun $0"; exit 2; }; }
