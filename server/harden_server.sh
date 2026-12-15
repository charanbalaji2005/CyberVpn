#!/usr/bin/env bash
# =============================================================================
# CyberVPN — tighten a WireGuard server that already works. Run ON THE VPS:
#   sudo bash harden_server.sh              # apply (safe to run again)
#   sudo bash harden_server.sh --undo       # remove the traffic rules
#
# It does not touch keys, peers, wg0.conf or SSH settings:
#   1. Phones on the VPN reach the internet, but not each other, not the cloud
#      provider's internal addresses (which can hand out VM credentials), and
#      not other machines on the VM's private network.
#   2. /etc/wireguard is readable by root only.
#   3. Security updates install by themselves.
#   4. Reports SSH settings that deserve attention, without changing them.
# =============================================================================
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root (sudo)." >&2; exit 1; }
WG_IF="${WG_IF:-wg0}"
UNIT=/etc/systemd/system/cybervpn-guard.service
GUARD=/usr/local/sbin/cybervpn-guard

if [[ "${1:-}" == "--undo" ]]; then
  systemctl disable --now cybervpn-guard 2>/dev/null || true
  rm -f "$UNIT" "$GUARD"
  systemctl daemon-reload
  echo "Traffic rules removed."
  exit 0
fi
command -v apt-get >/dev/null || { echo "Only Ubuntu and Debian are supported." >&2; exit 1; }
ip link show "$WG_IF" >/dev/null 2>&1 || { echo "$WG_IF is not up." >&2; exit 1; }

echo "[1/4] Limiting what VPN clients can reach…"
# The mangle table runs before the ACCEPT rules wg-quick puts in FORWARD, so
# these drops hold whatever order things start in.
cat > "$GUARD" <<SCRIPT
#!/bin/sh
set -e
T="iptables -w -t mangle"
\$T -D FORWARD -i $WG_IF -j CYBERVPN-GUARD 2>/dev/null || true
\$T -F CYBERVPN-GUARD 2>/dev/null || true
\$T -X CYBERVPN-GUARD 2>/dev/null || true
[ "\$1" = stop ] && exit 0
\$T -N CYBERVPN-GUARD
\$T -A CYBERVPN-GUARD -o $WG_IF -j DROP
# 168.63.129.16 is Azure's internal platform address.
for net in 169.254.0.0/16 168.63.129.16 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10; do
  \$T -A CYBERVPN-GUARD -d "\$net" -j DROP
done
\$T -I FORWARD 1 -i $WG_IF -j CYBERVPN-GUARD
SCRIPT
chmod 755 "$GUARD"
cat > "$UNIT" <<UNITFILE
[Unit]
Description=CyberVPN client traffic limits
After=netfilter-persistent.service
Before=wg-quick@$WG_IF.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$GUARD start
ExecStop=$GUARD stop

[Install]
WantedBy=multi-user.target
UNITFILE
systemctl daemon-reload
systemctl enable -q cybervpn-guard
systemctl restart cybervpn-guard

echo "[2/4] Protecting key files…"
chmod 700 /etc/wireguard
find /etc/wireguard -type f -exec chmod 600 {} +

echo "[3/4] Turning on automatic security updates…"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q >/dev/null
apt-get install -y -q unattended-upgrades >/dev/null
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'APT'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT

echo "[4/4] Checking SSH…"
ssh_config="$(sshd -T 2>/dev/null || true)"
warned=0
if grep -qi '^passwordauthentication yes' <<<"$ssh_config"; then
  echo "  ! SSH accepts passwords. Once you are sure key login works, set"
  echo "    'PasswordAuthentication no' in /etc/ssh/sshd_config.d/ and reload ssh."
  warned=1
fi
if grep -qi '^permitrootlogin yes' <<<"$ssh_config"; then
  echo "  ! SSH lets root log in directly. Set 'PermitRootLogin no'."
  warned=1
fi
[[ -n "$ssh_config" ]] || { echo "  ! Could not read the SSH settings."; warned=1; }
[[ $warned == 1 ]] || echo "  OK: key login only."
clients="$(find /etc/wireguard -maxdepth 1 -name 'client*.conf')"
if [[ -n "$clients" ]]; then
  echo
  echo "These files hold phones' private keys. Delete each one after importing it:"
  echo "$clients"
fi
echo
echo "Done. To undo the traffic rules: sudo bash harden_server.sh --undo"
