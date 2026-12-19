#!/usr/bin/env bash
# One-command update from the original vpn-ui to the fixed shadowword2 build:
#
#   bash <(curl -Ls https://raw.githubusercontent.com/ghpmn40-svg/shadowword2/main/update.sh)
#
# Backs up the current binary + database, swaps in the latest shadowword
# release, and restarts only the panel process. OpenVPN tunnels stay
# connected (the new panel adopts the running daemons); Xray is restarted
# once so its routing config is regenerated with the fix, which pauses
# traffic for a few seconds but does not disconnect OpenVPN users.
set -euo pipefail

REPO="ghpmn40-svg/shadowword2"
DEST="/opt/vpn-ui/vpn-ui-amd64"
[ "$(id -u)" = "0" ] || { echo "run as root" >&2; exit 1; }
[ -x "$DEST" ] || { echo "vpn-ui not found at $DEST" >&2; exit 1; }

TS="$(date +%Y%m%d-%H%M%S)"
BACKUP="/root/vpn-ui-backups/update-$TS"
mkdir -p "$BACKUP"
cp -a "$DEST" "$BACKUP/vpn-ui-amd64.prev"
if [ -f /opt/vpn-ui/vpn-ui.db ]; then
  python3 - "$BACKUP" <<'PY' || cp -a /opt/vpn-ui/vpn-ui.db "$BACKUP/vpn-ui.db"
import sqlite3, sys
src = sqlite3.connect('/opt/vpn-ui/vpn-ui.db')
dst = sqlite3.connect(sys.argv[1] + '/vpn-ui.db')
src.backup(dst); dst.close(); src.close()
PY
fi
echo "backup: $BACKUP"

echo "downloading latest shadowword2 release..."
curl -fL --retry 3 -o "$DEST.new" \
  "https://github.com/$REPO/releases/latest/download/vpn-ui-amd64"
chmod +x "$DEST.new"

# Keep tunnels alive across the panel swap.
mkdir -p /etc/systemd/system/vpn-ui.service.d
printf '[Service]\nKillMode=process\n' > /etc/systemd/system/vpn-ui.service.d/killmode.conf
systemctl daemon-reload

OLD_PANEL="$(systemctl show vpn-ui -p MainPID --value || true)"
mv "$DEST.new" "$DEST"
"$DEST" install-menu >/dev/null 2>&1 || true
if [ -n "${OLD_PANEL:-}" ] && [ "$OLD_PANEL" != "0" ]; then
  kill -9 "$OLD_PANEL" || true
else
  systemctl restart vpn-ui || true
fi
sleep 8
systemctl is-active vpn-ui >/dev/null && echo "panel: active (pid $(systemctl show vpn-ui -p MainPID --value))"

# One Xray restart so the regenerated config carries the routing fix.
XRAY_PID="$(pgrep -f xray-linux-amd64 | head -1 || true)"
if [ -n "${XRAY_PID:-}" ]; then
  kill "$XRAY_PID" || true
  for _ in $(seq 1 15); do
    sleep 2
    NEW_XRAY="$(pgrep -f xray-linux-amd64 | head -1 || true)"
    if [ -n "${NEW_XRAY:-}" ] && [ "$NEW_XRAY" != "$XRAY_PID" ]; then
      echo "xray: restarted once (pid $NEW_XRAY), OpenVPN untouched"
      break
    fi
  done
fi
echo "done: updated to shadowword2 fixed build. Creating a user now restarts nothing and new users get traffic automatically."

# --- shadowword2 speed tuning (applied at update, persistent) ---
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
