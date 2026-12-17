#!/usr/bin/env bash
# Stable node IP on a dummy interface, plus a fallback default route (metric 65000),
# created at boot before k3s. A real network always wins; with no network k3s keeps working.
source "$(dirname "$0")/lib.sh"; need_sudo
UNIT=/etc/systemd/system/k3s-offline-net.service
DROPIN=/etc/systemd/system/k3s.service.d/10-offline-net.conf
if [ -f "$UNIT" ]; then log "kept existing $UNIT"; else
cat <<UNITEOF | sudo tee "$UNIT" >/dev/null
[Unit]
Description=Offline network interface for k3s
Before=k3s.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'ip link show ${DUMMY_IF} >/dev/null 2>&1 || ip link add ${DUMMY_IF} type dummy; ip addr replace ${NODE_IP}/24 dev ${DUMMY_IF}; ip link set ${DUMMY_IF} up; ip route add default dev ${DUMMY_IF} metric 65000 2>/dev/null || true'

[Install]
WantedBy=multi-user.target
UNITEOF
log "wrote $UNIT"; fi
if ! systemctl cat k3s 2>/dev/null | grep -q 'Requires=k3s-offline-net.service'; then
  sudo mkdir -p "$(dirname "$DROPIN")"
  printf '[Unit]\nRequires=k3s-offline-net.service\nAfter=k3s-offline-net.service\n' | sudo tee "$DROPIN" >/dev/null; log "wrote $DROPIN"
fi
sudo systemctl daemon-reload; sudo systemctl enable --now k3s-offline-net.service >/dev/null 2>&1
ip -4 addr show dev "$DUMMY_IF" 2>/dev/null | grep -q "$NODE_IP/" && pass "$DUMMY_IF has $NODE_IP" || fail "$DUMMY_IF missing $NODE_IP"
ip route show default | grep -q "dev $DUMMY_IF.*metric 65000" && pass "fallback default route via $DUMMY_IF, metric 65000" || fail "fallback route missing"
systemctl is-enabled -q k3s-offline-net.service && pass "k3s-offline-net enabled at boot" || fail "k3s-offline-net not enabled"
