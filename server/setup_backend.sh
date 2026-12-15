#!/usr/bin/env bash
# =============================================================================
# CyberVPN — install the sign-in backend next to a working WireGuard server.
# Run ON THE VPS (Ubuntu / Debian), as root, with the backend/ folder beside it:
#
#   sudo DOMAIN=<name> ADMIN_EMAIL=<your Google email> bash setup_backend.sh
#
# DOMAIN must already point at this VM, and inbound TCP 80 and 443 must be open
# in the cloud firewall (Azure NSG). Safe to run again to update. It does not
# change wg0.conf or any existing peer.
#
# Optional: GOOGLE_CLIENT_ID (defaults to the app's), WG_IF=wg0, DNS=1.1.1.1,
#           SERVER_NAME="Azure", SERVER_COUNTRY=KR, SERVER_ENDPOINT=<ip>
# =============================================================================
set -euo pipefail
die() { echo "Error: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run as root (sudo)."
DOMAIN="${DOMAIN:-}"
ADMIN_EMAIL="${ADMIN_EMAIL:-}"
[[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]+$ ]] || die "set DOMAIN=<name that points at this VM>."
[[ "$ADMIN_EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] || die "set ADMIN_EMAIL=<your Google email>."
command -v apt-get >/dev/null || die "only Ubuntu and Debian are supported."

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/backend"
[[ -f "$SRC/app.py" ]] || die "backend/ folder not found next to this script."

WG_IF="${WG_IF:-wg0}"
GOOGLE_CLIENT_ID="${GOOGLE_CLIENT_ID:-644632951361-eqiq2dni7i24hbi1spknuihaps4o7iae.apps.googleusercontent.com}"
APP=/opt/cybervpn/backend
DATA=/var/lib/cybervpn
ENVFILE=/etc/cybervpn/api.env

# ---------------------------------------------- read the live WireGuard ----
ip link show "$WG_IF" >/dev/null 2>&1 || die "$WG_IF is not up. Start it: systemctl start wg-quick@$WG_IF"
WG_CIDR="$(ip -4 -o addr show dev "$WG_IF" | awk '{print $4; exit}')"
[[ "$WG_CIDR" == */24 ]] || die "only /24 server subnets are supported (found '${WG_CIDR}')."
SUBNET="$(sed -E 's#\.[0-9]+/24$#.0/24#' <<<"$WG_CIDR")"
WG_MTU="$(cat "/sys/class/net/$WG_IF/mtu")"
WG_PORT="$(wg show "$WG_IF" listen-port)"
ENDPOINT_HOST="${SERVER_ENDPOINT:-$(curl -4 -fsS --max-time 8 https://api.ipify.org || true)}"
[[ -n "$ENDPOINT_HOST" ]] || die "could not detect the public IP. Set SERVER_ENDPOINT=<ip>."

echo "[1/5] Installing packages…"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q python3-venv nginx certbot python3-certbot-nginx curl

echo "[2/5] Installing the backend…"
id cybervpn >/dev/null 2>&1 || useradd --system --home-dir "$DATA" --shell /usr/sbin/nologin cybervpn
install -d -m 755 "$APP" /etc/cybervpn
install -d -m 700 -o cybervpn -g cybervpn "$DATA"
install -m 644 "$SRC"/*.py "$SRC/requirements.txt" "$APP/"
[[ -x "$APP/venv/bin/python" ]] || python3 -m venv "$APP/venv"
"$APP/venv/bin/pip" install -q -r "$APP/requirements.txt"

# Keep the signing secret between runs, or every phone would be signed out.
SECRET="$(sed -n 's/^CYBERVPN_JWT_SECRET=//p' "$ENVFILE" 2>/dev/null || true)"
[[ -n "$SECRET" ]] || SECRET="$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')"
( umask 077; cat > "$ENVFILE" <<ENV
CYBERVPN_JWT_SECRET=$SECRET
GOOGLE_CLIENT_ID=$GOOGLE_CLIENT_ID
CYBERVPN_DB=$DATA/cybervpn.db
CYBERVPN_INTERFACE=$WG_IF
CYBERVPN_SUBNET=$SUBNET
CYBERVPN_ENDPOINT=$ENDPOINT_HOST:$WG_PORT
CYBERVPN_MTU=$WG_MTU
CYBERVPN_DNS=${DNS:-1.1.1.1}
CYBERVPN_SERVER_NAME="${SERVER_NAME:-Azure}"
CYBERVPN_SERVER_COUNTRY=${SERVER_COUNTRY:-}
ENV
)

cat > /usr/local/sbin/cybervpn-user <<CMD
#!/bin/sh
# Root is needed to remove peers from WireGuard.
export CYBERVPN_DB=$DATA/cybervpn.db CYBERVPN_INTERFACE=$WG_IF
exec $APP/venv/bin/python $APP/manage.py "\$@"
CMD
chmod 755 /usr/local/sbin/cybervpn-user
cybervpn-user add "$ADMIN_EMAIL"
chown cybervpn:cybervpn "$DATA/cybervpn.db"

echo "[3/5] Starting the service…"
# Not root: CAP_NET_ADMIN is all it needs to add peers. It starts and restarts
# together with WireGuard, because it puts the app's peers back at startup.
cat > /etc/systemd/system/cybervpn-api.service <<UNIT
[Unit]
Description=CyberVPN sign-in and device API
After=network-online.target wg-quick@$WG_IF.service
Wants=network-online.target
PartOf=wg-quick@$WG_IF.service

[Service]
User=cybervpn
WorkingDirectory=$APP
EnvironmentFile=$ENVFILE
ExecStart=$APP/venv/bin/uvicorn --factory app:from_env --host 127.0.0.1 --port 8077 --no-server-header
Restart=on-failure
RestartSec=3
AmbientCapabilities=CAP_NET_ADMIN
CapabilityBoundingSet=CAP_NET_ADMIN
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=$DATA
InaccessiblePaths=-/etc/wireguard
Environment=PYTHONDONTWRITEBYTECODE=1

[Install]
WantedBy=multi-user.target wg-quick@$WG_IF.service
UNIT
systemctl daemon-reload
systemctl enable -q cybervpn-api
systemctl restart cybervpn-api
for _ in $(seq 20); do
  curl -fsS http://127.0.0.1:8077/api/health >/dev/null 2>&1 && break
  sleep 0.5
done
curl -fsS http://127.0.0.1:8077/api/health >/dev/null \
  || die "the API did not start. See: journalctl -u cybervpn-api -n 50"

echo "[4/5] Getting an HTTPS certificate…"
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow 80/tcp >/dev/null && ufw allow 443/tcp >/dev/null
fi
SITE=/etc/nginx/sites-available/cybervpn
CERT="/etc/letsencrypt/live/$DOMAIN"
http_site() {
  cat <<NGINX
server {
    listen 80;
    server_name $DOMAIN;
    location / { return 301 https://\$host\$request_uri; }
}
NGINX
}
[[ -f "$CERT/fullchain.pem" ]] || http_site > "$SITE"
ln -sf "$SITE" /etc/nginx/sites-enabled/cybervpn
nginx -t -q
systemctl reload-or-restart nginx
certbot certonly --nginx -d "$DOMAIN" -m "$ADMIN_EMAIL" --agree-tos --non-interactive \
  --keep-until-expiring --deploy-hook "systemctl reload nginx" \
  || die "no certificate. Check that $DOMAIN points at this VM and TCP 80 is open in the cloud firewall."

echo "[5/5] Publishing https://$DOMAIN …"
{
  echo 'limit_req_zone $binary_remote_addr zone=cybervpn:1m rate=2r/s;'
  http_site
  cat <<NGINX
server {
    listen 443 ssl;
    server_name $DOMAIN;
    ssl_certificate $CERT/fullchain.pem;
    ssl_certificate_key $CERT/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    client_max_body_size 16k;
    add_header Strict-Transport-Security "max-age=31536000" always;
    location /api/ {
        limit_req zone=cybervpn burst=20 nodelay;
        limit_req_status 429;
        proxy_pass http://127.0.0.1:8077;
    }
    location / { return 404; }
}
NGINX
} > "$SITE"
nginx -t -q
systemctl reload nginx

cat <<DONE

BACKEND READY
  Server address for the app : $DOMAIN
  Allowed Google account     : $ADMIN_EMAIL

Test from your computer:  curl https://$DOMAIN/api/health
Allow someone else:       sudo cybervpn-user add friend@gmail.com
See accounts and phones:  sudo cybervpn-user list
DONE
