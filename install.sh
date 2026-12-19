#!/usr/bin/env bash
# One-link installer for the fixed vpn-ui fork:
#
#   bash <(curl -Ls https://raw.githubusercontent.com/ghpmn40-svg/shadowword2/main/install.sh)
#
# Downloads this fork's deploy.sh and runs it against this fork's releases,
# so the installed binary includes the no-restart fix (creating/editing a
# user does not restart OpenVPN/Xray or disconnect subscriptions).
set -euo pipefail

REPO="ghpmn40-svg/shadowword2"
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

if command -v curl >/dev/null 2>&1; then
  curl -fsSL "https://raw.githubusercontent.com/$REPO/main/deploy.sh" -o "$TMP"
elif command -v wget >/dev/null 2>&1; then
  wget -qO "$TMP" "https://raw.githubusercontent.com/$REPO/main/deploy.sh"
else
  echo "need curl or wget" >&2
  exit 1
fi

VPN_UI_REPO="$REPO" bash "$TMP" "$@"

# --- shadowword2 speed tuning (applied at install, persistent) ---
apply_speed_tuning() {
  cat > /etc/sysctl.d/99-shadowword2-speed.conf <<'EOF'
net.ipv4.tcp_congestion_control = bbr
net.core.default_qdisc = fq
net.core.rmem_max = 67108864
net.core.wmem_max = 67108864
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.core.netdev_max_backlog = 32768
net.core.rps_sock_flow_entries = 32768
net.ipv4.tcp_rmem = 4096 131072 67108864
net.ipv4.tcp_wmem = 4096 65536 67108864
net.ipv4.udp_rmem_min = 16384
net.ipv4.udp_wmem_min = 16384
net.ipv4.udp_mem = 131072 174762 262144
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_notsent_lowat = 16384
EOF
  sysctl -p /etc/sysctl.d/99-shadowword2-speed.conf >/dev/null 2>&1 || true
  cat > /usr/local/bin/shadowword2-speed.sh <<'EOF'
#!/usr/bin/env bash
for q in /sys/class/net/*/queues/rx-*; do
  echo 3 > "$q/rps_cpus" 2>/dev/null || true
  echo 4096 > "$q/rps_flow_cnt" 2>/dev/null || true
done
for q in /sys/class/net/*/queues/tx-*; do
  echo 3 > "$q/xps_cpus" 2>/dev/null || true
done
for i in $(ls /sys/class/net | grep -vE '^(lo|tun|wg|docker|veth)'); do
  tc qdisc replace dev "$i" root fq 2>/dev/null || true
  ip link set "$i" txqueuelen 10000 2>/dev/null || true
done
exit 0
EOF
  chmod +x /usr/local/bin/shadowword2-speed.sh
  cat > /etc/systemd/system/shadowword2-speed.service <<'EOF'
[Unit]
Description=shadowword2 network speed tuning
After=network.target
[Service]
Type=oneshot
ExecStart=/usr/local/bin/shadowword2-speed.sh
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable --now shadowword2-speed.service >/dev/null 2>&1 || /usr/local/bin/shadowword2-speed.sh || true
  echo "speed tuning: applied (BBR, fq, large buffers, RPS/XPS)"
}
apply_speed_tuning || true
