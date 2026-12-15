#!/usr/bin/env bash
# =============================================================================
# CyberVPN — add a peer and write a CLIENT profile (run ON THE VPS, as root).
#   sudo bash generate_server_config.sh <client-name> [client-ip]
#
# Writes clients/<name>.conf (mode 600). Status messages go to stderr, so
#   sudo bash generate_server_config.sh phone && sudo cat clients/phone.conf > phone.conf
# captures only the config.
#
# Env overrides: WG_IF, WG_PORT, SERVER_ENDPOINT (public IP/host), DNS, MTU,
#   CLIENT_ALLOWED_IPS (default "0.0.0.0/0, ::/0" — ::/0 blocks IPv6 leaks),
#   PRINT=1  also print the config (contains the private key!) to stdout,
#   QR=1     also show a QR code for the WireGuard phone app (same warning),
#   FORCE=1  allow re-using an existing client name (adds a second peer).
# Defaults are read from /etc/wireguard/cybervpn.env when the Oracle setup
# script wrote one (explicit env vars still win).
# =============================================================================
set -euo pipefail
say() { printf '%s\n' "$*" >&2; }
die() { say "Error: $*"; exit 1; }

[[ $EUID -eq 0 ]] || die "run as root (sudo)."
NAME="${1:-}"
[[ -n "$NAME" ]] || die "usage: $0 <client-name> [client-ip]"
[[ "$NAME" =~ ^[A-Za-z0-9_-]{1,32}$ ]] || die "client name: letters, digits, - and _ only (max 32)."

if [[ -f /etc/wireguard/cybervpn.env ]]; then
  # Only fill variables the caller did not set explicitly.
  while IFS='=' read -r k v; do
    [[ "$k" =~ ^(WG_IF|WG_PORT|MTU|DNS|SERVER_ENDPOINT)$ ]] || continue
    if [[ -z "${!k:-}" ]]; then printf -v "$k" '%s' "$v"; fi
  done < /etc/wireguard/cybervpn.env
fi
WG_IF="${WG_IF:-wg0}"
WG_PORT="${WG_PORT:-51820}"
CONF="/etc/wireguard/${WG_IF}.conf"
[[ -f "$CONF" ]] || die "server config $CONF not found. Run server_setup_oracle.sh first."

# ---- name must be unique (a "[Peer]  # name" comment marks each client) ----
if grep -qE "^\[Peer\][[:space:]]*#[[:space:]]*${NAME}[[:space:]]*$" "$CONF" && [[ "${FORCE:-0}" != "1" ]]; then
  die "a client named '$NAME' already exists. Pick another name, or FORCE=1 to add another peer anyway."
fi

# ---- allocate a free address in the server's IPv4 subnet ----------------
SERVER_ADDR="$(awk -F'= *' '/^Address/ {print $2; exit}' "$CONF" | awk -F',' '{print $1}' | tr -d ' ')"
SERVER_IP="${SERVER_ADDR%/*}"
PREFIX="${SERVER_ADDR#*/}"
[[ "$PREFIX" == "24" ]] || die "only /24 server subnets are supported (found /$PREFIX)."
BASE="${SERVER_IP%.*}"
USED="$(grep -oE "^\s*AllowedIPs\s*=.*" "$CONF" | grep -oE "${BASE//./\\.}\.[0-9]+" | awk -F. '{print $4}' | sort -n | uniq || true)"
USED="$USED"$'\n'"${SERVER_IP##*.}"
# Phones added through the sign-in backend exist only in the running interface.
LIVE="$(wg show "$WG_IF" allowed-ips 2>/dev/null | grep -oE "${BASE//./\\.}\.[0-9]+" | awk -F. '{print $4}' || true)"
USED="$USED"$'\n'"$LIVE"

if [[ -n "${2:-}" ]]; then
  CLIENT_IP="$2"
  [[ "$CLIENT_IP" =~ ^${BASE//./\\.}\.([0-9]+)$ ]] || die "client IP must be inside ${BASE}.0/24."
  OCT="${BASH_REMATCH[1]}"
  (( OCT >= 2 && OCT <= 254 )) || die "client IP must be ${BASE}.2 – ${BASE}.254."
  grep -qx "$OCT" <<<"$USED" && die "${CLIENT_IP} is already used by another peer."
else
  CLIENT_IP=""
  for o in $(seq 2 254); do
    if ! grep -qx "$o" <<<"$USED"; then CLIENT_IP="${BASE}.${o}"; break; fi
  done
  [[ -n "$CLIENT_IP" ]] || die "no free addresses left in ${BASE}.0/24 (253 clients). Remove old peers first."
fi

DNS="${DNS:-1.1.1.1}"
MTU="${MTU:-}"
CLIENT_ALLOWED_IPS="${CLIENT_ALLOWED_IPS:-0.0.0.0/0, ::/0}"
SERVER_PUB="$(cat /etc/wireguard/server_public.key)"
if [[ -z "${SERVER_ENDPOINT:-}" ]]; then
  SERVER_ENDPOINT="$(curl -4 -s --max-time 5 https://api.ipify.org || true)"
fi
[[ -n "$SERVER_ENDPOINT" ]] || die "set SERVER_ENDPOINT=<public-ip> and retry."

umask 077
CPRIV="$(wg genkey)"; CPUB="$(printf '%s' "$CPRIV" | wg pubkey)"; PSK="$(wg genpsk)"

# Add the peer to the running server, then persist it.
PSK_FILE="$(mktemp)"; trap 'rm -f "$PSK_FILE"' EXIT
printf '%s\n' "$PSK" > "$PSK_FILE"
wg set "$WG_IF" peer "$CPUB" preshared-key "$PSK_FILE" allowed-ips "${CLIENT_IP}/32"
{
  echo ""
  echo "[Peer]  # ${NAME}"
  echo "PublicKey = ${CPUB}"
  echo "PresharedKey = ${PSK}"
  echo "AllowedIPs = ${CLIENT_IP}/32"
} >> "$CONF"

mkdir -p clients
chmod 700 clients
OUT="clients/${NAME}.conf"
{
  echo "[Interface]"
  echo "PrivateKey = ${CPRIV}"
  echo "Address = ${CLIENT_IP}/32"
  echo "DNS = ${DNS}"
  [[ -n "$MTU" ]] && echo "MTU = ${MTU}"
  echo ""
  echo "[Peer]"
  echo "PublicKey = ${SERVER_PUB}"
  echo "PresharedKey = ${PSK}"
  echo "Endpoint = ${SERVER_ENDPOINT}:${WG_PORT}"
  echo "AllowedIPs = ${CLIENT_ALLOWED_IPS}"
  echo "PersistentKeepalive = 25"
} > "$OUT"
chmod 600 "$OUT"

say "Added client '${NAME}' as ${CLIENT_IP} → saved ${PWD}/${OUT}"
say "It contains a private key: copy it to the phone, then delete it (rm ${OUT})."
if [[ "${PRINT:-0}" == "1" ]]; then cat "$OUT"; fi
if [[ "${QR:-0}" == "1" ]]; then
  if command -v qrencode >/dev/null 2>&1; then qrencode -t ansiutf8 < "$OUT" >&2
  else say "qrencode not installed (apt install qrencode)."; fi
fi
