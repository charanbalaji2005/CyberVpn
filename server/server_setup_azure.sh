#!/usr/bin/env bash
# =============================================================================
# CyberVPN — WireGuard SERVER setup for a Microsoft Azure Linux VM.
# Run ON THE VM, as root.
#
#   sudo ./server_setup_azure.sh             # install / repair
#   sudo ./server_setup_azure.sh --check     # read-only health check
#   sudo ./server_setup_azure.sh --uninstall
#
# Works on Ubuntu 22.04 / 24.04 LTS (recommended) and Debian 12 on Azure VMs
# (e.g. Standard_B1s, Standard_B2pts_v2 ARM, Standard_B2ats_v2 AMD). RHEL /
# Alma / Rocky images using firewalld are also supported best-effort.
#
# Azure specifics handled by this script:
#   1. Azure VM images may use UFW (if enabled), nftables/iptables, or
#      predictable NIC names (e.g. eth0 or Accelerated Networking enP*).
#      We auto-detect the default WAN interface, insert INPUT/FORWARD/NAT
#      rules ahead of any REJECT/DROP rules, and update UFW if active.
#   2. Azure SDN / VXLAN encapsulation and mobile cellular paths can drop
#      full-size 1500-byte packets, so we pin MTU = 1420 and clamp TCP MSS.
#   3. Azure filters inbound traffic BEFORE it reaches the VM via the
#      Network Security Group (NSG). You must still add an inbound NSG rule
#      for UDP 51820 (see docs/AZURE_CLOUD.md).
#   4. Writes /etc/wireguard/cybervpn.env so generate_server_config.sh works
#      identically across both Oracle Cloud and Azure VMs.
#
# Env overrides: WG_IF=wg0 WG_PORT=51820 WG_ADDR=10.8.0.1/24 WG_NET=10.8.0.0/24
#                WG_MTU=1420 DNS=1.1.1.1 SERVER_ENDPOINT=<public ip/host>
# =============================================================================
set -euo pipefail

MODE="install"
case "${1:-}" in
  --check) MODE="check" ;;
  --uninstall) MODE="uninstall" ;;
  ""|--install) ;;
  -h|--help) sed -n '2,32p' "$0"; exit 0 ;;
  *) echo "Unknown option: $1 (use --check, --uninstall or no argument)"; exit 2 ;;
esac

[[ $EUID -eq 0 ]] || { echo "Run as root (sudo)."; exit 1; }

WG_IF="${WG_IF:-wg0}"
WG_PORT="${WG_PORT:-51820}"
WG_ADDR="${WG_ADDR:-10.8.0.1/24}"
WG_NET="${WG_NET:-10.8.0.0/24}"
WG_MTU="${WG_MTU:-1420}"
DNS="${DNS:-1.1.1.1}"
CONF="/etc/wireguard/${WG_IF}.conf"
ENVFILE="/etc/wireguard/cybervpn.env"
TAG="cybervpn"

ok()   { printf '  \033[32m✔\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m✘\033[0m %s\n' "$*"; }
note() { printf '  \033[33m•\033[0m %s\n' "$*"; }

# ---------------------------------------------------------------- detect ----
. /etc/os-release
DISTRO="${ID:-unknown}"
case "$DISTRO" in
  ubuntu|debian) FAMILY="deb" ;;
  rhel|centos|rocky|almalinux) FAMILY="rpm" ;;
  *) echo "Unsupported image: ${PRETTY_NAME:-$DISTRO}. Use Ubuntu 22.04/24.04 LTS."; exit 1 ;;
esac

WAN_IF="$(ip -4 route show default 2>/dev/null | awk '/default/ {print $5; exit}')"
[[ -n "$WAN_IF" ]] || { echo "Could not detect the WAN interface."; exit 1; }

on_azure="no"
if curl -s --max-time 2 -H "Metadata: true" \
     "http://169.254.169.254/metadata/instance?api-version=2021-02-01" >/dev/null 2>&1; then
  on_azure="yes"
fi

USE_FIREWALLD="no"
if [[ "$FAMILY" == "rpm" ]] && systemctl is-active --quiet firewalld 2>/dev/null; then
  USE_FIREWALLD="yes"
fi

public_ip() {
  local ip=""
  if [[ "$on_azure" == "yes" ]]; then
    ip="$(curl -s --max-time 2 -H "Metadata: true" \
      "http://169.254.169.254/metadata/instance/network/interface/0/ipv4/ipAddress/0/publicIpAddress?api-version=2021-02-01&format=text" \
      2>/dev/null | tr -d '[:space:]')" || true
    [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && { echo "$ip"; return; }
  fi
  for u in https://api.ipify.org https://ipv4.icanhazip.com https://ifconfig.me/ip; do
    ip="$(curl -4 -s --max-time 5 "$u" 2>/dev/null | tr -d '[:space:]')" || true
    [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && { echo "$ip"; return; }
  done
}

input_rule() { iptables "$1" INPUT -p udp --dport "$WG_PORT" -m comment --comment "$TAG" -j ACCEPT; }

save_iptables() {
  if command -v netfilter-persistent >/dev/null 2>&1; then
    netfilter-persistent save >/dev/null 2>&1 && return 0
  fi
  mkdir -p /etc/iptables
  iptables-save > /etc/iptables/rules.v4
}

# ----------------------------------------------------------------- check ----
do_check() {
  local fail=0
  echo "CyberVPN · Azure server check"
  echo "  Image: ${PRETTY_NAME:-$DISTRO}  ($(uname -m))   WAN: $WAN_IF   Azure IMDS: $on_azure"
  if command -v wg >/dev/null; then ok "wireguard-tools installed"; else bad "wireguard-tools missing"; fail=1; fi
  if [[ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null)" == "1" ]]; then ok "IPv4 forwarding on"; else bad "IPv4 forwarding off"; fail=1; fi
  if systemctl is-active --quiet "wg-quick@${WG_IF}"; then ok "wg-quick@${WG_IF} running"; else bad "wg-quick@${WG_IF} not running"; fail=1; fi
  if ip link show "$WG_IF" >/dev/null 2>&1; then
    local mtu; mtu="$(cat "/sys/class/net/$WG_IF/mtu" 2>/dev/null || echo ?)"
    if [[ "$mtu" -le 1420 ]] 2>/dev/null; then ok "tunnel MTU $mtu"; else bad "tunnel MTU $mtu (expect ≤1420)"; fail=1; fi
  fi
  if [[ "$USE_FIREWALLD" == "yes" ]]; then
    if firewall-cmd --query-port="${WG_PORT}/udp" >/dev/null 2>&1; then ok "firewalld allows ${WG_PORT}/udp"; else bad "firewalld blocks ${WG_PORT}/udp"; fail=1; fi
  else
    local pos_acc pos_rej
    pos_acc="$(iptables -L INPUT --line-numbers -n | awk -v p="dpt:${WG_PORT}" '$2=="ACCEPT" && $0 ~ p {print $1; exit}')"
    pos_rej="$(iptables -L INPUT --line-numbers -n | awk '$2=="REJECT"||$2=="DROP" {print $1; exit}')"
    if [[ -n "$pos_acc" && ( -z "$pos_rej" || "$pos_acc" -lt "$pos_rej" ) ]]; then
      ok "iptables accepts ${WG_PORT}/udp (rule #$pos_acc)"
    else
      bad "iptables INPUT does not accept ${WG_PORT}/udp ahead of REJECT/DROP"; fail=1
    fi
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
      if ufw status 2>/dev/null | grep -qE "${WG_PORT}/udp.*ALLOW"; then
        ok "ufw allows ${WG_PORT}/udp"
      else
        bad "ufw is active and does not allow ${WG_PORT}/udp"; fail=1
      fi
    fi
    if iptables -C FORWARD -i "$WG_IF" -j ACCEPT 2>/dev/null; then ok "FORWARD allows $WG_IF"; else bad "FORWARD rule for $WG_IF missing"; fail=1; fi
    if iptables -t nat -C POSTROUTING -s "$WG_NET" -o "$WAN_IF" -j MASQUERADE 2>/dev/null; then
      ok "NAT MASQUERADE active on $WAN_IF"
    else
      bad "NAT MASQUERADE rule missing on $WAN_IF"; fail=1
    fi
  fi
  local peers; peers="$(wg show "$WG_IF" peers 2>/dev/null | wc -l || echo 0)"
  note "peers configured: $peers"
  echo
  echo "  Can't be checked from inside the VM: your Azure Network Security Group (NSG)"
  echo "  must allow inbound UDP ${WG_PORT} from Any (see docs/AZURE_CLOUD.md)."
  return $fail
}

# ------------------------------------------------------------- uninstall ----
do_uninstall() {
  echo "Removing CyberVPN WireGuard server ($WG_IF)…"
  systemctl disable --now "wg-quick@${WG_IF}" 2>/dev/null || true
  if [[ "$USE_FIREWALLD" == "yes" ]]; then
    firewall-cmd --permanent --remove-port="${WG_PORT}/udp" >/dev/null 2>&1 || true
    firewall-cmd --permanent --zone=trusted --remove-interface="$WG_IF" >/dev/null 2>&1 || true
    firewall-cmd --permanent --delete-policy="$TAG-out" >/dev/null 2>&1 || true
    firewall-cmd --reload >/dev/null 2>&1 || true
  else
    while input_rule -D 2>/dev/null; do :; done
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
      ufw delete allow "${WG_PORT}/udp" >/dev/null 2>&1 || true
      ufw route delete allow in on "$WG_IF" out on "$WAN_IF" >/dev/null 2>&1 || true
      ufw route delete allow in on "$WAN_IF" out on "$WG_IF" >/dev/null 2>&1 || true
    fi
    save_iptables
  fi
  rm -f /etc/sysctl.d/99-cybervpn.conf && sysctl --system >/dev/null || true
  if [[ -f "$CONF" ]]; then mv "$CONF" "${CONF}.removed.$(date +%s)"; fi
  echo "Done. Keys kept in /etc/wireguard (delete them yourself if you want)."
  echo "Also remove the UDP ${WG_PORT} inbound rule from your Azure NSG."
}

# --------------------------------------------------------------- install ----
do_install() {
  echo "CyberVPN · Microsoft Azure WireGuard server"
  echo "  Image: ${PRETTY_NAME:-$DISTRO} ($(uname -m))  WAN: $WAN_IF  Port: ${WG_PORT}/udp  MTU: $WG_MTU"
  [[ "$on_azure" == "yes" ]] || note "Azure IMDS not reachable — continuing anyway."

  echo "[1/7] Installing packages…"
  if [[ "$FAMILY" == "deb" ]]; then
    export DEBIAN_FRONTEND=noninteractive
    echo iptables-persistent iptables-persistent/autosave_v4 boolean false | debconf-set-selections
    echo iptables-persistent iptables-persistent/autosave_v6 boolean false | debconf-set-selections
    apt-get update -y
    apt-get install -y wireguard wireguard-tools iptables iptables-persistent qrencode curl
  else
    local major="${VERSION_ID%%.*}"
    dnf install -y epel-release || true
    dnf install -y wireguard-tools qrencode curl iptables
  fi
  modprobe wireguard 2>/dev/null || true

  echo "[2/7] Enabling IP forwarding…"
  cat > /etc/sysctl.d/99-cybervpn.conf <<SYSCTL
net.ipv4.ip_forward=1
SYSCTL
  sysctl --system >/dev/null

  echo "[3/7] Server keys…"
  umask 077
  mkdir -p /etc/wireguard
  if [[ ! -f /etc/wireguard/server_private.key ]]; then
    wg genkey | tee /etc/wireguard/server_private.key | wg pubkey > /etc/wireguard/server_public.key
    ok "generated new key pair"
  else
    ok "reusing existing key pair"
  fi
  local server_priv; server_priv="$(cat /etc/wireguard/server_private.key)"

  systemctl stop "wg-quick@${WG_IF}" 2>/dev/null || true

  echo "[4/7] Opening ${WG_PORT}/udp inside the VM…"
  local postup postdown
  if [[ "$USE_FIREWALLD" == "yes" ]]; then
    firewall-cmd --permanent --add-port="${WG_PORT}/udp" >/dev/null
    firewall-cmd --permanent --zone=public --add-masquerade >/dev/null
    firewall-cmd --permanent --zone=trusted --add-interface="$WG_IF" >/dev/null 2>&1 || true
    if firewall-cmd --permanent --new-policy="$TAG-out" >/dev/null 2>&1 || firewall-cmd --permanent --info-policy="$TAG-out" >/dev/null 2>&1; then
      firewall-cmd --permanent --policy="$TAG-out" --add-ingress-zone=trusted >/dev/null 2>&1 || true
      firewall-cmd --permanent --policy="$TAG-out" --add-egress-zone=public >/dev/null 2>&1 || true
      firewall-cmd --permanent --policy="$TAG-out" --set-target=ACCEPT >/dev/null 2>&1 || true
    fi
    firewall-cmd --reload >/dev/null
    ok "firewalld: port, masquerade, trusted $WG_IF"
    postup="iptables -t mangle -I FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu"
    postdown="iptables -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu"
  else
    input_rule -C 2>/dev/null || input_rule -I
    save_iptables
    ok "INPUT accepts ${WG_PORT}/udp (persisted)"
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
      ufw allow "${WG_PORT}/udp" >/dev/null
      ufw route allow in on "$WG_IF" out on "$WAN_IF" >/dev/null 2>&1 || true
      ufw route allow in on "$WAN_IF" out on "$WG_IF" >/dev/null 2>&1 || true
      note "ufw is active — allowed ${WG_PORT}/udp and $WG_IF forwarding"
    fi
    postup="iptables -I FORWARD 1 -i ${WG_IF} -j ACCEPT; iptables -I FORWARD 1 -o ${WG_IF} -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT; iptables -t nat -I POSTROUTING 1 -s ${WG_NET} -o ${WAN_IF} -j MASQUERADE; iptables -t mangle -I FORWARD 1 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu"
    postdown="iptables -D FORWARD -i ${WG_IF} -j ACCEPT; iptables -D FORWARD -o ${WG_IF} -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT; iptables -t nat -D POSTROUTING -s ${WG_NET} -o ${WAN_IF} -j MASQUERADE; iptables -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu"
  fi

  echo "[5/7] Writing $CONF…"
  local peers_block=""
  if [[ -f "$CONF" ]]; then
    cp "$CONF" "${CONF}.bak.$(date +%s)"
    peers_block="$(awk '/^\[Peer\]/{p=1} p' "$CONF")"
    ok "existing config backed up; $(grep -c '^\[Peer\]' "$CONF" || true) peer(s) kept"
  fi
  cat > "$CONF" <<WGCONF
[Interface]
Address = ${WG_ADDR}
ListenPort = ${WG_PORT}
MTU = ${WG_MTU}
PrivateKey = ${server_priv}
PostUp = ${postup}
PostDown = ${postdown}
# Peers are appended by generate_server_config.sh
WGCONF
  [[ -n "$peers_block" ]] && printf '\n%s\n' "$peers_block" >> "$CONF"
  chmod 600 "$CONF"

  echo "[6/7] Saving defaults for generate_server_config.sh…"
  local endpoint="${SERVER_ENDPOINT:-$(public_ip)}"
  cat > "$ENVFILE" <<ENV
# Written by server_setup_azure.sh — read by generate_server_config.sh
WG_IF=${WG_IF}
WG_PORT=${WG_PORT}
MTU=${WG_MTU}
DNS=${DNS}
SERVER_ENDPOINT=${endpoint}
ENV
  chmod 600 "$ENVFILE"
  [[ -n "$endpoint" ]] && ok "public endpoint ${endpoint}:${WG_PORT}" \
                       || note "could not detect public IP — pass SERVER_ENDPOINT= when generating clients"

  echo "[7/7] Starting wg-quick@${WG_IF}…"
  systemctl enable "wg-quick@${WG_IF}" >/dev/null
  systemctl restart "wg-quick@${WG_IF}"

  echo
  do_check || true
  cat <<NEXT

SERVER READY (inside the Azure VM).
  Server public key : $(cat /etc/wireguard/server_public.key)
  Endpoint          : ${endpoint:-<PUBLIC_IP>}:${WG_PORT}

ONE MORE STEP IN THE AZURE PORTAL (the VM can't do this for you):
  Virtual machine → Networking → Network settings → Create port rule → Inbound port rule:
      Source: Any · Destination port ranges: ${WG_PORT} · Protocol: UDP · Action: Allow

Then create a client:
  sudo bash generate_server_config.sh phone && sudo cat clients/phone.conf
NEXT
}

case "$MODE" in
  check) do_check ;;
  uninstall) do_uninstall ;;
  install) do_install ;;
esac
